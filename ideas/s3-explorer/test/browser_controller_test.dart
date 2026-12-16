import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:s3_explorer/features/browser/browser_controller.dart';
import 'package:s3_explorer/index/index_database.dart';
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

StorageObject _o(String key, {int size = 10, int sec = 0}) => StorageObject(
  key: key,
  size: size,
  lastModified: DateTime.utc(2024, 1, 1).add(Duration(seconds: sec)),
);

Future<void> _waitUntil(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > timeout) fail('Timed out waiting for condition');
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

class _Harness {
  _Harness(this.db, this.scanManager, this.controller, this.fake);

  final IndexDatabase db;
  final ScanManager scanManager;
  final BrowserController controller;
  final FakeStorageClient fake;

  void dispose() {
    controller.dispose();
    scanManager.dispose();
    db.dispose();
  }
}

_Harness _harness({
  required Map<String, List<StorageObject>> objects,
  String bucket = 'b',
  int pageSize = 1000,
  int filterPageSize = 200,
  Duration debounce = const Duration(milliseconds: 30),
  FakeStorageClient Function()? fakeFactory,
}) {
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
  final scope = db.scopeId(profile, 'http://localhost:9000', bucket);
  final fake = fakeFactory?.call() ?? FakeStorageClient(objectsByBucket: objects);
  final runner = InlineScanRunner(db: db.db, clientFor: (_) => fake);
  final scans = ScanManager(db: db, runner: runner);
  final controller = BrowserController(
    bucket: bucket,
    client: fake,
    db: db,
    scanManager: scans,
    scanRequest: ScanRequest(
      scopeId: scope,
      bucket: bucket,
      connection: _connection,
      dbPath: '/tmp/test.db',
    ),
    pageSize: pageSize,
    filterPageSize: filterPageSize,
    debounceDuration: debounce,
  );
  return _Harness(db, scans, controller, fake);
}

class _ControlledFake extends FakeStorageClient {
  _ControlledFake({super.objectsByBucket});

  bool holdFirstCall = false;
  final Completer<ObjectPage> firstCall = Completer<ObjectPage>();
  int calls = 0;
  CancelToken? heldToken;

  @override
  Future<ObjectPage> listPage({
    required String bucket,
    String prefix = '',
    String? delimiter,
    String? continuationToken,
    int maxKeys = 1000,
    CancelToken? cancel,
  }) {
    calls++;
    if (holdFirstCall && calls == 1) {
      listPageCalls.add(
        ListPageCall(
          bucket: bucket,
          prefix: prefix,
          delimiter: delimiter,
          continuationToken: continuationToken,
          maxKeys: maxKeys,
        ),
      );
      heldToken = cancel;
      lastCancelToken = cancel;
      return firstCall.future;
    }
    return super.listPage(
      bucket: bucket,
      prefix: prefix,
      delimiter: delimiter,
      continuationToken: continuationToken,
      maxKeys: maxKeys,
      cancel: cancel,
    );
  }
}

