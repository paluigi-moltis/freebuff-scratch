import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:s3_explorer/features/connect/app_controller.dart';
import 'package:s3_explorer/features/downloads/download_manager.dart';
import 'package:s3_explorer/index/index_database.dart';
import 'package:s3_explorer/index/scan_manager.dart';
import 'package:s3_explorer/models/bucket_info.dart';
import 'package:s3_explorer/models/object_models.dart';
import 'package:s3_explorer/models/scan_status.dart';
import 'package:s3_explorer/models/storage_profile.dart';
import 'package:s3_explorer/storage/storage_client.dart';

import 'fakes/fake_secret_store.dart';
import 'fakes/fake_storage_client.dart';
import 'fakes/scan_fakes.dart';

Future<void> _waitUntil(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > timeout) fail('Timed out waiting for condition');
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

ProfileFormData _form({
  int? id,
  String name = 'Local',
  String endpoint = 'http://localhost:9000',
  String region = '',
  String accessKey = 'AK',
  String secretKey = 'SK',
  bool pathStyle = true,
}) => ProfileFormData(
  id: id,
  name: name,
  endpoint: endpoint,
  region: region,
  accessKey: accessKey,
  secretKey: secretKey,
  pathStyle: pathStyle,
);

class _Harness {
  _Harness({
    required this.db,
    required this.secrets,
    required this.fake,
    required this.runner,
    required this.scans,
    required this.downloads,
    required this.controller,
  });

  final IndexDatabase db;
  final FakeSecretStore secrets;
  final FakeStorageClient fake;
  final ManualScanRunner runner;
  final ScanManager scans;
  final DownloadManager downloads;
  final AppController controller;

  void dispose() {
    controller.dispose();
    scans.dispose();
    downloads.dispose();
    db.dispose();
  }
}

_Harness _harness({
  FakeStorageClient? fake,
  FakeSecretStore? secrets,
  bool isMobile = false,
  Future<String?> Function(String suggestedName)? picker,
  Future<Directory> Function()? mobileSaveDirectory,
  StorageClient Function(StorageProfile profile, String secret)? createClient,
}) {
  final db = IndexDatabase.inMemory();
  final fakeClient =
      fake ??
      FakeStorageClient(
        buckets: [const BucketInfo(name: 'docs-bucket'), const BucketInfo(name: 'photos-bucket')],
      );
  final secretStore = secrets ?? FakeSecretStore();
  final runner = ManualScanRunner();
  final scans = ScanManager(db: db, runner: runner);
  final downloads = DownloadManager(progressInterval: Duration.zero);
  final controller = AppController(
    db: db,
    secrets: secretStore,
    createClient: createClient ?? (profile, secret) => fakeClient,
    scanManager: scans,
    downloadManager: downloads,
    dbPath: '/tmp/s3_explorer_test.db',
    pickSavePath: picker ?? (name) async => p.join(Directory.systemTemp.path, 's3_explorer_test_$name'),
    mobileSaveDirectory: mobileSaveDirectory ?? () async => Directory.systemTemp,
    isMobile: isMobile,
  );
  return _Harness(
    db: db,
    secrets: secretStore,
    fake: fakeClient,
    runner: runner,
    scans: scans,
    downloads: downloads,
    controller: controller,
  );
}

