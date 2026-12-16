import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:s3_explorer/index/index_database.dart';
import 'package:s3_explorer/index/scan_manager.dart';
import 'package:s3_explorer/index/scan_runner.dart';
import 'package:s3_explorer/models/filter_spec.dart';
import 'package:s3_explorer/models/scan_status.dart';
import 'package:s3_explorer/models/storage_profile.dart';
import 'package:s3_explorer/storage/s3_storage_client.dart';
import 'package:s3_explorer/storage/storage_client.dart';

/// Smoke test against a real RustFS server. Skipped when the RUSTFS_* env
/// variables are not set.
///
///   RUSTFS_ENDPOINT=http://127.0.0.1:9000
///   RUSTFS_ACCESS_KEY=...
///   RUSTFS_SECRET_KEY=...
///   RUSTFS_TEST_BUCKET=smoke-bucket
const _bucket = 'smoke-bucket';

String? _env(String name) {
  final value = Platform.environment[name];
  return (value == null || value.isEmpty) ? null : value;
}

Future<void> _waitUntil(bool Function() condition, {Duration timeout = const Duration(seconds: 60)}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > timeout) fail('Timed out waiting for condition');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final endpoint = _env('RUSTFS_ENDPOINT');
  final accessKey = _env('RUSTFS_ACCESS_KEY');
  final secretKey = _env('RUSTFS_SECRET_KEY');
  final bucket = _env('RUSTFS_TEST_BUCKET') ?? _bucket;
  final skip = (endpoint == null || accessKey == null || secretKey == null)
      ? 'Set RUSTFS_ENDPOINT, RUSTFS_ACCESS_KEY and RUSTFS_SECRET_KEY to run the RustFS smoke test.'
      : null;

  test(
    'RustFS: list buckets, page with a delimiter, download and isolate scan',
    () async {
      final connection = StorageConnection(
        endpoint: endpoint!,
        region: 'us-east-1',
        accessKey: accessKey!,
        secretKey: secretKey!,
        pathStyle: true,
      );
      final client = S3StorageClient(connection);

      // Buckets
      final buckets = await client.listBuckets();
      expect(buckets.map((b) => b.name), contains(bucket));

      // One live-style page at the bucket root.
      final root = await client.listPage(bucket: bucket, delimiter: '/');
      expect(root.commonPrefixes, containsAll(['photos/', 'docs/', 'bulk/']));
      expect(root.objects.map((o) => o.key), contains('readme.txt'));
      expect(root.hasNextPage, isFalse);

      // A prefix with more than 1000 keys pages with a continuation token.
      final bulkFirst = await client.listPage(bucket: bucket, prefix: 'bulk/');
      expect(bulkFirst.objects.length, 1000);
      expect(bulkFirst.hasNextPage, isTrue);
      expect(bulkFirst.nextToken, isNotNull);
      final bulkSecond = await client.listPage(
        bucket: bucket,
        prefix: 'bulk/',
        continuationToken: bulkFirst.nextToken,
      );
      expect(bulkSecond.objects.length, 100);
      expect(bulkSecond.hasNextPage, isFalse);
      final bulkKeys = {
        ...bulkFirst.objects.map((o) => o.key),
        ...bulkSecond.objects.map((o) => o.key),
      };
      expect(bulkKeys.length, 1100);

      // Paging through the whole bucket without a delimiter (scan style).
      final expectedKeys = <String>{};
      String? token;
      var pages = 0;
      while (true) {
        final page = await client.listPage(bucket: bucket, continuationToken: token);
        pages++;
        for (final object in page.objects) {
          expectedKeys.add(object.key);
        }
        if (!page.hasNextPage) break;
        token = page.nextToken;
        if (pages > 20) fail('Too many pages; the continuation token did not advance.');
      }
      expect(pages, greaterThanOrEqualTo(2));
      expect(expectedKeys.length, greaterThan(1000));
      expect(expectedKeys, contains('bulk/item_0000.txt'));
      expect(expectedKeys, contains('bulk/item_1099.txt'));

      // Folder page with a delimiter.
      final photos = await client.listPage(bucket: bucket, prefix: 'photos/', delimiter: '/');
      expect(photos.commonPrefixes, contains('photos/2024/'));
      expect(photos.objects.map((o) => o.key), containsAll(['photos/a.jpg', 'photos/weird name + plus.txt']));
      expect(photos.hasNextPage, isFalse);

      // Download, including a key with spaces and a plus sign.
      final plain = await client.openObject(bucket: bucket, key: 'photos/a.jpg');
      final plainBytes = <int>[];
      await for (final chunk in plain.stream) {
        plainBytes.addAll(chunk);
      }
      expect(plainBytes, List<int>.generate(32, (i) => i + 1));
      expect(plain.contentLength, 32);

      final weird = await client.openObject(bucket: bucket, key: 'photos/weird name + plus.txt');
      final weirdText = await weird.stream.expand((c) => c).toList();
      expect(String.fromCharCodes(weirdText), 'weird + name\n');

      // 404 mapping for a missing object.
      await expectLater(
        client.openObject(bucket: bucket, key: 'photos/does-not-exist.txt'),
        throwsA(
          isA<StorageException>()
              .having((e) => e.kind, 'kind', StorageErrorKind.notFound)
              .having((e) => e.message, 'message', 'Object not found.'),
        ),
      );

      // Background isolate scan through ScanManager into a real SQLite file.
      final tempDir = await Directory.systemTemp.createTemp('s3_explorer_rustfs_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final dbPath = p.join(tempDir.path, 'index.sqlite');
      final db = IndexDatabase.open(dbPath);
      addTearDown(db.dispose);
      final profile = StorageProfile(
        id: db.insertProfile(
          StorageProfile(
            name: 'RustFS smoke',
            endpoint: endpoint,
            region: 'us-east-1',
            accessKey: accessKey,
            pathStyle: true,
          ),
        ),
        name: 'RustFS smoke',
        endpoint: endpoint,
        region: 'us-east-1',
        accessKey: accessKey,
        pathStyle: true,
      );
      final scope = db.scopeId(profile.id!, profile.endpoint, bucket);
      final runner = const IsolateScanRunner();
      final manager = ScanManager(db: db, runner: runner);
      addTearDown(manager.dispose);

      final request = ScanRequest(
        scopeId: scope,
        bucket: bucket,
        connection: connection,
        dbPath: dbPath,
      );
      manager.ensureScan(request);
      expect(manager.statusFor(scope).state, ScanState.scanning);
      await _waitUntil(() => manager.statusFor(scope).state == ScanState.complete);
      final status = manager.statusFor(scope);
      expect(status.lastError, isNull);
      expect(status.scannedCount, expectedKeys.length);
      expect(db.countObjects(scope), expectedKeys.length);
      expect(db.scanStatus(scope)!.state, ScanState.complete);

      final filtered = db.queryFiltered(
        scope,
        const BucketFilter(fragment: 'item_0042', category: FileTypeCategory.codeText),
      );
      expect(filtered.map((o) => o.key), ['bulk/item_0042.txt']);
      final images = db.queryFiltered(scope, const BucketFilter(category: FileTypeCategory.images));
      expect(images.map((o) => o.key), containsAll(['photos/a.jpg', 'photos/2024/x.png']));
      final weirdRow = db.queryFiltered(scope, const BucketFilter(fragment: 'weird name'));
      expect(weirdRow.single.key, 'photos/weird name + plus.txt');
      expect(weirdRow.single.type, FileTypeCategory.codeText);

      // Rescan clears and rebuilds with isolate + WAL while the UI connection reads.
      manager.rescan(request);
      await _waitUntil(
        () => manager.statusFor(scope).state == ScanState.scanning && manager.statusFor(scope).scannedCount == 0,
      );
      await _waitUntil(() => manager.statusFor(scope).state == ScanState.complete);
      expect(db.countObjects(scope), expectedKeys.length);
    },
    skip: skip,
  );
}
