import 'dart:async';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../models/scan_status.dart';
import '../storage/s3_storage_client.dart';
import '../storage/storage_client.dart';
import 'index_store.dart';
import 'scan_engine.dart';

class ScanRequest {
  const ScanRequest({
    required this.scopeId,
    required this.bucket,
    required this.connection,
    required this.dbPath,
  });

  final int scopeId;
  final String bucket;
  final StorageConnection connection;
  final String dbPath;

  Map<String, Object?> toMap() => {
    'scopeId': scopeId,
    'bucket': bucket,
    'endpoint': connection.endpoint,
    'region': connection.region,
    'accessKey': connection.accessKey,
    'secretKey': connection.secretKey,
    'pathStyle': connection.pathStyle,
    'dbPath': dbPath,
  };

  factory ScanRequest.fromMap(Map<String, dynamic> map) {
    return ScanRequest(
      scopeId: map['scopeId'] as int,
      bucket: map['bucket'] as String,
      connection: StorageConnection(
        endpoint: map['endpoint'] as String,
        region: map['region'] as String,
        accessKey: map['accessKey'] as String,
        secretKey: map['secretKey'] as String,
        pathStyle: map['pathStyle'] as bool,
      ),
      dbPath: map['dbPath'] as String,
    );
  }
}

sealed class ScanEvent {
  const ScanEvent();
}

class ScanProgressEvent extends ScanEvent {
  const ScanProgressEvent(this.count);

  final int count;
}

class ScanDoneEvent extends ScanEvent {
  const ScanDoneEvent(this.count);

  final int count;
}

class ScanCancelledEvent extends ScanEvent {
  const ScanCancelledEvent(this.count);

  final int count;
}

class ScanFailedEvent extends ScanEvent {
  const ScanFailedEvent(this.message);

  final String message;
}

abstract class ScanHandle {
  Stream<ScanEvent> get events;

  void cancel();

  Future<void> dispose();
}

abstract class ScanRunner {
  ScanHandle start(ScanRequest request, {required bool reset});
}

/// Runs scans in a background isolate. The isolate owns its SQLite write
/// connection and its S3 client.
class IsolateScanRunner implements ScanRunner {
  const IsolateScanRunner();

  @override
  ScanHandle start(ScanRequest request, {required bool reset}) {
    return _IsolateScanHandle(request, reset);
  }
}

class _IsolateScanHandle implements ScanHandle {
  _IsolateScanHandle(ScanRequest request, bool reset) {
    _receivePort = ReceivePort();
    _controller = StreamController<ScanEvent>();
    _subscription = _receivePort.listen(_onMessage);
    Isolate.spawn<Map<String, Object?>>(
      scanIsolateEntry,
      {...request.toMap(), 'reset': reset, 'sendPort': _receivePort.sendPort},
      onError: _receivePort.sendPort,
    ).then((isolate) {
      _isolate = isolate;
      if (_disposed) {
        isolate.kill(priority: Isolate.immediate);
      }
    }, onError: (Object error, StackTrace stack) {
      _emit(const ScanFailedEvent('Could not start the background scan.'));
    });
  }

  late final ReceivePort _receivePort;
  late final StreamController<ScanEvent> _controller;
  late final StreamSubscription<dynamic> _subscription;
  Isolate? _isolate;
  SendPort? _isolatePort;
  bool _disposed = false;
  bool _ended = false;
  bool _cancelRequested = false;

  void _onMessage(dynamic message) {
    if (_ended || _disposed) return;
    if (message is List) {
      _emit(const ScanFailedEvent('The background scan stopped unexpectedly.'));
      return;
    }
    if (message is! Map) return;
    switch (message['type']) {
      case 'ready':
        _isolatePort = message['port'] as SendPort?;
        if (_cancelRequested) _sendCancel();
      case 'progress':
        _emit(ScanProgressEvent(message['count'] as int? ?? 0));
      case 'done':
        _emit(ScanDoneEvent(message['count'] as int? ?? 0));
      case 'cancelled':
        _emit(ScanCancelledEvent(message['count'] as int? ?? 0));
      case 'failed':
        _emit(
          ScanFailedEvent(
            message['message'] as String? ??
                'Scan failed. Check the connection and try again.',
          ),
        );
    }
  }

  void _emit(ScanEvent event) {
    if (_ended || _disposed) return;
    if (!_controller.isClosed) _controller.add(event);
    if (event is ScanDoneEvent ||
        event is ScanCancelledEvent ||
        event is ScanFailedEvent) {
      _ended = true;
      _close();
    }
  }

  void _sendCancel() {
    _isolatePort?.send({'type': 'cancel'});
  }

  @override
  Stream<ScanEvent> get events => _controller.stream;

  @override
  void cancel() {
    if (_ended || _disposed) return;
    _cancelRequested = true;
    _sendCancel();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _isolate?.kill(priority: Isolate.immediate);
    _close();
  }

  void _close() {
    if (!_controller.isClosed) _controller.close();
    _subscription.cancel();
    _receivePort.close();
  }
}

/// Entry point for the background scan isolate.
Future<void> scanIsolateEntry(Map<String, Object?> args) async {
  final send = args['sendPort'] as SendPort;
  final port = ReceivePort();
  send.send({'type': 'ready', 'port': port.sendPort});

  final token = CancelToken();
  var cancelled = false;
  port.listen((message) {
    if (message is Map && message['type'] == 'cancel') {
      cancelled = true;
      token.cancel();
    }
  });

  Database? db;
  StorageClient? client;
  try {
    final request = ScanRequest.fromMap(Map<String, dynamic>.from(args));
    db = sqlite3.open(request.dbPath);
    db.execute('PRAGMA busy_timeout = 5000');
    applyIndexSchema(db);
    client = S3StorageClient(request.connection);
    final engine = ScanEngine(
      db: db,
      client: client,
      scopeId: request.scopeId,
      bucket: request.bucket,
    );
    final count = await engine.run(
      clearExisting: args['reset'] == true,
      isCancelled: () => cancelled,
      token: token,
      onProgress: (count) => send.send({'type': 'progress', 'count': count}),
    );
    if (cancelled || token.isCancelled) {
      send.send({'type': 'cancelled', 'count': count});
    } else {
      send.send({'type': 'done', 'count': count});
    }
  } on ScanCancelledException catch (error) {
    send.send({'type': 'cancelled', 'count': error.count});
  } on StorageException catch (error) {
    send.send({'type': 'failed', 'message': error.message});
  } catch (_) {
    send.send({
      'type': 'failed',
      'message': 'Scan failed. Check the connection and try again.',
    });
  } finally {
    await client?.close();
    db?.close();
    port.close();
  }
}

/// Maps a scan state name to the enum, for tests and callers.
ScanState scanStateFromName(String name) =>
    ScanState.values.where((s) => s.name == name).firstOrNull ?? ScanState.idle;
