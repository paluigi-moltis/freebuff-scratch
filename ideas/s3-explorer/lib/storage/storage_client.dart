import 'dart:async';

import '../models/bucket_info.dart';
import '../models/object_models.dart';

class StorageConnection {
  const StorageConnection({
    required this.endpoint,
    required this.region,
    required this.accessKey,
    required this.secretKey,
    required this.pathStyle,
  });

  final String endpoint;
  final String region;
  final String accessKey;
  final String secretKey;
  final bool pathStyle;
}

enum StorageErrorKind {
  unauthorized,
  notFound,
  endpoint,
  tls,
  timeout,
  cancelled,
  badResponse,
  unknown,
}

class StorageException implements Exception {
  const StorageException(this.kind, this.message);

  final StorageErrorKind kind;
  final String message;

  @override
  String toString() => message;
}

class CancelToken {
  bool _cancelled = false;
  final Completer<void> _completer = Completer<void>();
  final Set<void Function()> _listeners = {};

  bool get isCancelled => _cancelled;

  Future<void> get whenCancelled => _completer.future;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    if (!_completer.isCompleted) _completer.complete();
    final listeners = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}

abstract class StorageClient {
  Future<List<BucketInfo>> listBuckets({CancelToken? cancel});

  Future<ObjectPage> listPage({
    required String bucket,
    String prefix = '',
    String? delimiter,
    String? continuationToken,
    int maxKeys = 1000,
    CancelToken? cancel,
  });

  Future<DownloadStream> openObject({
    required String bucket,
    required String key,
    CancelToken? cancel,
  });

  Future<void> close();
}
