import 'package:sqlite3/sqlite3.dart';

import '../models/filter_spec.dart';
import '../models/object_models.dart';
import '../models/scan_status.dart';

const String indexSchemaSql = '''
CREATE TABLE IF NOT EXISTS profiles (
  id           INTEGER PRIMARY KEY AUTOINCREMENT,
  name         TEXT    NOT NULL,
  endpoint     TEXT    NOT NULL,
  region       TEXT    NOT NULL,
  access_key   TEXT    NOT NULL,
  path_style   INTEGER NOT NULL DEFAULT 1,
  created_utc  INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS scopes (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  profile_id INTEGER NOT NULL,
  endpoint   TEXT    NOT NULL,
  bucket     TEXT    NOT NULL,
  UNIQUE (profile_id, endpoint, bucket)
);

CREATE TABLE IF NOT EXISTS objects (
  id           INTEGER PRIMARY KEY,
  scope_id     INTEGER NOT NULL,
  key          TEXT    NOT NULL,
  key_lower    TEXT    NOT NULL,
  size_bytes   INTEGER NOT NULL,
  modified_utc INTEGER NOT NULL,
  type         TEXT    NOT NULL,
  UNIQUE (scope_id, key)
);

CREATE INDEX IF NOT EXISTS objects_by_name ON objects (scope_id, key COLLATE NOCASE, key);
CREATE INDEX IF NOT EXISTS objects_by_size ON objects (scope_id, size_bytes);
CREATE INDEX IF NOT EXISTS objects_by_modified ON objects (scope_id, modified_utc);

-- Trigram index for case-insensitive substring search on fragments of 3+ characters.
CREATE VIRTUAL TABLE IF NOT EXISTS objects_search USING fts5(
  key_lower,
  content='objects',
  content_rowid='id',
  tokenize='trigram'
);

CREATE TABLE IF NOT EXISTS scans (
  scope_id      INTEGER PRIMARY KEY,
  state         TEXT    NOT NULL,
  started_utc   INTEGER,
  finished_utc  INTEGER,
  last_error    TEXT,
  scanned_count INTEGER NOT NULL DEFAULT 0
);
''';

const int _indexSchemaVersion = 2;

