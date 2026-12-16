import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:s3_explorer/app/app.dart';
import 'package:s3_explorer/features/connect/app_controller.dart';
import 'package:s3_explorer/features/downloads/download_manager.dart';
import 'package:s3_explorer/index/index_database.dart';
import 'package:s3_explorer/index/scan_manager.dart';
import 'package:s3_explorer/index/scan_runner.dart';
import 'package:s3_explorer/models/bucket_info.dart';
import 'package:s3_explorer/models/object_models.dart';
import 'package:s3_explorer/models/storage_profile.dart';

import 'fakes/fake_secret_store.dart';
import 'fakes/fake_storage_client.dart';
import 'fakes/scan_fakes.dart';

ProfileFormData _form() => const ProfileFormData(
  name: 'Local',
  endpoint: 'http://localhost:9000',
  region: 'us-east-1',
  accessKey: 'AK',
  secretKey: 'SK',
  pathStyle: true,
);

class _Harness {
  _Harness({
    required this.db,
    required this.secrets,
    required this.fake,
    required this.scanRunner,
    required this.scans,
    required this.downloads,
    required this.controller,
    required this.dir,
  });

  final IndexDatabase db;
  final FakeSecretStore secrets;
  final FakeStorageClient fake;
  final ScanRunner scanRunner;
  final ScanManager scans;
  final DownloadManager downloads;
  final AppController controller;
  final Directory dir;

