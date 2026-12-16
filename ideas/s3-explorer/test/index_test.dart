import 'package:flutter_test/flutter_test.dart';
import 'package:s3_explorer/index/index_database.dart';
import 'package:s3_explorer/models/filter_spec.dart';
import 'package:s3_explorer/models/object_models.dart';
import 'package:s3_explorer/models/scan_status.dart';
import 'package:s3_explorer/models/storage_profile.dart';
import 'package:sqlite3/sqlite3.dart';

StorageProfile _profile({int? id, String name = 'Test', String endpoint = 'http://a:9000'}) =>
    StorageProfile(
      id: id,
      name: name,
      endpoint: endpoint,
      region: 'us-east-1',
      accessKey: 'AK',
      pathStyle: true,
    );

IndexedObject _obj(String key, int size, int modified, FileTypeCategory type) =>
    IndexedObject(key: key, sizeBytes: size, modifiedUtc: modified, type: type);

void main() {
  group('profiles and scopes', () {
    test('profile insert, update, list and delete', () {
      final db = IndexDatabase.inMemory();
      final id = db.insertProfile(_profile());
      expect(db.listProfiles().single.id, id);
      expect(db.getProfile(id)!.accessKey, 'AK');
      db.updateProfile(_profile(id: id, name: 'Renamed', endpoint: 'https://b'));
      final updated = db.getProfile(id)!;
      expect(updated.name, 'Renamed');
      expect(updated.endpoint, 'https://b');
      db.deleteProfile(id);
      expect(db.listProfiles(), isEmpty);
      expect(db.getProfile(id), isNull);
    });

    test('scope is (profile, endpoint, bucket)', () {
      final db = IndexDatabase.inMemory();
      final p1 = db.insertProfile(_profile());
      final p2 = db.insertProfile(_profile(name: 'Other'));
      final s1 = db.scopeId(p1, 'http://a:9000', 'b');
      expect(db.scopeId(p1, 'http://a:9000', 'b'), s1);
      expect(db.scopeId(p1, 'http://other:9000', 'b'), isNot(s1));
      expect(db.scopeId(p1, 'http://a:9000', 'c'), isNot(s1));
      expect(db.scopeId(p2, 'http://a:9000', 'b'), isNot(s1));
    });

    test('deleting a profile removes its objects, scans and scopes only', () {
      final db = IndexDatabase.inMemory();
      final p1 = db.insertProfile(_profile());
      final p2 = db.insertProfile(_profile(name: 'Other'));
      final s1 = db.scopeId(p1, 'http://a:9000', 'b');
      final s2 = db.scopeId(p2, 'http://a:9000', 'b');
      db.insertObjectsPage(s1, [_obj('a.txt', 1, 1, FileTypeCategory.codeText)]);
      db.insertObjectsPage(s2, [_obj('b.txt', 2, 2, FileTypeCategory.codeText)]);
      db.writeScanStatus(ScanStatus(scopeId: s1, state: ScanState.complete, scannedCount: 1));
      db.deleteProfile(p1);
      expect(db.countObjects(s1), 0);
      expect(db.scanStatus(s1), isNull);
      expect(db.countObjects(s2), 1);
      expect(db.getProfile(p2), isNotNull);
    });
  });

  group('objects table', () {
    late IndexDatabase db;
    late int scope;
    late int otherScope;

    setUp(() {
      db = IndexDatabase.inMemory();
      final profile = db.insertProfile(_profile());
      scope = db.scopeId(profile, 'http://a:9000', 'b');
      otherScope = db.scopeId(profile, 'http://a:9000', 'other');
      db.insertObjectsPage(scope, [
        _obj('docs/Report 2024.PDF', 2000, 100, FileTypeCategory.documents),
        _obj('photos/beach.jpg', 5000, 300, FileTypeCategory.images),
        _obj('a_50%.txt', 10, 500, FileTypeCategory.codeText),
        _obj('big.zip', 5000000, 200, FileTypeCategory.archives),
        _obj('README', 100, 400, FileTypeCategory.other),
        _obj('photos/2024/x.png', 3000, 300, FileTypeCategory.images),
      ]);
      db.insertObjectsPage(otherScope, [
        _obj('other/beach.jpg', 1, 1, FileTypeCategory.images),
      ]);
    });

    tearDown(() => db.dispose());

    test('insert page upserts without duplicates', () {
      expect(db.countObjects(scope), 6);
      db.insertObjectsPage(scope, [
        _obj('big.zip', 42, 999, FileTypeCategory.archives),
        _obj('new.txt', 7, 900, FileTypeCategory.codeText),
      ]);
      expect(db.countObjects(scope), 7);
      final all = db.queryFiltered(scope, const BucketFilter());
      final big = all.firstWhere((o) => o.key == 'big.zip');
      expect(big.sizeBytes, 42);
      expect(big.modifiedUtc, 999);
    });

    test('queries stay inside the scope', () {
      final images = db.queryFiltered(scope, const BucketFilter(category: FileTypeCategory.images));
      expect(images.map((o) => o.key), ['photos/2024/x.png', 'photos/beach.jpg']);
    });

    test('name fragment is case-insensitive substring of the full key', () {
      final result = db.queryFiltered(scope, const BucketFilter(fragment: 'PHOTO'));
      expect(result.map((o) => o.key), ['photos/2024/x.png', 'photos/beach.jpg']);
      final nested = db.queryFiltered(scope, const BucketFilter(fragment: '2024'));
      expect(nested.map((o) => o.key), ['docs/Report 2024.PDF', 'photos/2024/x.png']);
      final trimmed = db.queryFiltered(scope, const BucketFilter(fragment: '  read  '));
      expect(trimmed.map((o) => o.key), ['README']);
    });

    test('LIKE wildcards in the fragment are literal', () {
      expect(
        db.queryFiltered(scope, const BucketFilter(fragment: '%')).map((o) => o.key),
        ['a_50%.txt'],
      );
      expect(
        db.queryFiltered(scope, const BucketFilter(fragment: '_')).map((o) => o.key),
        ['a_50%.txt'],
      );
      expect(
        db.queryFiltered(scope, const BucketFilter(fragment: r'\')).map((o) => o.key),
        isEmpty,
      );
    });

    test('type, size range and combined filters', () {
      expect(
        db.queryFiltered(scope, const BucketFilter(minBytes: 101, maxBytes: 3000)).map((o) => o.key),
        ['docs/Report 2024.PDF', 'photos/2024/x.png'],
      );
      expect(
        db.queryFiltered(scope, const BucketFilter(minBytes: 5000)).map((o) => o.key),
        ['big.zip', 'photos/beach.jpg'],
      );
      expect(
        db
            .queryFiltered(
              scope,
              const BucketFilter(
                category: FileTypeCategory.images,
                minBytes: 4000,
                fragment: 'beach',
              ),
            )
            .map((o) => o.key),
        ['photos/beach.jpg'],
      );
    });

    test('sorting by name, size and modified in both directions', () {
      List<String> keys(BucketFilter filter) =>
          db.queryFiltered(scope, filter).map((o) => o.key).toList();

      expect(
        keys(const BucketFilter()),
        ['a_50%.txt', 'big.zip', 'docs/Report 2024.PDF', 'photos/2024/x.png', 'photos/beach.jpg', 'README'],
      );
      expect(
        keys(const BucketFilter(sortField: SortField.name, sortDirection: SortDirection.desc)),
        ['README', 'photos/beach.jpg', 'photos/2024/x.png', 'docs/Report 2024.PDF', 'big.zip', 'a_50%.txt'],
      );
      expect(
        keys(const BucketFilter(sortField: SortField.size, sortDirection: SortDirection.desc)),
        ['big.zip', 'photos/beach.jpg', 'photos/2024/x.png', 'docs/Report 2024.PDF', 'README', 'a_50%.txt'],
      );
      expect(
        keys(const BucketFilter(sortField: SortField.modified, sortDirection: SortDirection.asc)),
        ['docs/Report 2024.PDF', 'big.zip', 'photos/2024/x.png', 'photos/beach.jpg', 'README', 'a_50%.txt'],
      );
      expect(
        keys(const BucketFilter(sortField: SortField.modified, sortDirection: SortDirection.desc)),
        ['a_50%.txt', 'README', 'photos/2024/x.png', 'photos/beach.jpg', 'big.zip', 'docs/Report 2024.PDF'],
      );
    });

    test('limit and offset page the result', () {
      final page = db.queryFiltered(scope, const BucketFilter(), limit: 2, offset: 2);
      expect(page.map((o) => o.key), ['docs/Report 2024.PDF', 'photos/2024/x.png']);
      final last = db.queryFiltered(scope, const BucketFilter(), limit: 200, offset: 4);
      expect(last.map((o) => o.key), ['photos/beach.jpg', 'README']);
    });

    test('fragment with query punctuation is matched literally', () {
      db.insertObjectsPage(scope, [
        _obj('odd/a"b*c?.txt', 5, 50, FileTypeCategory.codeText),
      ]);
      final result = db.queryFiltered(scope, const BucketFilter(fragment: 'a"b*'));
      expect(result.map((o) => o.key), ['odd/a"b*c?.txt']);
    });

    test('clearObjects rebuilds search and keeps other scopes searchable', () {
      db.clearObjects(scope);
      expect(db.countObjects(scope), 0);
      expect(db.countObjects(otherScope), 1);
      expect(
        db.queryFiltered(otherScope, const BucketFilter(fragment: 'beach')).single.key,
        'other/beach.jpg',
      );
      db.insertObjectsPage(scope, [
        _obj('new/after-clear.txt', 1, 1, FileTypeCategory.codeText),
      ]);
      expect(
        db.queryFiltered(scope, const BucketFilter(fragment: 'after-clear')).single.key,
        'new/after-clear.txt',
      );
      expect(
        db.queryFiltered(scope, const BucketFilter(fragment: 'beach')),
        isEmpty,
      );
    });

    test('scan status round-trips and stale states reset to idle', () {
      expect(db.scanStatus(scope), isNull);
      final status = ScanStatus(
        scopeId: scope,
        state: ScanState.scanning,
        startedUtc: DateTime.utc(2026, 1, 1, 10),
        lastError: 'x',
        scannedCount: 12,
      );
      db.writeScanStatus(status);
      final read = db.scanStatus(scope)!;
      expect(read.state, ScanState.scanning);
      expect(read.startedUtc, DateTime.utc(2026, 1, 1, 10));
      expect(read.scannedCount, 12);
      expect(read.lastError, 'x');

      db.writeScanStatus(ScanStatus(scopeId: otherScope, state: ScanState.waiting));
      db.resetStaleScans();
      expect(db.scanStatus(scope)!.state, ScanState.idle);
      expect(db.scanStatus(scope)!.scannedCount, 12);
      expect(db.scanStatus(otherScope)!.state, ScanState.idle);
      expect(db.countObjects(scope), 6);
    });
  });

  group('schema migration', () {
    test('rebuilds the trigram index from an older index file', () {
      final raw = sqlite3.openInMemory();
      raw.execute('''
        CREATE TABLE profiles (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          endpoint TEXT NOT NULL,
          region TEXT NOT NULL,
          access_key TEXT NOT NULL,
          path_style INTEGER NOT NULL DEFAULT 1,
          created_utc INTEGER NOT NULL
        );
        CREATE TABLE scopes (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          profile_id INTEGER NOT NULL,
          endpoint TEXT NOT NULL,
          bucket TEXT NOT NULL,
          UNIQUE (profile_id, endpoint, bucket)
        );
        CREATE TABLE objects (
          scope_id INTEGER NOT NULL,
          key TEXT NOT NULL,
          key_lower TEXT NOT NULL,
          size_bytes INTEGER NOT NULL,
          modified_utc INTEGER NOT NULL,
          type TEXT NOT NULL,
          PRIMARY KEY (scope_id, key)
        ) WITHOUT ROWID;
        CREATE INDEX objects_by_name ON objects (scope_id, key COLLATE NOCASE, key);
        CREATE INDEX objects_by_size ON objects (scope_id, size_bytes);
        CREATE INDEX objects_by_modified ON objects (scope_id, modified_utc);
        CREATE TABLE scans (
          scope_id INTEGER PRIMARY KEY,
          state TEXT NOT NULL,
          started_utc INTEGER,
          finished_utc INTEGER,
          last_error TEXT,
          scanned_count INTEGER NOT NULL DEFAULT 0
        );
        INSERT INTO profiles (id, name, endpoint, region, access_key, path_style, created_utc)
          VALUES (1, 'Old', 'http://a:9000', 'us-east-1', 'AK', 1, 0);
        INSERT INTO scopes (id, profile_id, endpoint, bucket)
          VALUES (1, 1, 'http://a:9000', 'b');
        INSERT INTO objects (scope_id, key, key_lower, size_bytes, modified_utc, type)
          VALUES (1, 'photos/beach.jpg', 'photos/beach.jpg', 10, 1, 'images'),
                 (1, 'docs/report.pdf', 'docs/report.pdf', 20, 2, 'documents');
      ''');
      final db = IndexDatabase(raw);
      addTearDown(db.dispose);
      expect(db.countObjects(1), 2);
      expect(
        db.queryFiltered(1, const BucketFilter(fragment: 'BEACH')).single.key,
        'photos/beach.jpg',
      );
      db.insertObjectsPage(1, [
        _obj('new/report-2.pdf', 30, 3, FileTypeCategory.documents),
      ]);
      expect(
        db.queryFiltered(1, const BucketFilter(fragment: 'report')).map((o) => o.key),
        ['docs/report.pdf', 'new/report-2.pdf'],
      );
      // A second open must not redo the migration or duplicate rows.
      final reopened = IndexDatabase(raw);
      expect(reopened.countObjects(1), 3);
      reopened.dispose();
    });
  });
}