void applyIndexSchema(Database db) {
  final versionRow = db.select('PRAGMA user_version');
  final version = versionRow.isEmpty ? 0 : (versionRow.first.values.first as int? ?? 0);
  final objectColumns = db.select('PRAGMA table_info(objects)');
  final legacy = objectColumns.isNotEmpty && !objectColumns.any((c) => c['name'] == 'id');
  if (legacy) {
    db.execute('DROP INDEX IF EXISTS objects_by_name');
    db.execute('DROP INDEX IF EXISTS objects_by_size');
    db.execute('DROP INDEX IF EXISTS objects_by_modified');
    db.execute('ALTER TABLE objects RENAME TO objects_legacy');
  }
  db.execute(indexSchemaSql);
  if (version >= _indexSchemaVersion && !legacy) return;

  db.execute('BEGIN IMMEDIATE');
  try {
    if (legacy) {
      final rows = db.select(
        'SELECT scope_id, key, key_lower, size_bytes, modified_utc, type FROM objects_legacy',
      );
      final insert = db.prepare(
        'INSERT INTO objects (scope_id, key, key_lower, size_bytes, modified_utc, type) '
        'VALUES (?, ?, ?, ?, ?, ?)',
      );
      final ftsInsert = db.prepare(
        'INSERT INTO objects_search(rowid, key_lower) VALUES (?, ?)',
      );
      for (final row in rows) {
        insert.execute([
          row['scope_id'],
          row['key'],
          row['key_lower'],
          row['size_bytes'],
          row['modified_utc'],
          row['type'],
        ]);
        ftsInsert.execute([db.lastInsertRowId, row['key_lower']]);
      }
      insert.close();
      ftsInsert.close();
      db.execute('DROP TABLE objects_legacy');
    } else {
      db.execute("INSERT INTO objects_search(objects_search) VALUES('rebuild')");
    }
    db.execute('PRAGMA user_version = $_indexSchemaVersion');
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

int? _epoch(DateTime? value) =>
    value == null ? null : value.toUtc().millisecondsSinceEpoch ~/ 1000;

DateTime? _fromEpoch(Object? value) {
  if (value is! int || value == 0) return null;
  return DateTime.fromMillisecondsSinceEpoch(value * 1000, isUtc: true);
}

int ensureScope(Database db, int profileId, String endpoint, String bucket) {
  final rows = db.select(
    'SELECT id FROM scopes WHERE profile_id = ? AND endpoint = ? AND bucket = ?',
    [profileId, endpoint, bucket],
  );
  if (rows.isNotEmpty) return rows.first['id'] as int;
  db.execute(
    'INSERT INTO scopes (profile_id, endpoint, bucket) VALUES (?, ?, ?)',
    [profileId, endpoint, bucket],
  );
  return db.lastInsertRowId;
}

ScanStatus? readScanStatus(Database db, int scopeId) {
  final rows = db.select('SELECT * FROM scans WHERE scope_id = ?', [scopeId]);
  if (rows.isEmpty) return null;
  final row = rows.first;
  final stateName = row['state'] as String? ?? 'idle';
  final state = ScanState.values.where((s) => s.name == stateName).firstOrNull;
  return ScanStatus(
    scopeId: scopeId,
    state: state ?? ScanState.idle,
    startedUtc: _fromEpoch(row['started_utc']),
    finishedUtc: _fromEpoch(row['finished_utc']),
    lastError: row['last_error'] as String?,
    scannedCount: (row['scanned_count'] as int?) ?? 0,
  );
}

void writeScanStatus(Database db, ScanStatus status) {
  db.execute(
    'INSERT INTO scans (scope_id, state, started_utc, finished_utc, last_error, scanned_count) '
    'VALUES (?, ?, ?, ?, ?, ?) '
    'ON CONFLICT(scope_id) DO UPDATE SET state = excluded.state, '
    'started_utc = excluded.started_utc, finished_utc = excluded.finished_utc, '
    'last_error = excluded.last_error, scanned_count = excluded.scanned_count',
    [
      status.scopeId,
      status.state.name,
      _epoch(status.startedUtc),
      _epoch(status.finishedUtc),
      status.lastError,
      status.scannedCount,
    ],
  );
}

void insertObjectsPage(Database db, int scopeId, List<IndexedObject> objects) {
  if (objects.isEmpty) return;
  final insert = db.prepare(
    'INSERT OR IGNORE INTO objects (scope_id, key, key_lower, size_bytes, modified_utc, type) '
    'VALUES (?, ?, ?, ?, ?, ?)',
  );
  final update = db.prepare(
    'UPDATE objects SET key_lower = ?, size_bytes = ?, modified_utc = ?, type = ? '
    'WHERE scope_id = ? AND key = ?',
  );
  db.execute('BEGIN IMMEDIATE');
  try {
    final maxBefore =
        db.select('SELECT COALESCE(MAX(id), 0) AS m FROM objects').first['m'] as int;
    for (final object in objects) {
      final keyLower = object.key.toLowerCase();
      insert.execute([
        scopeId,
        object.key,
        keyLower,
        object.sizeBytes,
        object.modifiedUtc,
        object.type.id,
      ]);
      if (db.updatedRows == 0) {
        // Same key means the same key_lower, so the trigram index stays valid.
        update.execute([
          keyLower,
          object.sizeBytes,
          object.modifiedUtc,
          object.type.id,
          scopeId,
          object.key,
        ]);
      }
    }
    // Add new rows to the trigram index in one statement. Rows updated above
    // already have the same key and key_lower, so they need no index change.
    db.execute(
      'INSERT INTO objects_search(rowid, key_lower) '
      'SELECT id, key_lower FROM objects WHERE id > ?',
      [maxBefore],
    );
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  } finally {
    insert.close();
    update.close();
  }
}

void clearObjects(Database db, int scopeId) {
  db.execute('BEGIN IMMEDIATE');
  try {
    db.execute('DELETE FROM objects WHERE scope_id = ?', [scopeId]);
    db.execute("INSERT INTO objects_search(objects_search) VALUES('rebuild')");
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

int countObjects(Database db, int scopeId) {
  final rows = db.select(
    'SELECT COUNT(*) AS c FROM objects WHERE scope_id = ?',
    [scopeId],
  );
  return rows.first['c'] as int;
}

const int _ftsProbeLimit = 256;

List<IndexedObject> queryFiltered(
  Database db,
  int scopeId,
  BucketFilter filter, {
  int limit = 200,
  int offset = 0,
}) {
  final fragment = filter.fragment.trim().toLowerCase();
  final clauses = <String>['o.scope_id = ?'];
  final parameters = <Object?>[scopeId];

  if (filter.category != null) {
    clauses.add('o.type = ?');
    parameters.add(filter.category!.id);
  }
  if (filter.minBytes != null) {
    clauses.add('o.size_bytes >= ?');
    parameters.add(filter.minBytes);
  }
  if (filter.maxBytes != null) {
    clauses.add('o.size_bytes <= ?');
    parameters.add(filter.maxBytes);
  }

  final direction = filter.sortDirection == SortDirection.desc ? 'DESC' : 'ASC';
  final orderBy = switch (filter.sortField) {
    SortField.name => 'o.key COLLATE NOCASE $direction, o.key $direction',
    SortField.size => 'o.size_bytes $direction, o.key COLLATE NOCASE ASC',
    SortField.modified => 'o.modified_utc $direction, o.key COLLATE NOCASE ASC',
  };

  // Selective fragments of 3+ characters use the trigram index. Broad matches
  // and shorter fragments use the literal scan, which is faster for them.
  if (fragment.runes.length >= 3) {
    final match = '"${fragment.replaceAll('"', '""')}"';
    try {
      final probe = db.select(
        'SELECT COUNT(*) AS c FROM '
        '(SELECT 1 FROM objects_search WHERE objects_search MATCH ? LIMIT ?)',
        [match, _ftsProbeLimit],
      ).first['c'] as int;
      if (probe < _ftsProbeLimit) {
        final rows = db.select(
          'SELECT o.key, o.size_bytes, o.modified_utc, o.type '
          'FROM objects_search JOIN objects o ON o.id = objects_search.rowid '
          'WHERE objects_search MATCH ? AND ${clauses.join(' AND ')} '
          'ORDER BY $orderBy LIMIT ? OFFSET ?',
          [match, ...parameters, limit, offset],
        );
        return _mapObjectRows(rows);
      }
    } catch (_) {
      // Fall back to a literal scan if the FTS5 query cannot be parsed.
    }
  }

  final scanClauses = [...clauses];
  final scanParameters = [...parameters];
  if (fragment.isNotEmpty) {
    scanClauses.add('instr(o.key_lower, ?) > 0');
    scanParameters.add(fragment);
  }
  final rows = db.select(
    'SELECT o.key, o.size_bytes, o.modified_utc, o.type FROM objects o '
    'WHERE ${scanClauses.join(' AND ')} ORDER BY $orderBy LIMIT ? OFFSET ?',
    [...scanParameters, limit, offset],
  );
  return _mapObjectRows(rows);
}

List<IndexedObject> _mapObjectRows(ResultSet rows) => rows
    .map(
      (row) => IndexedObject(
        key: row['key'] as String,
        sizeBytes: row['size_bytes'] as int,
        modifiedUtc: row['modified_utc'] as int,
        type: FileTypeCategory.fromId(row['type'] as String),
      ),
    )
    .toList(growable: false);

void resetStaleScans(Database db) {
  db.execute(
    "UPDATE scans SET state = 'idle' WHERE state IN ('scanning', 'waiting')",
  );
}

void deleteProfileData(Database db, int profileId) {
  final scopeRows = db.select(
    'SELECT id FROM scopes WHERE profile_id = ?',
    [profileId],
  );
  db.execute('BEGIN IMMEDIATE');
  try {
    for (final row in scopeRows) {
      final scopeId = row['id'] as int;
      db.execute('DELETE FROM objects WHERE scope_id = ?', [scopeId]);
      db.execute('DELETE FROM scans WHERE scope_id = ?', [scopeId]);
    }
    db.execute('DELETE FROM scopes WHERE profile_id = ?', [profileId]);
    db.execute('DELETE FROM profiles WHERE id = ?', [profileId]);
    db.execute("INSERT INTO objects_search(objects_search) VALUES('rebuild')");
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}
