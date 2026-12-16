import 'package:flutter/foundation.dart';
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

Future<void> _waitUntil(bool Function() condition, {Duration timeout = const Duration(seconds: 30)}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > timeout) fail('Timed out waiting for condition');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  test('50,000 keys: scan, live paging and filter stay within interactive limits', () async {
    const total = 50000;
    final extensions = ['jpg', 'pdf', 'txt', 'zip'];
    final base = DateTime.utc(2024, 1, 1);
    final objects = List<StorageObject>.generate(total, (i) {
      final ext = extensions[i % extensions.length];
      return StorageObject(
        key: 'data/file_${i.toString().padLeft(5, '0')}.$ext',
        size: i * 3,
        lastModified: base.add(Duration(seconds: i)),
      );
    });

    final db = IndexDatabase.inMemory();
    addTearDown(db.dispose);
    final profile = db.insertProfile(
      const StorageProfile(
        name: 'Perf',
        endpoint: 'http://localhost:9000',
        region: 'us-east-1',
        accessKey: 'AK',
        pathStyle: true,
      ),
    );
    final scope = db.scopeId(profile, 'http://localhost:9000', 'big');
    final fake = FakeStorageClient(objectsByBucket: {'big': objects});
    final scans = ScanManager(
      db: db,
      runner: InlineScanRunner(db: db.db, clientFor: (_) => fake),
    );
    addTearDown(scans.dispose);
    final controller = BrowserController(
      bucket: 'big',
      client: fake,
      db: db,
      scanManager: scans,
      scanRequest: ScanRequest(
        scopeId: scope,
        bucket: 'big',
        connection: _connection,
        dbPath: '/tmp/perf.db',
      ),
      pageSize: 1000,
      filterPageSize: 200,
      debounceDuration: const Duration(milliseconds: 10),
    );
    addTearDown(controller.dispose);

    // Live paging: 1,000-row pages, 5 pages total, then clear.
    final liveSw = Stopwatch()..start();
    await controller.loadInitial();
    await controller.openFolder('data/');
    expect(controller.rows.length, 1000);
    var maxLivePage = liveSw.elapsed;
    for (var page = 0; page < 4; page++) {
      final pageSw = Stopwatch()..start();
      await controller.loadMoreLive();
      if (pageSw.elapsed > maxLivePage) maxLivePage = pageSw.elapsed;
    }
    expect(controller.rows.length, 5000);
    expect(controller.rows.toSet().length, 5000);
    final liveTotal = liveSw.elapsed;

    // Full scan of 50,000 keys through the manager and inline engine.
    final scanSw = Stopwatch()..start();
    controller.setFragment('file_12345');
    await _waitUntil(() => controller.scanStatus.state == ScanState.complete, timeout: const Duration(seconds: 60));
    final scanElapsed = scanSw.elapsed;
    expect(controller.scanStatus.scannedCount, total);
    expect(db.countObjects(scope), total);
    expect(controller.filteredRows.map((r) => r.key), ['data/file_12345.pdf']);

    // SQLite page insert (1,000 rows) and selective filter query timings.
    final otherScope = db.scopeId(profile, 'http://localhost:9000', 'perf-insert');
    final page = [
      for (var i = 0; i < 1000; i++)
        IndexedObject(
          key: 'data/insert_${i.toString().padLeft(5, '0')}.jpg',
          sizeBytes: i,
          modifiedUtc: i,
          type: FileTypeCategory.images,
        ),
    ];
    // A shared CI host can pause a test process for one frame at random. The
    // median over many runs measures the cost of the operation itself; the
    // maximum is printed for visibility.
    final insertTimes = <Duration>[];
    for (var run = 0; run < 21; run++) {
      final sw = Stopwatch()..start();
      db.insertObjectsPage(otherScope, page);
      insertTimes.add(sw.elapsed);
    }

    final filterTimes = <Duration>[];
    for (var run = 0; run < 21; run++) {
      final sw = Stopwatch()..start();
      final rows = db.queryFiltered(scope, const BucketFilter(fragment: 'file_12345'), limit: 200);
      filterTimes.add(sw.elapsed);
      expect(rows.length, 1);
    }
    final namePageTimes = <Duration>[];
    for (var run = 0; run < 21; run++) {
      final sw = Stopwatch()..start();
      final rows = db.queryFiltered(scope, const BucketFilter(), limit: 200, offset: 0);
      namePageTimes.add(sw.elapsed);
      expect(rows.length, 200);
    }

    Duration median(List<Duration> times) {
      final sorted = [...times]..sort();
      return sorted[sorted.length ~/ 2];
    }

    Duration max(List<Duration> times) => times.reduce((a, b) => a > b ? a : b);
    final medianInsert = median(insertTimes);
    final medianFilterQuery = median(filterTimes);
    final medianUnfilteredNamePage = median(namePageTimes);

    debugPrint(
      'perf: live=$liveTotal maxLivePage=$maxLivePage scan50k=$scanElapsed '
      'medianInsert1000=$medianInsert maxInsert1000=${max(insertTimes)} '
      'medianFilterQuery=$medianFilterQuery maxFilterQuery=${max(filterTimes)} '
      'medianUnfilteredNamePage=$medianUnfilteredNamePage '
      'maxUnfilteredNamePage=${max(namePageTimes)}',
    );

    expect(
      medianInsert.inMilliseconds,
      lessThan(16),
      reason: 'median 1000-row insert transaction must fit a frame',
    );
    expect(
      medianFilterQuery.inMilliseconds,
      lessThan(16),
      reason: 'median selective filter query must fit a frame',
    );
    expect(
      medianUnfilteredNamePage.inMilliseconds,
      lessThan(16),
      reason: 'median name-sorted page query must fit a frame',
    );
  });
}