void main() {
  group('live listing', () {
    test('shows folders first then objects with relative names', () async {
      final h = _harness(
        objects: {
          'b': [
            _o('Alpha.txt'),
            _o('cover.png', size: 40),
            _o('readme', size: 5),
            _o('zeta.txt'),
            _o('docs/a.txt'),
            _o('docs/b.pdf', size: 20),
            _o('docs/'),
            _o('empty/.keep', size: 1),
            _o('photos/a.jpg', size: 30, sec: 5),
          ],
        },
      );
      addTearDown(h.dispose);
      await h.controller.loadInitial();
      expect(h.controller.loadingInitial, isFalse);
      expect(h.controller.liveError, isNull);
      expect(h.controller.liveHasMore, isFalse);
      expect(h.controller.visibleRows.map((r) => r.name), [
        'docs',
        'empty',
        'photos',
        'Alpha.txt',
        'cover.png',
        'readme',
        'zeta.txt',
      ]);
      expect(h.controller.visibleRows.map((r) => r.isFolder), [true, true, true, false, false, false, false]);
      final photosFolder = h.controller.visibleRows.firstWhere((r) => r.name == 'photos');
      expect(photosFolder.key, 'photos/');
      final cover = h.controller.rows.firstWhere((r) => r.name == 'cover.png');
      expect(cover.type, FileTypeCategory.images);

      expect(h.fake.listPageCalls.first.bucket, 'b');
      expect(h.fake.listPageCalls.first.prefix, '');
      expect(h.fake.listPageCalls.first.delimiter, '/');
      expect(h.fake.listPageCalls.first.continuationToken, isNull);
      expect(h.fake.listPageCalls.first.maxKeys, 1000);
    });

    test('opening folders sets prefix, breadcrumbs and skips the folder marker', () async {
      final h = _harness(
        objects: {
          'b': [
            _o('docs/'),
            _o('docs/a.txt'),
            _o('docs/b.pdf'),
            _o('photos/2024/x.png'),
          ],
        },
      );
      addTearDown(h.dispose);
      await h.controller.loadInitial();
      await h.controller.openFolder('docs');
      expect(h.controller.prefix, 'docs/');
      expect(h.controller.visibleRows.map((r) => r.name), ['a.txt', 'b.pdf']);
      expect(h.controller.breadcrumbs.map((b) => b.label), ['b', 'docs']);
      expect(h.controller.breadcrumbs.map((b) => b.prefix), ['', 'docs/']);

      await h.controller.openFolder('photos/2024/');
      expect(h.controller.visibleRows.map((r) => r.name), ['x.png']);
      expect(h.controller.breadcrumbs.map((b) => b.label), ['b', 'photos', '2024']);

      await h.controller.openFolder('');
      expect(h.controller.breadcrumbs.map((b) => b.label), ['b']);
      expect(h.controller.visibleRows.map((r) => r.name), ['docs', 'photos']);
    });

    test('pages with 1000-key-style lookahead: loadMore appends the next page', () async {
      final h = _harness(
        objects: {
          'b': [
            _o('Alpha.txt'),
            _o('readme'),
            _o('zeta.txt'),
            _o('docs/a.txt'),
            _o('empty/.keep'),
            _o('photos/a.jpg'),
          ],
        },
        pageSize: 2,
      );
      addTearDown(h.dispose);
      await h.controller.loadInitial();
      expect(h.controller.visibleRows.map((r) => r.name), ['docs', 'Alpha.txt']);
      expect(h.controller.liveHasMore, isTrue);

      await h.controller.loadMoreLive();
      expect(h.controller.visibleRows.map((r) => r.name), ['docs', 'Alpha.txt', 'empty', 'photos']);
      expect(h.controller.liveHasMore, isTrue);

      await h.controller.loadMoreLive();
      expect(h.controller.visibleRows.map((r) => r.name), [
        'docs',
        'Alpha.txt',
        'empty',
        'photos',
        'readme',
        'zeta.txt',
      ]);
      expect(h.controller.liveHasMore, isFalse);
      expect(h.fake.listPageCalls.map((c) => c.maxKeys), [2, 2, 2]);
      expect(h.fake.listPageCalls[1].continuationToken, isNotNull);

      await h.controller.loadMoreLive();
      expect(h.fake.listPageCalls.length, 3);
    });

    test('initial error keeps a message and Retry reloads', () async {
      final h = _harness(
        objects: {
          'b': [_o('a.txt')],
        },
      );
      addTearDown(h.dispose);
      h.fake.failListPageAt[1] = const StorageException(
        StorageErrorKind.endpoint,
        'Cannot reach the endpoint. Check the URL and network.',
      );
      await h.controller.loadInitial();
      expect(h.controller.visibleRows, isEmpty);
      expect(h.controller.loadingInitial, isFalse);
      expect(h.controller.liveError, contains('Cannot reach'));

      h.fake.failListPageAt.clear();
      await h.controller.retryLive();
      expect(h.controller.liveError, isNull);
      expect(h.controller.visibleRows.map((r) => r.name), ['a.txt']);
    });

    test('load-more error keeps loaded rows and retry fetches the same page', () async {
      final h = _harness(
        objects: {
          'b': [_o('Alpha.txt'), _o('readme'), _o('zeta.txt')],
        },
        pageSize: 2,
      );
      addTearDown(h.dispose);
      await h.controller.loadInitial();
      // Root has no folders, so page 1 has Alpha.txt and readme.
      expect(h.controller.visibleRows.map((r) => r.name), ['Alpha.txt', 'readme']);
      h.fake.failListPageAt[2] = const StorageException(
        StorageErrorKind.endpoint,
        'Connection dropped.',
      );
      await h.controller.loadMoreLive();
      expect(h.controller.visibleRows.map((r) => r.name), ['Alpha.txt', 'readme']);
      expect(h.controller.liveError, 'Connection dropped.');
      expect(h.controller.loadingMore, isFalse);
      expect(h.controller.liveHasMore, isTrue);

      h.fake.failListPageAt.clear();
      await h.controller.retryLive();
      expect(h.controller.liveError, isNull);
      expect(h.controller.visibleRows.map((r) => r.name), ['Alpha.txt', 'readme', 'zeta.txt']);
      expect(h.fake.listPageCalls.length, 3);
    });

    test('changing folder cancels the stale request and ignores its late result', () async {
      final controlled = _ControlledFake(
        objectsByBucket: {
          'b': [_o('docs/a.txt'), _o('root.txt')],
        },
      )..holdFirstCall = true;
      final h = _harness(objects: {}, fakeFactory: () => controlled);
      addTearDown(h.dispose);

      final firstLoad = h.controller.loadInitial();
      await Future<void>.delayed(Duration.zero);
      expect(controlled.calls, 1);
      final firstToken = controlled.heldToken;

      await h.controller.openFolder('docs');
      expect(firstToken?.isCancelled, isTrue);
      expect(h.controller.visibleRows.map((r) => r.name), ['a.txt']);

      controlled.firstCall.complete(
        ObjectPage(
          objects: [_o('root.txt')],
          isTruncated: true,
          nextToken: 'stale',
        ),
      );
      await firstLoad;
      expect(h.controller.visibleRows.map((r) => r.name), ['a.txt']);
      expect(h.controller.prefix, 'docs/');
    });
  });

  group('filters and scan', () {
    Map<String, List<StorageObject>> catalog() {
      final objects = <StorageObject>[];
      for (var i = 0; i < 300; i++) {
        objects.add(_o('photos/img_${i.toString().padLeft(3, '0')}.jpg', size: 1000 + i, sec: i));
      }
      for (var i = 0; i < 100; i++) {
        objects.add(_o('docs/doc_${i.toString().padLeft(3, '0')}.pdf', size: 2000 + i, sec: i));
      }
      for (var i = 0; i < 50; i++) {
        objects.add(_o('notes/notes_${i.toString().padLeft(3, '0')}.txt', size: 10 + i, sec: i));
      }
      return {'b': objects};
    }

    test('category filter triggers one scan, queries the whole bucket and pages 200 rows', () async {
      final h = _harness(objects: catalog());
      addTearDown(h.dispose);
      await h.controller.loadInitial();
      expect(h.controller.filterActive, isFalse);
      expect(h.controller.visibleRows.map((r) => r.name), ['docs', 'notes', 'photos']);
      expect(h.scanManager.statusFor(h.controller.scopeId).state, ScanState.idle);

      h.controller.setCategory(FileTypeCategory.images);
      expect(h.controller.filterActive, isTrue);
      expect(h.controller.scanStatus.state, ScanState.scanning);
      await _waitUntil(() => h.controller.scanStatus.state == ScanState.complete);
      expect(h.controller.scanStatus.scannedCount, 450);

      expect(h.controller.filteredRows.length, 200);
      expect(h.controller.filterHasMore, isTrue);
      expect(h.controller.filteredRows.every((r) => !r.isFolder), isTrue);
      expect(h.controller.filteredRows.first.name, 'photos/img_000.jpg');
      expect(h.controller.filteredRows.first.key, 'photos/img_000.jpg');
      expect(h.controller.visibleRows, same(h.controller.filteredRows));

      await h.controller.loadMoreFiltered();
      expect(h.controller.filteredRows.length, 300);
      expect(h.controller.filterHasMore, isFalse);
      expect(h.controller.filteredRows.every((r) => r.name.contains('/')), isTrue);

      h.controller.clearFilters();
      expect(h.controller.filterActive, isFalse);
      expect(h.controller.filteredRows, isEmpty);
      expect(h.controller.visibleRows.map((r) => r.name), ['docs', 'notes', 'photos']);
      // Scan stays complete; no second scan starts.
      expect(h.fake.listPageCalls.length, 2); // 1 live page + 1 scan page? scan is 450 -> 1 page
    });

    test('name fragment is debounced by 250ms by default', () async {
      final h = _harness(
        objects: {
          'b': [_o('photos/x.jpg'), _o('docs/y.pdf'), _o('pho.txt')],
        },
        debounce: const Duration(milliseconds: 250),
      );
      addTearDown(h.dispose);
      await h.controller.loadInitial();
      h.controller.setFragment('pho');
      expect(h.controller.filterActive, isFalse);
      expect(h.controller.scanStatus.state, ScanState.idle);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(h.controller.filterActive, isFalse);
      expect(h.controller.scanStatus.state, ScanState.idle);
      await _waitUntil(() => h.controller.filterActive);
      expect(h.controller.filter.fragment, 'pho');
      await _waitUntil(() => h.controller.scanStatus.state == ScanState.complete);
      expect(h.controller.filteredRows.map((r) => r.key), ['pho.txt', 'photos/x.jpg']);
    });

    test('fragment, type and size filters combine', () async {
      final h = _harness(
        objects: {
          'b': [
            _o('photos/a.jpg', size: 100),
            _o('photos/b.jpg', size: 300),
            _o('docs/c.pdf', size: 200),
            _o('docs/d.PDF', size: 50),
            _o('photos/beach_c.jpg', size: 150),
            _o('x.txt', size: 10),
          ],
        },
        debounce: const Duration(milliseconds: 10),
      );
      addTearDown(h.dispose);
      await h.controller.loadInitial();

      h.controller.setCategory(FileTypeCategory.images);
      await _waitUntil(() => h.controller.scanStatus.state == ScanState.complete);
      expect(h.controller.filteredRows.map((r) => r.key), ['photos/a.jpg', 'photos/b.jpg', 'photos/beach_c.jpg']);

      h.controller.setSizeRange(100, 200);
      expect(h.controller.filteredRows.map((r) => r.key), ['photos/a.jpg', 'photos/beach_c.jpg']);

      h.controller.setFragment('BEACH');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(h.controller.filteredRows.map((r) => r.key), ['photos/beach_c.jpg']);
      expect(h.controller.filter.category, FileTypeCategory.images);
      expect(h.controller.filter.fragment, 'BEACH');

      h.controller.setFragment('');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(h.controller.filteredRows.map((r) => r.key), ['photos/a.jpg', 'photos/beach_c.jpg']);

      h.controller.setCategory(FileTypeCategory.documents);
      expect(h.controller.filteredRows.map((r) => r.key), ['docs/c.pdf']);
      h.controller.setSizeRange(null, null);
      expect(h.controller.filteredRows.map((r) => r.key), ['docs/c.pdf', 'docs/d.PDF']);

      h.controller.clearFilters();
      expect(h.controller.filter.isActive, isFalse);
      expect(h.controller.filter.fragment, '');
      expect(h.controller.filter.category, isNull);
      expect(h.controller.filter.minBytes, isNull);
      expect(h.controller.filter.maxBytes, isNull);
    });

    test('sorting by size and name toggles direction in both orders', () async {
      final h = _harness(
        objects: {
          'b': [
            _o('photos/b.jpg', size: 300, sec: 1),
            _o('photos/a.jpg', size: 100, sec: 2),
            _o('photos/c.jpg', size: 200, sec: 3),
          ],
        },
      );
      addTearDown(h.dispose);
      await h.controller.loadInitial();
      h.controller.setCategory(FileTypeCategory.images);
      await _waitUntil(() => h.controller.scanStatus.state == ScanState.complete);
      expect(h.controller.filteredRows.map((r) => r.name), ['photos/a.jpg', 'photos/b.jpg', 'photos/c.jpg']);
      expect(h.controller.filter.sortField, SortField.name);
      expect(h.controller.filter.sortDirection, SortDirection.asc);

      h.controller.setSort(SortField.size);
      expect(h.controller.filteredRows.map((r) => r.name), ['photos/a.jpg', 'photos/c.jpg', 'photos/b.jpg']);
      h.controller.setSort(SortField.size);
      expect(h.controller.filteredRows.map((r) => r.name), ['photos/b.jpg', 'photos/c.jpg', 'photos/a.jpg']);
      expect(h.controller.filter.sortDirection, SortDirection.desc);

      h.controller.setSort(SortField.name);
      expect(h.controller.filteredRows.map((r) => r.name), ['photos/a.jpg', 'photos/b.jpg', 'photos/c.jpg']);
      h.controller.setSort(SortField.name);
      expect(h.controller.filteredRows.map((r) => r.name), ['photos/c.jpg', 'photos/b.jpg', 'photos/a.jpg']);
    });

    test('cancel keeps rows, retry resumes from page 1 and completes', () async {
      final h = _harness(
        objects: {
          'b': [
            for (var i = 0; i < 2500; i++)
              _o('file_${i.toString().padLeft(5, '0')}.txt', size: i + 1, sec: i),
          ],
        },
        debounce: const Duration(milliseconds: 5),
      );
      addTearDown(h.dispose);
      h.fake.listPageDelay = const Duration(milliseconds: 20);
      await h.controller.loadInitial();
      h.controller.setFragment('file_');
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await _waitUntil(() => h.controller.scanStatus.state == ScanState.scanning);
      h.controller.cancelScan();
      await _waitUntil(() => h.controller.scanStatus.state == ScanState.idle);
      final kept = h.controller.scanStatus.scannedCount;
      expect(kept, greaterThanOrEqualTo(0));
      expect(h.db.countObjects(h.controller.scopeId), kept);

      h.controller.retryScan();
      await _waitUntil(() => h.controller.scanStatus.state == ScanState.scanning);
      await _waitUntil(() => h.controller.scanStatus.state == ScanState.complete, timeout: const Duration(seconds: 10));
      expect(h.controller.scanStatus.scannedCount, 2500);
      expect(h.controller.filteredRows.length, 200);
      expect(h.controller.filteredRows.first.name, 'file_00000.txt');
    });
  });

  group('scan events', () {
    test('a scan from another bucket does not refresh this filter', () async {
      final db = IndexDatabase.inMemory();
      addTearDown(db.dispose);
      final profile = db.insertProfile(
        const StorageProfile(
          name: 'Test',
          endpoint: 'http://localhost:9000',
          region: 'us-east-1',
          accessKey: 'AK',
          pathStyle: true,
        ),
      );
      final scopeA = db.scopeId(profile, 'http://localhost:9000', 'a');
      final scopeB = db.scopeId(profile, 'http://localhost:9000', 'b');
      final fake = FakeStorageClient(objectsByBucket: {
        'a': [_o('a.jpg'), _o('a.txt')],
        'b': [_o('b.jpg')],
      });
      final runner = InlineScanRunner(db: db.db, clientFor: (_) => fake);
      final scans = ScanManager(db: db, runner: runner);
      addTearDown(scans.dispose);
      final a = BrowserController(
        bucket: 'a',
        client: fake,
        db: db,
        scanManager: scans,
        scanRequest: ScanRequest(scopeId: scopeA, bucket: 'a', connection: _connection, dbPath: '/tmp/t.db'),
        debounceDuration: const Duration(milliseconds: 5),
      );
      final b = BrowserController(
        bucket: 'b',
        client: fake,
        db: db,
        scanManager: scans,
        scanRequest: ScanRequest(scopeId: scopeB, bucket: 'b', connection: _connection, dbPath: '/tmp/t.db'),
        debounceDuration: const Duration(milliseconds: 5),
      );
      addTearDown(a.dispose);
      addTearDown(b.dispose);

      await a.loadInitial();
      await b.loadInitial();
      a.setCategory(FileTypeCategory.images);
      b.setCategory(FileTypeCategory.images);
      await _waitUntil(() =>
          a.scanStatus.state == ScanState.complete && b.scanStatus.state == ScanState.complete);
      expect(a.filteredRows.map((r) => r.key), ['a.jpg']);
      expect(b.filteredRows.map((r) => r.key), ['b.jpg']);
      await b.loadMoreFiltered();
      expect(b.filteredRows.map((r) => r.key), ['b.jpg']);
    });
  });
}