  void dispose() {
    controller.dispose();
    scans.dispose();
    downloads.dispose();
    db.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

_Harness _harness({
  FakeStorageClient? fake,
  FakeSecretStore? secrets,
  ScanRunner? scanRunner,
}) {
  final dir = Directory.systemTemp.createTempSync('s3_explorer_widget_');
  final db = IndexDatabase.inMemory();
  final fakeClient =
      fake ??
      FakeStorageClient(
        buckets: [const BucketInfo(name: 'docs-bucket')],
      );
  final store = secrets ?? FakeSecretStore();
  final runner = scanRunner ?? InlineScanRunner(db: db.db, clientFor: (_) => fakeClient);
  final scans = ScanManager(db: db, runner: runner);
  final downloads = DownloadManager(progressInterval: Duration.zero);
  final controller = AppController(
    db: db,
    secrets: store,
    createClient: (profile, secret) => fakeClient,
    scanManager: scans,
    downloadManager: downloads,
    dbPath: p.join(dir.path, 'index.sqlite'),
    pickSavePath: (suggestedName) async => p.join(dir.path, suggestedName),
    mobileSaveDirectory: () async => dir,
  );
  return _Harness(
    db: db,
    secrets: store,
    fake: fakeClient,
    scanRunner: runner,
    scans: scans,
    downloads: downloads,
    controller: controller,
    dir: dir,
  );
}

Future<void> _enter(WidgetTester tester, String key, String text) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.enterText(finder, text);
}

void main() {
  testWidgets('connect, list buckets, browse folders and download a file', (tester) async {
    final fake = FakeStorageClient(
      buckets: [const BucketInfo(name: 'docs-bucket')],
      objectsByBucket: {
        'docs-bucket': [
          StorageObject(
            key: 'photos/a.jpg',
            size: 1234,
            lastModified: DateTime.utc(2024, 5, 6, 7, 8),
          ),
          StorageObject(
            key: 'root.txt',
            size: 2,
            lastModified: DateTime.utc(2024, 5, 6, 7, 8),
          ),
        ],
      },
      contents: {
        'docs-bucket': {
          'root.txt': [104, 105],
        },
      },
    );
    final h = _harness(fake: fake);
    addTearDown(h.dispose);
    await tester.pumpWidget(S3ExplorerApp(controller: h.controller));
    expect(find.text('S3 Explorer'), findsOneWidget);
    expect(find.text('New connection'), findsOneWidget);

    await _enter(tester, 'profile-name', 'Local');
    await _enter(tester, 'endpoint', 'http://localhost:9000');
    await _enter(tester, 'access-key', 'AK');
    await _enter(tester, 'secret-key', 'SK');
    final save = find.byKey(const ValueKey('test-and-save'));
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(h.controller.isConnected, isTrue);
    expect(find.byKey(const ValueKey('bucket-docs-bucket')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('bucket-docs-bucket')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('row-photos/')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-root.txt')), findsOneWidget);
    expect(find.text('2 B'), findsOneWidget);
    // Open folder, then return with the breadcrumb.
    await tester.tap(find.byKey(const ValueKey('row-photos/')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('row-photos/a.jpg')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('crumb-')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('row-root.txt')), findsOneWidget);
    // Tap object -> Download menu -> file saved -> bar shows Saved.
    await tester.tap(find.byKey(const ValueKey('row-root.txt')));
    await tester.pumpAndSettle();
    expect(find.text('Download'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-download')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    for (var i = 0; i < 100; i++) {
      if (h.downloads.tasks.isNotEmpty && h.downloads.tasks.single.state == DownloadState.done) {
        break;
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    expect(
      h.downloads.tasks.isNotEmpty && h.downloads.tasks.single.state == DownloadState.done,
      isTrue,
      reason: 'download should finish',
    );
    await tester.pumpAndSettle();
    expect(File(p.join(h.dir.path, 'root.txt')).readAsBytesSync(), [104, 105]);
    expect(find.textContaining('Saved root.txt'), findsOneWidget);
    expect(find.textContaining(h.dir.path), findsOneWidget);

    // Dismiss the bar.
    await tester.tap(find.byKey(const ValueKey('download-dismiss')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('download-bar')), findsNothing);
  });

  testWidgets('filters are debounced, trigger a scan, show results and clear to live listing', (tester) async {
    final fake = FakeStorageClient(
      buckets: [const BucketInfo(name: 'photos-bucket')],
      objectsByBucket: {
        'photos-bucket': [
          StorageObject(key: 'photos/zebra.jpg', size: 500, lastModified: DateTime.utc(2024, 1, 1)),
          StorageObject(key: 'photos/apple.jpg', size: 600, lastModified: DateTime.utc(2024, 1, 1)),
          StorageObject(key: 'docs/zebra.pdf', size: 20, lastModified: DateTime.utc(2024, 1, 1)),
        ],
      },
    );
    final h = _harness(fake: fake);
    addTearDown(h.dispose);
    expect(await h.controller.testAndSave(_form()), isTrue);
    await tester.pumpWidget(S3ExplorerApp(controller: h.controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('bucket-photos-bucket')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('row-photos/')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-docs/')), findsOneWidget);
    expect(find.byKey(const ValueKey('scan-banner')), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('filter-fragment')), 'zebra');
    await tester.pump(const Duration(milliseconds: 100));
    expect(h.controller.browser!.filterActive, isFalse);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    expect(h.controller.browser!.filterActive, isTrue);
    expect(find.textContaining('Scan complete: 3 objects'), findsOneWidget);
    expect(find.byKey(const ValueKey('row-docs/zebra.pdf')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-photos/zebra.jpg')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-photos/apple.jpg')), findsNothing);
    expect(find.byKey(const ValueKey('row-docs/')), findsNothing);

    // Add a type filter from the UI.
    await tester.tap(find.byKey(const ValueKey('type-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Images').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('row-photos/zebra.jpg')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-docs/zebra.pdf')), findsNothing);

    // A size preset also applies.
    await tester.tap(find.byKey(const ValueKey('size-preset')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('≥ 100 MB').last);
    await tester.pumpAndSettle();
    expect(find.text('No objects match these filters.'), findsOneWidget);

    // Clear all -> live listing and no banner.
    await tester.tap(find.byKey(const ValueKey('clear-filters')));
    await tester.pumpAndSettle();
    expect(h.controller.browser!.filterActive, isFalse);
    expect(find.byKey(const ValueKey('scan-banner')), findsNothing);
    expect(find.byKey(const ValueKey('row-docs/')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-photos/')), findsOneWidget);
    expect(find.byKey(const ValueKey('row-photos/zebra.jpg')), findsNothing);
    expect(h.controller.browser!.filter.fragment, '');
  });

  testWidgets('scan banner shows progress, cancel, failure, retry and rescan', (tester) async {
    final runner = ManualScanRunner();
    final fake = FakeStorageClient(
      buckets: [const BucketInfo(name: 'photos-bucket')],
      objectsByBucket: {
        'photos-bucket': [
          StorageObject(key: 'x.jpg', size: 1, lastModified: DateTime.utc(2024, 1, 1)),
        ],
      },
    );
    final h = _harness(fake: fake, scanRunner: runner);
    addTearDown(h.dispose);
    expect(await h.controller.testAndSave(_form()), isTrue);
    await tester.pumpWidget(S3ExplorerApp(controller: h.controller));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bucket-photos-bucket')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('filter-fragment')), 'x');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();

    expect(runner.starts.length, 1);
    final scan1 = runner.starts.single;
    final browser = h.controller.browser!;
    expect(scan1.request.scopeId, browser.scopeId);
    expect(scan1.request.bucket, 'photos-bucket');
    expect(find.text('Scanning… 0 objects found'), findsOneWidget);
    expect(find.text('No results so far…'), findsOneWidget);

    scan1.progress(750);
    await tester.pump();
    expect(find.text('Scanning… 750 objects found'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('scan-cancel')));
    await tester.pump();
    expect(scan1.cancelCalled, isTrue);
    scan1.cancelled(750);
    await tester.pump();
    await tester.pump();
    expect(browser.scanStatus.state.name, 'idle');
    expect(find.text('Scan stopped. 750 objects indexed.'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('scan-retry')));
    await tester.pump();
    expect(runner.starts.length, 2);
    final scan2 = runner.starts.last;
    scan2.failed('Connection dropped.');
    await tester.pump();
    await tester.pump();
    expect(find.text('Scan failed: Connection dropped.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.byKey(const ValueKey('scan-rescan')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('scan-retry')));
    await tester.pump();
    expect(runner.starts.length, 3);
    final scan3 = runner.starts.last;
    expect(scan3.reset, isFalse);
    expect(find.text('Scanning… 0 objects found'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('scan-rescan')));
    await tester.pump();
    // Rescan asks the active handle to cancel; the reset scan starts on its event.
    expect(scan3.cancelCalled, isTrue);
    scan3.cancelled(0);
    await tester.pump();
    await tester.pump();
    expect(runner.starts.length, 4);
    expect(runner.starts.last.reset, isTrue);
    expect(find.text('Scanning… 0 objects found'), findsOneWidget);
  });

  testWidgets('a saved profile without a stored secret asks for the secret', (tester) async {
    final h = _harness(
      fake: FakeStorageClient(buckets: [const BucketInfo(name: 'docs-bucket')]),
    );
    addTearDown(h.dispose);
    final id = h.db.insertProfile(
      const StorageProfile(
        name: 'Saved local',
        endpoint: 'http://localhost:9000',
        region: 'us-east-1',
        accessKey: 'AK',
        pathStyle: true,
      ),
    );
    h.controller.reloadProfiles();
    await tester.pumpWidget(S3ExplorerApp(controller: h.controller));
    await tester.pumpAndSettle();
    expect(find.text('Saved local'), findsOneWidget);
    expect(find.textContaining('us-east-1 · path-style'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('profile-open-$id')));
    await tester.pumpAndSettle();
    expect(find.text('Enter secret key'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('secret-prompt-field')), 'SK');
    await tester.tap(find.byKey(const ValueKey('secret-prompt-confirm')));
    await tester.pumpAndSettle();

    expect(h.controller.isConnected, isTrue);
    expect(h.fake.listBucketsCalls, 1);
    expect(find.byKey(const ValueKey('bucket-docs-bucket')), findsOneWidget);
  });
}
