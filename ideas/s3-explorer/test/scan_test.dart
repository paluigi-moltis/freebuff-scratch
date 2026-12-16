import 'package:flutter_test/flutter_test.dart';
import 'package:s3_explorer/index/index_database.dart';
import 'package:s3_explorer/index/scan_engine.dart';
import 'package:s3_explorer/index/scan_manager.dart';
import 'package:s3_explorer/index/scan_runner.dart';
import 'package:s3_explorer/models/filter_spec.dart';
import 'package:s3_explorer/models/object_models.dart';
import 'package:s3_explorer/models/scan_status.dart';
import 'package:s3_explorer/models/storage_profile.dart';
import 'package:s3_explorer/storage/storage_client.dart';

import 'fakes/fake_storage_client.dart';
import 'fakes/scan_fakes.dart';

const _connection = StorageConnection(
  endpoint: 'http://localhost:9000',
  region: 'us-east-1',
  accessKey: 'AK',
  secretKey: 'SK',
  pathStyle: true,
);

ScanRequest _request({required int scopeId, required String bucket, String dbPath = '/tmp/x.db'}) =>
    ScanRequest(scopeId: scopeId, bucket: bucket, connection: _connection, dbPath: dbPath);

List<StorageObject> _objects(int count, {String prefix = 'file_'}) {
  final base = DateTime.utc(2024, 1, 1);
  return [
    for (var i = 0; i < count; i++)
      StorageObject(
        key: '$prefix${i.toString().padLeft(5, '0')}.txt',
        size: i + 1,
        lastModified: base.add(Duration(seconds: i)),
      ),
  ];
}

Future<void> _waitUntil(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > timeout) fail('Timed out waiting for condition');
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

