import 'dart:async';

import 'package:s3_explorer/index/scan_engine.dart';
import 'package:s3_explorer/index/scan_runner.dart';
import 'package:s3_explorer/storage/storage_client.dart';
import 'package:sqlite3/sqlite3.dart';

class ManualScanStart implements ScanHandle {
  ManualScanStart(this.request, this.reset);

  final ScanRequest request;
  final bool reset;
  final StreamController<ScanEvent> _controller =
      StreamController<ScanEvent>.broadcast();
  bool cancelCalled = false;
  bool disposed = false;

  @override
  Stream<ScanEvent> get events => _controller.stream;

  @override
  void cancel() {
    cancelCalled = true;
  }

  void progress(int count) => _controller.add(ScanProgressEvent(count));

  void done(int count) => _controller.add(ScanDoneEvent(count));

  void cancelled(int count) => _controller.add(ScanCancelledEvent(count));

  void failed(String message) => _controller.add(ScanFailedEvent(message));

  @override
  Future<void> dispose() async {
    disposed = true;
    if (!_controller.isClosed) await _controller.close();
  }
}

class ManualScanRunner implements ScanRunner {
  final List<ManualScanStart> starts = [];

  @override
  ScanHandle start(ScanRequest request, {required bool reset}) {
    final start = ManualScanStart(request, reset);
    starts.add(start);
    return start;
  }
}

/// Runs [ScanEngine] in the current isolate against a fake client. Used by
/// controller and manager tests.
class InlineScanRunner implements ScanRunner {
  InlineScanRunner({
    required this.db,
    required this.clientFor,
    this.clock,
  });

  final Database db;
  final StorageClient Function(ScanRequest request) clientFor;
  final DateTime Function()? clock;

  @override
  ScanHandle start(ScanRequest request, {required bool reset}) {
    final controller = StreamController<ScanEvent>();
    final token = CancelToken();
    final engine = ScanEngine(
      db: db,
      client: clientFor(request),
      scopeId: request.scopeId,
      bucket: request.bucket,
      clock: clock,
    );
    scheduleMicrotask(() async {
      try {
        final count = await engine.run(
          clearExisting: reset,
          isCancelled: () => token.isCancelled,
          token: token,
          onProgress: (count) {
            if (!controller.isClosed) controller.add(ScanProgressEvent(count));
          },
        );
        if (!controller.isClosed) {
          controller.add(
            token.isCancelled
                ? ScanCancelledEvent(count)
                : ScanDoneEvent(count),
          );
        }
      } on ScanCancelledException catch (error) {
        if (!controller.isClosed) controller.add(ScanCancelledEvent(error.count));
      } on StorageException catch (error) {
        if (!controller.isClosed) controller.add(ScanFailedEvent(error.message));
      } catch (_) {
        if (!controller.isClosed) {
          controller.add(
            const ScanFailedEvent('Scan failed. Check the connection and try again.'),
          );
        }
      } finally {
        if (!controller.isClosed) await controller.close();
      }
    });
    return _InlineHandle(controller.stream, token.cancel);
  }
}

class _InlineHandle implements ScanHandle {
  _InlineHandle(this._events, this._cancel);

  final Stream<ScanEvent> _events;
  final void Function() _cancel;

  @override
  Stream<ScanEvent> get events => _events;

  @override
  void cancel() => _cancel();

  @override
  Future<void> dispose() async {}
}
