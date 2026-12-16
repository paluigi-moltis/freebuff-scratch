import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../storage/storage_client.dart';

enum DownloadState { queued, running, done, failed, cancelled }

class DownloadTask {
  DownloadTask({
    required this.id,
    required this.bucket,
    required this.key,
    required this.savePath,
    required this.client,
    this.knownSize,
  });

  final int id;
  final String bucket;
  final String key;
  final String savePath;
  final StorageClient client;
  final int? knownSize;

  DownloadState state = DownloadState.queued;
  int received = 0;
  int? total;
  String? error;
  CancelToken? token;

  String get fileName => p.basename(savePath);

  /// 0..1 when the total size is known, otherwise null (indeterminate).
  double? get progress {
    final size = total;
    if (size == null || size <= 0) return null;
    return (received / size).clamp(0.0, 1.0);
  }

  String get partPath => '$savePath.part';
}

/// Downloads one object at a time, in queue order. Streams to `<name>.part`
/// and renames on success; deletes the part file on cancel or error.
class DownloadManager extends ChangeNotifier {
  DownloadManager({this.progressInterval = const Duration(milliseconds: 100)});

  final Duration progressInterval;
  final List<DownloadTask> _tasks = [];
  int _nextId = 1;
  bool _processing = false;
  bool _disposed = false;
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);

  List<DownloadTask> get tasks => List.unmodifiable(_tasks);

  DownloadTask? get active {
    for (final task in _tasks) {
      if (task.state == DownloadState.running) return task;
    }
    return null;
  }

  int get queuedCount =>
      _tasks.where((task) => task.state == DownloadState.queued).length;

  DownloadTask? get latestFinished {
    for (final task in _tasks.reversed) {
      if (task.state == DownloadState.done ||
          task.state == DownloadState.failed ||
          task.state == DownloadState.cancelled) {
        return task;
      }
    }
    return null;
  }

  DownloadTask enqueue({
    required StorageClient client,
    required String bucket,
    required String key,
    required String savePath,
    int? knownSize,
  }) {
    final task = DownloadTask(
      id: _nextId++,
      bucket: bucket,
      key: key,
      savePath: savePath,
      client: client,
      knownSize: knownSize,
    );
    _tasks.add(task);
    _notify();
    unawaited(Future<void>.microtask(_processQueue));
    return task;
  }

  void cancel(int taskId) {
    for (final task in _tasks) {
      if (task.id != taskId) continue;
      if (task.state == DownloadState.queued) {
        task.state = DownloadState.cancelled;
        _notify();
      } else if (task.state == DownloadState.running) {
        task.token?.cancel();
      }
      return;
    }
  }

  void clearFinished() {
    _tasks.removeWhere(
      (task) =>
          task.state == DownloadState.done ||
          task.state == DownloadState.failed ||
          task.state == DownloadState.cancelled,
    );
    _notify();
  }

  Future<void> _processQueue() async {
    if (_processing) return;
    _processing = true;
    try {
      while (true) {
        DownloadTask? next;
        for (final task in _tasks) {
          if (task.state == DownloadState.queued) {
            next = task;
            break;
          }
        }
        if (next == null) break;
        await _run(next);
      }
    } finally {
      _processing = false;
    }
  }

  Future<void> _run(DownloadTask task) async {
    final token = CancelToken();
    task.token = token;
    task.state = DownloadState.running;
    task.received = 0;
    task.total = task.knownSize;
    task.error = null;
    _notify();

    final partFile = File(task.partPath);
    IOSink? sink;
    StreamSubscription<List<int>>? subscription;

    try {
      final directory = Directory(p.dirname(task.savePath));
      if (!await directory.exists()) await directory.create(recursive: true);
      if (await partFile.exists()) await partFile.delete();

      final download = await task.client.openObject(
        bucket: task.bucket,
        key: task.key,
        cancel: token,
      );
      if (token.isCancelled) {
        throw const StorageException(
          StorageErrorKind.cancelled,
          'The download was cancelled.',
        );
      }
      task.total = download.contentLength ?? task.total;
      _notify();

      sink = partFile.openWrite();
      final finished = Completer<void>();

      void onCancel() {
        if (!finished.isCompleted) {
          finished.completeError(
            const StorageException(
              StorageErrorKind.cancelled,
              'The download was cancelled.',
            ),
          );
        }
      }

      token.addListener(onCancel);
      subscription = download.stream.listen(
        (chunk) {
          if (token.isCancelled) return;
          sink?.add(chunk);
          task.received += chunk.length;
          _notifyProgress();
        },
        onError: (Object error, StackTrace stack) {
          if (!finished.isCompleted) finished.completeError(error, stack);
        },
        onDone: () {
          if (!finished.isCompleted) finished.complete();
        },
        cancelOnError: true,
      );

      try {
        await finished.future;
      } finally {
        token.removeListener(onCancel);
      }

      await subscription.cancel();
      subscription = null;
      await sink.flush();
      await sink.close();
      sink = null;

      if (token.isCancelled) {
        throw const StorageException(
          StorageErrorKind.cancelled,
          'The download was cancelled.',
        );
      }

      final target = File(task.savePath);
      if (await target.exists()) await target.delete();
      await partFile.rename(task.savePath);

      task.state = DownloadState.done;
      task.total = task.total ?? task.received;
      task.token = null;
      _notify();
    } catch (error) {
      try {
        await subscription?.cancel();
      } catch (_) {}
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await partFile.exists()) await partFile.delete();
      } catch (_) {}

      if (token.isCancelled) {
        task.state = DownloadState.cancelled;
        task.error = null;
      } else {
        task.state = DownloadState.failed;
        task.error = error is StorageException
            ? error.message
            : 'Download failed. Try again.';
      }
      task.token = null;
      _notify();
    }
  }

  void _notifyProgress() {
    final now = DateTime.now();
    if (now.difference(_lastProgressNotify) >= progressInterval) {
      _lastProgressNotify = now;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final task in _tasks) {
      if (task.state == DownloadState.running) task.token?.cancel();
    }
    super.dispose();
  }
}
