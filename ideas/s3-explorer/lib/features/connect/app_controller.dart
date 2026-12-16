import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../index/index_database.dart';
import '../../index/scan_manager.dart';
import '../../index/scan_runner.dart';
import '../../models/bucket_info.dart';
import '../../models/storage_profile.dart';
import '../../storage/storage_client.dart';
import '../../util/format.dart';
import '../browser/browser_controller.dart';
import '../downloads/download_manager.dart';
import 'secret_store.dart';

class ProfileFormData {
  const ProfileFormData({
    this.id,
    required this.name,
    required this.endpoint,
    required this.region,
    required this.accessKey,
    required this.secretKey,
    required this.pathStyle,
  });

  final int? id;
  final String name;
  final String endpoint;
  final String region;
  final String accessKey;

  /// Empty on edit means "keep the saved secret".
  final String secretKey;
  final bool pathStyle;
}

/// Root controller: saved profiles, the active connection, buckets, the
/// selected bucket's browser, and download start.
class AppController extends ChangeNotifier {
  AppController({
    required this.db,
    required this.secrets,
    required this.createClient,
    required this.scanManager,
    required this.downloadManager,
    required this.dbPath,
    required this.pickSavePath,
    required this.mobileSaveDirectory,
    bool? isMobile,
  }) : isMobile = isMobile ?? (Platform.isAndroid || Platform.isIOS) {
    profiles = db.listProfiles();
  }

  final IndexDatabase db;
  final SecretStore secrets;
  final StorageClient Function(StorageProfile profile, String secret) createClient;
  final ScanManager scanManager;
  final DownloadManager downloadManager;
  final String dbPath;
  final Future<String?> Function(String suggestedName) pickSavePath;
  final Future<Directory> Function() mobileSaveDirectory;
  final bool isMobile;

  bool _disposed = false;

  List<StorageProfile> profiles = [];
  StorageProfile? activeProfile;
  String? activeSecret;
  StorageClient? _client;

  List<BucketInfo> buckets = [];
  bool connecting = false;
  String? connectError;
  String? notice;
  bool loadingBuckets = false;
  String? bucketError;

  String? selectedBucket;
  BrowserController? browser;

  StorageClient? get client => _client;

  bool get isConnected => activeProfile != null && _client != null;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  void reloadProfiles() {
    profiles = db.listProfiles();
    _safeNotify();
  }

