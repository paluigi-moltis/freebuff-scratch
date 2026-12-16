import 'package:flutter_test/flutter_test.dart';
import 'package:s3_explorer/models/filter_spec.dart';
import 'package:s3_explorer/util/format.dart';

void main() {
  group('file categories', () {
    test('maps extensions to categories, case-insensitively', () {
      expect(categoryForKey('photos/a.JPG'), FileTypeCategory.images);
      expect(categoryForKey('clips/movie.mp4'), FileTypeCategory.video);
      expect(categoryForKey('music/song.flac'), FileTypeCategory.audio);
      expect(categoryForKey('docs/report.pdf'), FileTypeCategory.documents);
      expect(categoryForKey('backup/data.tar.gz'), FileTypeCategory.archives);
      expect(categoryForKey('src/main.dart'), FileTypeCategory.codeText);
      expect(categoryForKey('README'), FileTypeCategory.other);
      expect(categoryForKey('archive.unknown'), FileTypeCategory.other);
      expect(categoryForKey('folder.v1/file'), FileTypeCategory.other);
      expect(categoryForKey('folder/'), FileTypeCategory.other);
      expect(categoryForKey('.hidden'), FileTypeCategory.other);
      expect(extensionOfKey('notes.txt'), 'txt');
      expect(extensionOfKey('noext'), isNull);
    });

    test('category ids round-trip for storage', () {
      for (final category in FileTypeCategory.values) {
        expect(FileTypeCategory.fromId(category.id), category);
      }
      expect(FileTypeCategory.codeText.id, 'code-text');
      expect(FileTypeCategory.fromId('nonsense'), FileTypeCategory.other);
    });
  });

  group('BucketFilter', () {
    test('is active only when a filter field is set, not for sort alone', () {
      expect(const BucketFilter().isActive, isFalse);
      expect(const BucketFilter(fragment: '   ').isActive, isFalse);
      expect(const BucketFilter(sortField: SortField.size, sortDirection: SortDirection.desc).isActive, isFalse);
      expect(const BucketFilter(fragment: 'a').isActive, isTrue);
      expect(const BucketFilter(category: FileTypeCategory.images).isActive, isTrue);
      expect(const BucketFilter(minBytes: 0).isActive, isTrue);
      expect(const BucketFilter(maxBytes: 10).isActive, isTrue);
    });

    test('copyWith can set and clear nullable fields', () {
      final base = const BucketFilter(
        fragment: 'x',
        category: FileTypeCategory.images,
        minBytes: 1,
        maxBytes: 2,
      );
      final cleared = base.copyWith(category: null, minBytes: null);
      expect(cleared.category, isNull);
      expect(cleared.minBytes, isNull);
      expect(cleared.maxBytes, 2);
      expect(cleared.fragment, 'x');
      final changed = cleared.copyWith(maxBytes: null, sortDirection: SortDirection.desc);
      expect(changed.maxBytes, isNull);
      expect(changed.sortDirection, SortDirection.desc);
    });
  });

  group('format helpers', () {
    test('formatBytes', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(999), '999 B');
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(150000), '146 KB');
      expect(formatBytes(1048576), '1.0 MB');
      expect(formatBytes(5 * 1024 * 1024 * 1024), '5.0 GB');
      expect(formatBytes(-5), '0 B');
    });

    test('formatDateTime and formatDuration', () {
      expect(formatDateTime(null), '—');
      expect(formatDateTime(DateTime(2024, 5, 6, 7, 8)), '2024-05-06 07:08');
      expect(formatDuration(const Duration(milliseconds: 400)), '0.4s');
      expect(formatDuration(const Duration(seconds: 2)), '2s');
      expect(formatDuration(const Duration(minutes: 1, seconds: 5)), '1m 5s');
    });

    test('baseName strips folders and trailing slashes', () {
      expect(baseName('a/b/c.txt'), 'c.txt');
      expect(baseName('top.txt'), 'top.txt');
      expect(baseName('folder/sub/'), 'sub');
      expect(baseName(''), '');
    });

    test('escapeLikePattern escapes wildcard and escape characters', () {
      expect(escapeLikePattern(r'50%_a\b'), r'50\%\_a\\b');
      expect(escapeLikePattern('plain'), 'plain');
    });

    test('sanitizeFileName and uniqueFileName', () {
      expect(sanitizeFileName('my:file?*.txt'), 'my_file__.txt');
      expect(sanitizeFileName('  '), 'download');
      expect(sanitizeFileName('..'), 'download');
      expect(sanitizeFileName('a/b'), 'a_b');
      final taken = {'report.pdf', 'report (1).pdf'};
      expect(uniqueFileName('report.pdf', taken.contains), 'report (2).pdf');
      expect(uniqueFileName('photo.png', taken.contains), 'photo.png');
    });
  });
}