void main() {
  group('ScanEngine', () {
    late IndexDatabase db;
    late int scope;

    setUp(() {
      db = IndexDatabase.inMemory();
      final profile = db.insertProfile(
        const StorageProfile(
          name: 'Test',
          endpoint: 'http://localhost:9000',
          region: 'us-east-1',
          accessKey: 'AK',
          pathStyle: true,
        ),
      );
      scope = db.scopeId(profile, 'http://localhost:9000', 'b');
    });

    tearDown(() => db.dispose());

    test('scans every page, upserts and marks complete', () async {
      final fake = FakeStorageClient(
        objectsByBucket: {'b': [..._objects(2500), const StorageObject(key: 'folder/', size: 0)]},
      );
      final engine = ScanEngine(db: db.db, client: fake, scopeId: scope, bucket: 'b');
      final progress = <int>[];
      final count = await engine.run(
        clearExisting: false,
        isCancelled: () => false,
        onProgress: progress.add,
      );
      expect(count, 2501);
      expect(fake.listPageCalls.length, 3);
      expect(fake.listPageCalls.every((c) => c.delimiter == null && c.prefix.isEmpty && c.maxKeys == 1000), isTrue);
      expect(fake.listPageCalls.first.continuationToken, isNull);
      expect(fake.listPageCalls[1].continuationToken, isNotNull);
      expect(progress, [1000, 2000, 2501]);
      final status = db.scanStatus(scope)!;
      expect(status.state, ScanState.complete);
      expect(status.scannedCount, 2501);
      expect(status.lastError, isNull);
      expect(status.startedUtc, isNotNull);
      expect(status.finishedUtc, isNotNull);
      final rows = db.queryFiltered(scope, const BucketFilter(), limit: 5000);
      expect(rows.length, 2501);
      final first = rows.firstWhere((o) => o.key == 'file_00000.txt');
      expect(first.sizeBytes, 1);
      expect(first.modifiedUtc, DateTime.utc(2024, 1, 1).millisecondsSinceEpoch ~/ 1000);
      expect(rows.any((o) => o.key == 'folder/'), isTrue);
    });

    test('empty bucket completes with zero objects', () async {
      final fake = FakeStorageClient(objectsByBucket: {'b': []});
      final engine = ScanEngine(db: db.db, client: fake, scopeId: scope, bucket: 'b');
      final count = await engine.run(clearExisting: false, isCancelled: () => false);
      expect(count, 0);
      expect(db.scanStatus(scope)!.state, ScanState.complete);
      expect(db.countObjects(scope), 0);
    });

    test('stopping between pages keeps indexed rows and marks idle', () async {
      final fake = FakeStorageClient(objectsByBucket: {'b': _objects(2500)});
      final engine = ScanEngine(db: db.db, client: fake, scopeId: scope, bucket: 'b');
      var cancelled = false;
      await expectLater(
        engine.run(
          clearExisting: false,
          isCancelled: () => cancelled,
          onProgress: (count) {
            if (count >= 1000) cancelled = true;
          },
        ),
        throwsA(isA<ScanCancelledException>().having((e) => e.count, 'count', 1000)),
      );
      expect(fake.listPageCalls.length, 1);
      expect(db.countObjects(scope), 1000);
      final status = db.scanStatus(scope)!;
      expect(status.state, ScanState.idle);
      expect(status.scannedCount, 1000);
      expect(status.finishedUtc, isNotNull);
    });

    test('token cancel during a page fetch keeps prior rows', () async {
      final fake = FakeStorageClient(
        objectsByBucket: {'b': _objects(2500)},
        listPageDelay: const Duration(milliseconds: 30),
      );
      final engine = ScanEngine(db: db.db, client: fake, scopeId: scope, bucket: 'b');
      final token = CancelToken();
      final future = engine.run(
        clearExisting: false,
        isCancelled: () => false,
        token: token,
      );
      Future<void>.delayed(const Duration(milliseconds: 5), token.cancel);
      await expectLater(future, throwsA(isA<ScanCancelledException>()));
      expect(db.scanStatus(scope)!.state, ScanState.idle);
      expect(db.countObjects(scope), 0);
    });

    test('failure keeps rows, then a restart from page 1 does not duplicate', () async {
      final fake = FakeStorageClient(
        objectsByBucket: {'b': _objects(2500)},
        failListPageAt: {
          2: const StorageException(StorageErrorKind.endpoint, 'Cannot reach the endpoint. Check the URL and network.'),
        },
      );
      final engine = ScanEngine(db: db.db, client: fake, scopeId: scope, bucket: 'b');
      await expectLater(
        engine.run(clearExisting: false, isCancelled: () => false),
        throwsA(isA<StorageException>()),
      );
      final failed = db.scanStatus(scope)!;
      expect(failed.state, ScanState.failed);
      expect(failed.lastError, contains('Cannot reach'));
      expect(failed.scannedCount, 1000);
      expect(db.countObjects(scope), 1000);

      fake.failListPageAt.clear();
      final second = FakeStorageClient(objectsByBucket: {'b': _objects(2500)});
      final engine2 = ScanEngine(db: db.db, client: second, scopeId: scope, bucket: 'b');
      final count = await engine2.run(clearExisting: false, isCancelled: () => false);
      expect(count, 2500);
      expect(second.listPageCalls.first.continuationToken, isNull);
      expect(second.listPageCalls.length, 3);
      expect(db.countObjects(scope), 2500);
      expect(db.scanStatus(scope)!.state, ScanState.complete);
    });

    test('clearExisting removes stale rows from an earlier scan', () async {
      db.insertObjectsPage(scope, [
        const IndexedObject(key: 'old.txt', sizeBytes: 1, modifiedUtc: 0, type: FileTypeCategory.other),
      ]);
      final fake = FakeStorageClient(objectsByBucket: {'b': _objects(5)});
      final engine = ScanEngine(db: db.db, client: fake, scopeId: scope, bucket: 'b');
      final count = await engine.run(clearExisting: true, isCancelled: () => false);
      expect(count, 5);
      expect(db.countObjects(scope), 5);
      final rows = db.queryFiltered(scope, const BucketFilter(), limit: 10);
      expect(rows.any((o) => o.key == 'old.txt'), isFalse);
    });

    test('truncated page without a token stops instead of looping', () async {
      final fake = _TruncatedNoTokenClient(_objects(3));
      final engine = ScanEngine(db: db.db, client: fake, scopeId: scope, bucket: 'b');
      final count = await engine.run(clearExisting: false, isCancelled: () => false);
      expect(count, 3);
      expect(fake.calls, 1);
      expect(db.scanStatus(scope)!.state, ScanState.complete);
    });

    test('repeated continuation token fails the scan', () async {
      final fake = _SameTokenClient(_objects(3));
      final engine = ScanEngine(db: db.db, client: fake, scopeId: scope, bucket: 'b');
      await expectLater(
        engine.run(clearExisting: false, isCancelled: () => false),
        throwsA(isA<StorageException>()),
      );
      expect(db.scanStatus(scope)!.state, ScanState.failed);
    });
  });

  group('ScanManager with manual runner', () {
    late IndexDatabase db;
    late ManualScanRunner runner;
    late ScanManager manager;
    late int scopeA;
    late int scopeB;
    late int scopeC;

    setUp(() {
      db = IndexDatabase.inMemory();
      final profile = db.insertProfile(
        const StorageProfile(
          name: 'Test',
          endpoint: 'http://localhost:9000',
          region: 'us-east-1',
          accessKey: 'AK',
          pathStyle: true,
        ),
      );
      scopeA = db.scopeId(profile, 'http://localhost:9000', 'a');
      scopeB = db.scopeId(profile, 'http://localhost:9000', 'b');
      scopeC = db.scopeId(profile, 'http://localhost:9000', 'c');
      runner = ManualScanRunner();
      manager = ScanManager(db: db, runner: runner, clock: () => DateTime.utc(2026, 1, 1));
    });

    tearDown(() {
      manager.dispose();
      db.dispose();
    });

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    test('one scan at a time: second request waits, then starts', () async {
      manager.ensureScan(_request(scopeId: scopeA, bucket: 'a'));
      manager.ensureScan(_request(scopeId: scopeB, bucket: 'b'));
      expect(manager.statusFor(scopeA).state, ScanState.scanning);
      expect(manager.statusFor(scopeB).state, ScanState.waiting);
      expect(runner.starts.length, 1);
      expect(runner.starts.first.request.scopeId, scopeA);

      runner.starts[0].progress(1000);
      await settle();
      expect(manager.statusFor(scopeA).scannedCount, 1000);
      expect(db.scanStatus(scopeA)!.scannedCount, 1000);

      runner.starts[0].done(2500);
      await settle();
      expect(manager.statusFor(scopeA).state, ScanState.complete);
      expect(manager.statusFor(scopeA).scannedCount, 2500);
      expect(runner.starts[0].disposed, isTrue);
      expect(runner.starts.length, 2);
      expect(runner.starts[1].request.scopeId, scopeB);
      expect(manager.statusFor(scopeB).state, ScanState.scanning);

      runner.starts[1].done(0);
      await settle();
      expect(manager.statusFor(scopeB).state, ScanState.complete);
      expect(db.scanStatus(scopeB)!.state, ScanState.complete);
    });

    test('complete scans are not restarted by ensureScan', () async {
      manager.ensureScan(_request(scopeId: scopeA, bucket: 'a'));
      runner.starts[0].done(5);
      await settle();
      manager.ensureScan(_request(scopeId: scopeA, bucket: 'a'));
      expect(runner.starts.length, 1);
    });

    test('cancel waiting removes it from the queue and leaves rows', () async {
      manager.ensureScan(_request(scopeId: scopeA, bucket: 'a'));
      manager.ensureScan(_request(scopeId: scopeB, bucket: 'b'));
      manager.ensureScan(_request(scopeId: scopeC, bucket: 'c'));
      manager.cancel(scopeB);
      await settle();
      expect(manager.statusFor(scopeB).state, ScanState.idle);

      runner.starts[0].done(1);
      await settle();
      expect(runner.starts.length, 2);
      expect(runner.starts[1].request.scopeId, scopeC);
      expect(manager.statusFor(scopeB).state, ScanState.idle);
    });

    test('cancel active asks the handle and marks idle on the cancelled event', () async {
      manager.ensureScan(_request(scopeId: scopeA, bucket: 'a'));
      manager.ensureScan(_request(scopeId: scopeB, bucket: 'b'));
      runner.starts[0].progress(700);
      await settle();
      manager.cancel(scopeA);
      expect(runner.starts[0].cancelCalled, isTrue);
      expect(manager.statusFor(scopeA).state, ScanState.scanning);

      runner.starts[0].cancelled(700);
      await settle();
      expect(manager.statusFor(scopeA).state, ScanState.idle);
      expect(manager.statusFor(scopeA).scannedCount, 700);
      expect(runner.starts.length, 2);
      expect(manager.statusFor(scopeB).state, ScanState.scanning);
    });

    test('failure sets error, starts next, and retry starts from page 1 without reset', () async {
      manager.ensureScan(_request(scopeId: scopeA, bucket: 'a'));
      manager.ensureScan(_request(scopeId: scopeB, bucket: 'b'));
      runner.starts[0].failed('Connection dropped.');
      await settle();
      expect(manager.statusFor(scopeA).state, ScanState.failed);
      expect(manager.statusFor(scopeA).lastError, 'Connection dropped.');
      expect(runner.starts.length, 2);

      manager.retry(_request(scopeId: scopeA, bucket: 'a'));
      expect(manager.statusFor(scopeA).state, ScanState.waiting);
      expect(runner.starts.length, 2);

      runner.starts[1].done(3);
      await settle();
      expect(runner.starts.length, 3);
      expect(runner.starts[2].request.scopeId, scopeA);
      expect(runner.starts[2].reset, isFalse);
      expect(manager.statusFor(scopeA).state, ScanState.scanning);
      expect(manager.statusFor(scopeA).lastError, isNull);
    });

    test('rescan while active cancels, clears rows and starts a reset scan', () async {
      db.insertObjectsPage(scopeA, [
        const IndexedObject(key: 'stale.txt', sizeBytes: 1, modifiedUtc: 0, type: FileTypeCategory.other),
      ]);
      manager.ensureScan(_request(scopeId: scopeA, bucket: 'a'));
      manager.rescan(_request(scopeId: scopeA, bucket: 'a'));
      expect(runner.starts[0].cancelCalled, isTrue);
      runner.starts[0].cancelled(1);
      await settle();
      expect(runner.starts.length, 2);
      expect(runner.starts[1].reset, isTrue);
      expect(manager.statusFor(scopeA).state, ScanState.scanning);
      expect(manager.statusFor(scopeA).scannedCount, 0);
      expect(db.countObjects(scopeA), 0);
    });

    test('rescan while waiting replaces the queued scan with a reset scan', () async {
      manager.ensureScan(_request(scopeId: scopeA, bucket: 'a'));
      manager.ensureScan(_request(scopeId: scopeB, bucket: 'b'));
      manager.rescan(_request(scopeId: scopeB, bucket: 'b'));
      expect(manager.statusFor(scopeB).state, ScanState.waiting);
      runner.starts[0].done(0);
      await settle();
      expect(runner.starts.length, 2);
      expect(runner.starts[1].request.scopeId, scopeB);
      expect(runner.starts[1].reset, isTrue);
    });

    test('stale scanning rows reset on startup', () {
      db.writeScanStatus(ScanStatus(scopeId: scopeA, state: ScanState.scanning, scannedCount: 9));
      final fresh = ScanManager(db: db, runner: ManualScanRunner());
      expect(fresh.statusFor(scopeA).state, ScanState.idle);
      expect(fresh.statusFor(scopeA).scannedCount, 9);
      fresh.dispose();
    });
  });

  group('ScanManager with inline runner', () {
    test('runs a real engine scan through the manager', () async {
      final db = IndexDatabase.inMemory();
      final profile = db.insertProfile(
        const StorageProfile(
          name: 'Test',
          endpoint: 'http://localhost:9000',
          region: 'us-east-1',
          accessKey: 'AK',
          pathStyle: true,
        ),
      );
      final scope = db.scopeId(profile, 'http://localhost:9000', 'b');
      final fake = FakeStorageClient(objectsByBucket: {'b': _objects(2100)});
      final runner = InlineScanRunner(db: db.db, clientFor: (_) => fake);
      final manager = ScanManager(db: db, runner: runner);
      manager.ensureScan(_request(scopeId: scope, bucket: 'b'));
      expect(manager.statusFor(scope).state, ScanState.scanning);
      await _waitUntil(() => manager.statusFor(scope).state == ScanState.complete);
      expect(manager.statusFor(scope).scannedCount, 2100);
      expect(db.countObjects(scope), 2100);
      manager.dispose();
      db.dispose();
    });
  });
}

class _TruncatedNoTokenClient extends FakeStorageClient {
  _TruncatedNoTokenClient(List<StorageObject> objects)
    : super(objectsByBucket: {'b': objects});

  int calls = 0;

  @override
  Future<ObjectPage> listPage({
    required String bucket,
    String prefix = '',
    String? delimiter,
    String? continuationToken,
    int maxKeys = 1000,
    CancelToken? cancel,
  }) async {
    calls++;
    return ObjectPage(objects: objectsByBucket[bucket] ?? const [], isTruncated: true);
  }
}

class _SameTokenClient extends FakeStorageClient {
  _SameTokenClient(List<StorageObject> objects)
    : super(objectsByBucket: {'b': objects});

  @override
  Future<ObjectPage> listPage({
    required String bucket,
    String prefix = '',
    String? delimiter,
    String? continuationToken,
    int maxKeys = 1000,
    CancelToken? cancel,
  }) async {
    return ObjectPage(
      objects: objectsByBucket[bucket] ?? const [],
      isTruncated: true,
      nextToken: 'same-token',
    );
  }
}