  static String? validateForm(ProfileFormData form) {
    if (form.name.trim().isEmpty) return 'Enter a profile name.';
    final uri = Uri.tryParse(form.endpoint.trim());
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return 'Enter a valid http:// or https:// endpoint URL.';
    }
    if (uri.hasQuery || uri.hasFragment) {
      return 'The endpoint must not include a query or a fragment.';
    }
    if (form.accessKey.trim().isEmpty) return 'Enter the access key.';
    return null;
  }

  String? _normalizeEndpoint(String raw) {
    final trimmed = raw.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    var result = trimmed;
    if (uri.path == '/' || uri.path.isEmpty) {
      result = result.replaceFirst(RegExp(r'/+$'), '');
    } else {
      result = result.replaceFirst(RegExp(r'/+$'), '');
    }
    return result;
  }

  /// Tests the connection with ListBuckets, then saves profile and secret and
  /// opens the main view.
  Future<bool> testAndSave(ProfileFormData form) async {
    if (connecting) return false;
    connectError = null;
    notice = null;
    final validation = validateForm(form);
    if (validation != null) {
      connectError = validation;
      _safeNotify();
      return false;
    }
    final region = form.region.trim().isEmpty ? 'us-east-1' : form.region.trim();
    final typedSecret = form.secretKey.trim();
    var secret = typedSecret;
    var usedSavedSecret = false;
    if (form.id != null && secret.isEmpty) {
      final saved = await secrets.read(form.id!);
      if (saved == null || saved.isEmpty) {
        connectError = 'Enter the secret key.';
        _safeNotify();
        return false;
      }
      secret = saved;
      usedSavedSecret = true;
    }
    if (secret.isEmpty) {
      connectError = 'Enter the secret key.';
      _safeNotify();
      return false;
    }
    final endpoint = _normalizeEndpoint(form.endpoint)!;
    final draft = StorageProfile(
      id: form.id,
      name: form.name.trim(),
      endpoint: endpoint,
      region: region,
      accessKey: form.accessKey.trim(),
      pathStyle: form.pathStyle,
    );

    connecting = true;
    _safeNotify();
    final StorageClient client;
    final List<BucketInfo> fetched;
    try {
      client = createClient(draft, secret);
      fetched = await client.listBuckets();
    } catch (error) {
      connecting = false;
      connectError = error is StorageException
          ? error.message
          : 'Connection failed. Check the endpoint and try again.';
      _safeNotify();
      return false;
    }

    StorageProfile saved;
    if (form.id == null) {
      final id = db.insertProfile(draft);
      saved = draft.copyWith(id: id);
    } else {
      db.updateProfile(draft);
      saved = draft;
    }
    profiles = db.listProfiles();

    var stored = true;
    if (!usedSavedSecret) {
      stored = await secrets.write(saved.id!, secret);
    }
    if (!stored) {
      notice =
          'The secret key is not stored on this device because no system keyring is available. You will be asked for it each time.';
    }

    _activate(saved, secret, client, fetched);
    return true;
  }

  /// Opens a saved profile with a secret the user typed or that was read from
  /// the keyring.
  Future<bool> openProfile(StorageProfile profile, String secret) async {
    if (connecting) return false;
    connectError = null;
    notice = null;
    if (secret.trim().isEmpty) {
      connectError = 'Enter the secret key.';
      _safeNotify();
      return false;
    }
    connecting = true;
    _safeNotify();
    final StorageClient client;
    final List<BucketInfo> fetched;
    try {
      client = createClient(profile, secret.trim());
      fetched = await client.listBuckets();
    } catch (error) {
      connecting = false;
      connectError = error is StorageException
          ? error.message
          : 'Connection failed. Check the endpoint and try again.';
      _safeNotify();
      return false;
    }
    _activate(profile, secret.trim(), client, fetched);
    return true;
  }

  void _activate(
    StorageProfile profile,
    String secret,
    StorageClient client,
    List<BucketInfo> fetched,
  ) {
    final oldClient = _client;
    browser?.dispose();
    browser = null;
    selectedBucket = null;
    activeProfile = profile;
    activeSecret = secret;
    _client = client;
    buckets = fetched;
    bucketError = null;
    loadingBuckets = false;
    connecting = false;
    connectError = null;
    if (oldClient != null && !identical(oldClient, client)) {
      unawaited(oldClient.close());
    }
    _safeNotify();
  }

  Future<String?> readStoredSecret(StorageProfile profile) async {
    final id = profile.id;
    if (id == null) return null;
    return secrets.read(id);
  }

  Future<void> refreshBuckets() async {
    final client = _client;
    if (client == null || loadingBuckets) return;
    loadingBuckets = true;
    bucketError = null;
    _safeNotify();
    try {
      buckets = await client.listBuckets();
    } catch (error) {
      bucketError = error is StorageException
          ? error.message
          : 'Could not load buckets.';
    } finally {
      loadingBuckets = false;
      _safeNotify();
    }
  }

  void selectBucket(String? bucket) {
    if (selectedBucket == bucket && (bucket == null || browser != null)) return;
    browser?.dispose();
    browser = null;
    selectedBucket = bucket;
    final client = _client;
    final profile = activeProfile;
    final secret = activeSecret;
    if (bucket != null &&
        client != null &&
        profile != null &&
        secret != null &&
        profile.id != null) {
      final scopeId = db.scopeId(profile.id!, profile.endpoint, bucket);
      final request = ScanRequest(
        scopeId: scopeId,
        bucket: bucket,
        connection: StorageConnection(
          endpoint: profile.endpoint,
          region: profile.region,
          accessKey: profile.accessKey,
          secretKey: secret,
          pathStyle: profile.pathStyle,
        ),
        dbPath: dbPath,
      );
      final controller = BrowserController(
        bucket: bucket,
        client: client,
        db: db,
        scanManager: scanManager,
        scanRequest: request,
      );
      browser = controller;
      unawaited(controller.loadInitial());
    }
    _safeNotify();
  }

  Future<void> deleteProfile(StorageProfile profile) async {
    final id = profile.id;
    if (id == null) return;
    if (activeProfile?.id == id) {
      backToProfiles();
    }
    db.deleteProfile(id);
    await secrets.delete(id);
    profiles = db.listProfiles();
    _safeNotify();
  }

  void backToProfiles() {
    final oldClient = _client;
    browser?.dispose();
    browser = null;
    selectedBucket = null;
    _client = null;
    activeProfile = null;
    activeSecret = null;
    buckets = [];
    bucketError = null;
    connectError = null;
    notice = null;
    loadingBuckets = false;
    connecting = false;
    profiles = db.listProfiles();
    if (oldClient != null) unawaited(oldClient.close());
    _safeNotify();
  }

  void dismissNotice() {
    notice = null;
    _safeNotify();
  }

  /// Picks a local path and queues a download of one object. Returns the
  /// target path, or null when the user cancelled the save dialog.
  Future<String?> downloadObject(String key, {int? knownSize}) async {
    final client = _client;
    final bucket = selectedBucket;
    if (client == null || bucket == null) return null;
    final safeName = sanitizeFileName(baseName(key));
    String savePath;
    if (isMobile) {
      final directory = await mobileSaveDirectory();
      if (!await directory.exists()) await directory.create(recursive: true);
      final name = uniqueFileName(
        safeName,
        (candidate) => File(p.join(directory.path, candidate)).existsSync(),
      );
      savePath = p.join(directory.path, name);
    } else {
      final picked = await pickSavePath(safeName);
      if (picked == null || picked.trim().isEmpty) return null;
      savePath = picked;
    }
    downloadManager.enqueue(
      client: client,
      bucket: bucket,
      key: key,
      savePath: savePath,
      knownSize: knownSize,
    );
    return savePath;
  }

  @override
  void dispose() {
    _disposed = true;
    browser?.dispose();
    browser = null;
    final client = _client;
    _client = null;
    if (client != null) unawaited(client.close());
    super.dispose();
  }
}