void main() {
  test('validates the form before touching the network or the database', () async {
    final h = _harness();
    addTearDown(h.dispose);

    expect(await h.controller.testAndSave(_form(name: '  ')), isFalse);
    expect(h.controller.connectError, 'Enter a profile name.');
    expect(await h.controller.testAndSave(_form(endpoint: 'localhost:9000')), isFalse);
    expect(h.controller.connectError, contains('http:// or https://'));
    expect(await h.controller.testAndSave(_form(endpoint: 'ftp://host')), isFalse);
    expect(await h.controller.testAndSave(_form(endpoint: 'http://host/?x=1')), isFalse);
    expect(await h.controller.testAndSave(_form(accessKey: '')), isFalse);
    expect(h.controller.connectError, 'Enter the access key.');
    expect(await h.controller.testAndSave(_form(secretKey: '')), isFalse);
    expect(h.controller.connectError, 'Enter the secret key.');

    expect(h.fake.listBucketsCalls, 0);
    expect(h.controller.profiles, isEmpty);
    expect(h.secrets.values, isEmpty);
    expect(h.controller.isConnected, isFalse);
  });

  test('testAndSave tests, normalizes, saves profile and secret, and opens buckets', () async {
    final h = _harness();
    addTearDown(h.dispose);
    final ok = await h.controller.testAndSave(
      _form(
        name: '  Local  ',
        endpoint: ' http://localhost:9000/ ',
        region: '',
        accessKey: ' AK ',
        secretKey: ' SK ',
      ),
    );
    expect(ok, isTrue);
    expect(h.fake.listBucketsCalls, 1);
    expect(h.controller.connectError, isNull);
    expect(h.controller.notice, isNull);
    expect(h.controller.connecting, isFalse);
    expect(h.controller.isConnected, isTrue);
    expect(h.controller.buckets.map((b) => b.name), ['docs-bucket', 'photos-bucket']);

    final profile = h.controller.activeProfile!;
    expect(profile.id, isNotNull);
    expect(profile.name, 'Local');
    expect(profile.endpoint, 'http://localhost:9000');
    expect(profile.region, 'us-east-1');
    expect(profile.accessKey, 'AK');
    expect(profile.pathStyle, isTrue);
    expect(h.db.getProfile(profile.id!)!.name, 'Local');
    expect(h.secrets.values[profile.id!], 'SK');
    expect(h.controller.profiles.length, 1);
    expect(h.controller.activeSecret, 'SK');
  });

  test('failed connection does not save the profile or the secret', () async {
    final h = _harness();
    addTearDown(h.dispose);
    h.fake.listBucketsError = const StorageException(
      StorageErrorKind.unauthorized,
      'Access denied. Check the access key, secret key and region.',
    );
    final ok = await h.controller.testAndSave(_form());
    expect(ok, isFalse);
    expect(h.controller.connectError, contains('Access denied'));
    expect(h.controller.profiles, isEmpty);
    expect(h.secrets.values, isEmpty);
    expect(h.controller.isConnected, isFalse);
    expect(h.controller.connecting, isFalse);
  });

  test('missing keyring keeps working for the session and shows a notice', () async {
    final h = _harness(secrets: FakeSecretStore(available: false));
    addTearDown(h.dispose);
    final ok = await h.controller.testAndSave(_form());
    expect(ok, isTrue);
    expect(h.controller.notice, contains('not stored'));
    expect(h.secrets.values, isEmpty);
    final profile = h.controller.activeProfile!;
    expect(await h.controller.readStoredSecret(profile), isNull);
    expect(h.fake.listBucketsCalls, 1);
    h.controller.dismissNotice();
    expect(h.controller.notice, isNull);

    // Reopening that saved profile needs the secret typed again.
    h.controller.backToProfiles();
    expect(await h.controller.testAndSave(_form(id: profile.id, name: 'Renamed', secretKey: '')), isFalse);
    expect(h.controller.connectError, 'Enter the secret key.');
  });

  test('editing with a blank secret reuses the saved secret', () async {
    final h = _harness();
    addTearDown(h.dispose);
    expect(await h.controller.testAndSave(_form()), isTrue);
    final id = h.controller.activeProfile!.id!;
    final writesBefore = h.secrets.writes;
    expect(
      await h.controller.testAndSave(_form(id: id, name: 'Renamed', endpoint: 'http://localhost:9001', region: 'eu-west-1', accessKey: 'AK2', secretKey: '')),
      isTrue,
    );
    expect(h.controller.profiles.length, 1);
    expect(h.controller.activeProfile!.name, 'Renamed');
    expect(h.controller.activeProfile!.endpoint, 'http://localhost:9001');
    expect(h.controller.activeProfile!.region, 'eu-west-1');
    expect(h.controller.activeProfile!.accessKey, 'AK2');
    expect(h.secrets.writes, writesBefore);
    expect(h.secrets.values[id], 'SK');
    expect(h.fake.listBucketsCalls, 2);
  });

  test('openProfile reports errors and succeeds with a typed secret', () async {
    final h = _harness();
    addTearDown(h.dispose);
    final profile = StorageProfile(
      id: 1,
      name: 'Saved',
      endpoint: 'http://localhost:9000',
      region: 'us-east-1',
      accessKey: 'AK',
      pathStyle: true,
    );
    expect(await h.controller.openProfile(profile, '   '), isFalse);
    expect(h.controller.connectError, 'Enter the secret key.');

    h.fake.listBucketsError = const StorageException(StorageErrorKind.endpoint, 'Cannot reach the endpoint.');
    expect(await h.controller.openProfile(profile, 'SK'), isFalse);
    expect(h.controller.connectError, 'Cannot reach the endpoint.');
    expect(h.controller.isConnected, isFalse);

    h.fake.listBucketsError = null;
    expect(await h.controller.openProfile(profile, ' SK '), isTrue);
    expect(h.controller.isConnected, isTrue);
    expect(h.controller.activeProfile!.name, 'Saved');
    expect(h.controller.activeSecret, 'SK');
    expect(h.controller.buckets.length, 2);
  });

  test('deleteProfile removes the row, its index data and the secret; backToProfiles clears session', () async {
    final h = _harness();
    addTearDown(h.dispose);
    await h.controller.testAndSave(_form());
    final profile = h.controller.activeProfile!;
    h.controller.selectBucket('docs-bucket');
    final scope = h.db.scopeId(profile.id!, profile.endpoint, 'docs-bucket');
    h.db.writeScanStatus(ScanStatus(scopeId: scope, state: ScanState.complete, scannedCount: 4));

    h.controller.backToProfiles();
    expect(h.controller.isConnected, isFalse);
    expect(h.controller.browser, isNull);
    expect(h.controller.selectedBucket, isNull);
    expect(h.controller.buckets, isEmpty);
    expect(h.fake.closed, isTrue);
    expect(h.controller.profiles.length, 1);

    await h.controller.deleteProfile(profile);
    expect(h.controller.profiles, isEmpty);
    expect(h.db.getProfile(profile.id!), isNull);
    expect(h.db.scanStatus(scope), isNull);
    expect(h.secrets.deletes, 1);
    expect(h.secrets.values, isEmpty);
  });

  test('selectBucket creates a browser, loads live rows and disposes on change', () async {
    final h = _harness(
      fake: FakeStorageClient(
        buckets: const [BucketInfo(name: 'photos-bucket')],
        objectsByBucket: {
          'photos-bucket': [
            StorageObject(key: 'photos/a.jpg', size: 10, lastModified: DateTime.utc(2024, 1, 1)),
          ],
        },
      ),
    );
    addTearDown(h.dispose);
    await h.controller.testAndSave(_form());
    expect(h.controller.selectedBucket, isNull);
    expect(h.controller.browser, isNull);

    h.controller.selectBucket('photos-bucket');
    final browser = h.controller.browser!;
    expect(h.controller.selectedBucket, 'photos-bucket');
    expect(browser.bucket, 'photos-bucket');
    expect(browser.scopeId, h.db.scopeId(h.controller.activeProfile!.id!, 'http://localhost:9000', 'photos-bucket'));
    await _waitUntil(() => browser.rows.isNotEmpty);
    expect(browser.rows.single.name, 'photos');
    expect(browser.rows.single.isFolder, isTrue);

    h.controller.selectBucket('photos-bucket');
    expect(h.controller.browser, same(browser));

    h.controller.selectBucket(null);
    expect(h.controller.browser, isNull);
    expect(h.controller.selectedBucket, isNull);
  });

  test('refreshBuckets reloads and keeps old buckets on error', () async {
    final h = _harness();
    addTearDown(h.dispose);
    await h.controller.testAndSave(_form());
    h.fake.buckets.add(const BucketInfo(name: 'third'));
    await h.controller.refreshBuckets();
    expect(h.controller.buckets.map((b) => b.name), contains('third'));

    h.fake.listBucketsError = const StorageException(StorageErrorKind.endpoint, 'Cannot reach the endpoint.');
    await h.controller.refreshBuckets();
    expect(h.controller.bucketError, 'Cannot reach the endpoint.');
    expect(h.controller.buckets.length, 3);
    expect(h.controller.loadingBuckets, isFalse);
  });

  group('downloadObject', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('s3_explorer_app_');
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    test('desktop asks for a path and queues the download', () async {
      String? suggested;
      final h = _harness(
        picker: (name) async {
          suggested = name;
          return p.join(dir.path, 'chosen.bin');
        },
        fake: FakeStorageClient(
          buckets: const [BucketInfo(name: 'b')],
          objectsByBucket: {'b': []},
          contents: {
            'b': {
              'folder/a b+c.txt': [1, 2, 3],
            },
          },
        ),
      );
      addTearDown(h.dispose);
      await h.controller.testAndSave(_form());
      h.controller.selectBucket('b');
      final path = await h.controller.downloadObject('folder/a b+c.txt', knownSize: 3);
      expect(suggested, 'a b+c.txt');
      expect(path, p.join(dir.path, 'chosen.bin'));
      await _waitUntil(() => h.downloads.tasks.single.state == DownloadState.done);
      expect(await File(path!).readAsBytes(), [1, 2, 3]);

      // Cancelled save dialog queues nothing.
      final cancelled = _harness(picker: (name) async => null);
      addTearDown(cancelled.dispose);
      await cancelled.controller.testAndSave(_form());
      cancelled.controller.selectBucket('b');
      expect(await cancelled.controller.downloadObject('k'), isNull);
      expect(cancelled.downloads.tasks, isEmpty);
    });

    test('mobile saves to the app folder and avoids overwriting', () async {
      var pickerCalls = 0;
      await File(p.join(dir.path, 'report.txt')).writeAsString('existing');
      final h = _harness(
        isMobile: true,
        mobileSaveDirectory: () async => dir,
        picker: (name) async {
          pickerCalls++;
          return null;
        },
        fake: FakeStorageClient(
          buckets: const [BucketInfo(name: 'b')],
          objectsByBucket: {'b': []},
          contents: {
            'b': {
              'docs/report.txt': [9, 8, 7],
            },
          },
        ),
      );
      addTearDown(h.dispose);
      await h.controller.testAndSave(_form());
      h.controller.selectBucket('b');
      final path = await h.controller.downloadObject('docs/report.txt');
      expect(pickerCalls, 0);
      expect(p.basename(path!), 'report (1).txt');
      await _waitUntil(() => h.downloads.tasks.single.state == DownloadState.done);
      expect(await File(p.join(dir.path, 'report (1).txt')).readAsBytes(), [9, 8, 7]);
      expect(await File(p.join(dir.path, 'report.txt')).readAsString(), 'existing');
    });
  });
}
