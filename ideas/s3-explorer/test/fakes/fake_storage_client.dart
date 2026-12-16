import 'dart:async';

import 'package:s3_explorer/models/bucket_info.dart';
import 'package:s3_explorer/models/object_models.dart';
import 'package:s3_explorer/storage/storage_client.dart';

class ListPageCall {
  const ListPageCall({
    required this.bucket,
    required this.prefix,
    required this.delimiter,
    required this.continuationToken,
    required this.maxKeys,
  });

  final String bucket;
  final String prefix;
  final String? delimiter;
  final String? continuationToken;
  final int maxKeys;
}

/// In-memory S3-like storage. It sorts keys and pages with a numeric
/// continuation token, like S3 does with an opaque token.
class FakeStorageClient implements StorageClient {
  FakeStorageClient({
    List<BucketInfo>? buckets,
    Map<String, List<StorageObject>>? objectsByBucket,
    Map<String, Map<String, List<int>>>? contents,
    this.listPageDelay = Duration.zero,
    this.openObjectDelay = Duration.zero,
    this.maxKeysOverride,
    Map<int, Object>? failListPageAt,
    this.openObjectHandler,
    this.chunkSize = 64 * 1024,
    this.chunkDelay = Duration.zero,
  }) : buckets = buckets ?? const [],
       objectsByBucket = objectsByBucket ?? {},
       contents = contents ?? {},
       failListPageAt = failListPageAt ?? {};

  final List<BucketInfo> buckets;
  final Map<String, List<StorageObject>> objectsByBucket;
  final Map<String, Map<String, List<int>>> contents;
  Duration listPageDelay;
  Duration openObjectDelay;
  final int? maxKeysOverride;
  final Map<int, Object> failListPageAt;
  final Future<DownloadStream> Function(
    String bucket,
    String key,
    CancelToken? cancel,
  )?
  openObjectHandler;
  final int chunkSize;
  final Duration chunkDelay;

  final List<ListPageCall> listPageCalls = [];
  final List<String> openObjectCalls = [];
  int listBucketsCalls = 0;
  bool closed = false;
  Object? listBucketsError;
  CancelToken? lastCancelToken;

  static const _cancelled = StorageException(
    StorageErrorKind.cancelled,
    'The request was cancelled.',
  );

  @override
  Future<List<BucketInfo>> listBuckets({CancelToken? cancel}) async {
    listBucketsCalls++;
    lastCancelToken = cancel;
    if (cancel?.isCancelled ?? false) throw _cancelled;
    final error = listBucketsError;
    if (error != null) throw error;
    return List<BucketInfo>.of(buckets);
  }

  @override
  Future<ObjectPage> listPage({
    required String bucket,
    String prefix = '',
    String? delimiter,
    String? continuationToken,
    int maxKeys = 1000,
    CancelToken? cancel,
  }) async {
    listPageCalls.add(
      ListPageCall(
        bucket: bucket,
        prefix: prefix,
        delimiter: delimiter,
        continuationToken: continuationToken,
        maxKeys: maxKeys,
      ),
    );
    lastCancelToken = cancel;
    if (cancel?.isCancelled ?? false) throw _cancelled;
    if (listPageDelay > Duration.zero) {
      await Future<void>.delayed(listPageDelay);
      if (cancel?.isCancelled ?? false) throw _cancelled;
    }
    final failure = failListPageAt[listPageCalls.length];
    if (failure != null) throw failure;

    final all =
        (objectsByBucket[bucket] ?? const <StorageObject>[]).toList()
          ..sort((a, b) => a.key.compareTo(b.key));
    final entries = <_FakeEntry>[];
    if (delimiter == null || delimiter.isEmpty) {
      for (final object in all) {
        if (object.key.startsWith(prefix)) {
          entries.add(_FakeEntry(key: object.key, object: object));
        }
      }
    } else {
      final folders = <String>{};
      for (final object in all) {
        if (!object.key.startsWith(prefix)) continue;
        final rest = object.key.substring(prefix.length);
        final index = rest.indexOf(delimiter);
        if (index >= 0) {
          folders.add(prefix + rest.substring(0, index + delimiter.length));
        } else {
          entries.add(_FakeEntry(key: object.key, object: object));
        }
      }
      for (final folder in folders) {
        entries.add(_FakeEntry(key: folder, folder: folder));
      }
    }
    entries.sort((a, b) => a.key.compareTo(b.key));

    final offset = int.tryParse(continuationToken ?? '') ?? 0;
    final limit = maxKeysOverride ?? maxKeys;
    final slice = entries.skip(offset).take(limit).toList();
    final nextOffset = offset + slice.length;
    final hasMore = nextOffset < entries.length;
    return ObjectPage(
      objects: [
        for (final entry in slice)
          if (entry.object != null) entry.object!,
      ],
      commonPrefixes: [
        for (final entry in slice)
          if (entry.folder != null) entry.folder!,
      ],
      isTruncated: hasMore,
      nextToken: hasMore ? '$nextOffset' : null,
    );
  }

  @override
  Future<DownloadStream> openObject({
    required String bucket,
    required String key,
    CancelToken? cancel,
  }) async {
    openObjectCalls.add('$bucket/$key');
    lastCancelToken = cancel;
    if (cancel?.isCancelled ?? false) throw _cancelled;
    if (openObjectDelay > Duration.zero) {
      await Future<void>.delayed(openObjectDelay);
      if (cancel?.isCancelled ?? false) throw _cancelled;
    }
    final handler = openObjectHandler;
    if (handler != null) return handler(bucket, key, cancel);
    final bytes = contents[bucket]?[key];
    if (bytes == null) {
      throw const StorageException(StorageErrorKind.notFound, 'Object not found.');
    }
    return DownloadStream(
      contentLength: bytes.length,
      stream: _streamBytes(bytes, cancel),
    );
  }

  Stream<List<int>> _streamBytes(List<int> bytes, CancelToken? cancel) async* {
    for (var start = 0; start < bytes.length; start += chunkSize) {
      if (cancel?.isCancelled ?? false) throw _cancelled;
      if (chunkDelay > Duration.zero) {
        await Future<void>.delayed(chunkDelay);
        if (cancel?.isCancelled ?? false) throw _cancelled;
      }
      final end = (start + chunkSize).clamp(0, bytes.length);
      yield bytes.sublist(start, end);
    }
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

class _FakeEntry {
  const _FakeEntry({required this.key, this.object, this.folder});

  final String key;
  final StorageObject? object;
  final String? folder;
}
