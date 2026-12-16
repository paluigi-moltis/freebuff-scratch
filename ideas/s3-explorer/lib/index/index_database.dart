import 'package:sqlite3/sqlite3.dart';

import '../models/filter_spec.dart';
import '../models/object_models.dart';
import '../models/scan_status.dart';
import '../models/storage_profile.dart';
import 'index_store.dart' as store;

/// The main-isolate view of the SQLite index. The scan isolate opens its own
/// connection to the same file.
class IndexDatabase {
  IndexDatabase(this.db) {
    store.applyIndexSchema(db);
  }

  factory IndexDatabase.open(String path) {
    final db = sqlite3.open(path);
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('PRAGMA synchronous = NORMAL');
    db.execute('PRAGMA busy_timeout = 5000');
    return IndexDatabase(db);
  }

  factory IndexDatabase.inMemory() => IndexDatabase(sqlite3.openInMemory());

  final Database db;

  void dispose() => db.close();

  // Profiles

  List<StorageProfile> listProfiles() {
    final rows = db.select('SELECT * FROM profiles ORDER BY name COLLATE NOCASE, id');
    return rows
        .map(
          (row) => StorageProfile(
            id: row['id'] as int,
            name: row['name'] as String,
            endpoint: row['endpoint'] as String,
            region: row['region'] as String,
            accessKey: row['access_key'] as String,
            pathStyle: (row['path_style'] as int) != 0,
          ),
        )
        .toList(growable: false);
  }

  StorageProfile? getProfile(int id) {
    final rows = db.select('SELECT * FROM profiles WHERE id = ?', [id]);
    if (rows.isEmpty) return null;
    final row = rows.first;
    return StorageProfile(
      id: row['id'] as int,
      name: row['name'] as String,
      endpoint: row['endpoint'] as String,
      region: row['region'] as String,
      accessKey: row['access_key'] as String,
      pathStyle: (row['path_style'] as int) != 0,
    );
  }

  int insertProfile(StorageProfile profile) {
    db.execute(
      'INSERT INTO profiles (name, endpoint, region, access_key, path_style, created_utc) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        profile.name,
        profile.endpoint,
        profile.region,
        profile.accessKey,
        profile.pathStyle ? 1 : 0,
        DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000,
      ],
    );
    return db.lastInsertRowId;
  }

  void updateProfile(StorageProfile profile) {
    if (profile.id == null) {
      throw ArgumentError('A profile without an id cannot be updated.');
    }
    db.execute(
      'UPDATE profiles SET name = ?, endpoint = ?, region = ?, access_key = ?, path_style = ? '
      'WHERE id = ?',
      [
        profile.name,
        profile.endpoint,
        profile.region,
        profile.accessKey,
        profile.pathStyle ? 1 : 0,
        profile.id,
      ],
    );
  }

  void deleteProfile(int profileId) => store.deleteProfileData(db, profileId);

  // Scopes and scans

  int scopeId(int profileId, String endpoint, String bucket) =>
      store.ensureScope(db, profileId, endpoint, bucket);

  ScanStatus? scanStatus(int scopeId) => store.readScanStatus(db, scopeId);

  void writeScanStatus(ScanStatus status) => store.writeScanStatus(db, status);

  void resetStaleScans() => store.resetStaleScans(db);

  // Objects

  void insertObjectsPage(int scopeId, List<IndexedObject> objects) =>
      store.insertObjectsPage(db, scopeId, objects);

  void clearObjects(int scopeId) => store.clearObjects(db, scopeId);

  int countObjects(int scopeId) => store.countObjects(db, scopeId);

  List<IndexedObject> queryFiltered(
    int scopeId,
    BucketFilter filter, {
    int limit = 200,
    int offset = 0,
  }) => store.queryFiltered(db, scopeId, filter, limit: limit, offset: offset);
}
