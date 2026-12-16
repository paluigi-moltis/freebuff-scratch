import '../../models/filter_spec.dart';
import '../../util/format.dart';

/// One row in the browser list. Folders only appear in the live listing;
/// filtered results are objects only and use the full key as [name].
class BrowserRow {
  const BrowserRow({
    required this.isFolder,
    required this.key,
    required this.name,
    required this.size,
    required this.modified,
    required this.type,
  });

  factory BrowserRow.folder(String prefix) {
    var trimmed = prefix;
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final slash = trimmed.lastIndexOf('/');
    final name = slash < 0 ? trimmed : trimmed.substring(slash + 1);
    return BrowserRow(
      isFolder: true,
      key: prefix,
      name: name.isEmpty ? prefix : name,
      size: 0,
      modified: null,
      type: FileTypeCategory.other,
    );
  }

  factory BrowserRow.object({
    required String key,
    required String name,
    required int size,
    DateTime? modified,
    required FileTypeCategory type,
  }) {
    return BrowserRow(
      isFolder: false,
      key: key,
      name: name,
      size: size,
      modified: modified,
      type: type,
    );
  }

  final bool isFolder;
  final String key;
  final String name;
  final int size;
  final DateTime? modified;
  final FileTypeCategory type;

  String get sizeLabel => formatBytes(size);
  String get modifiedLabel => formatDateTime(modified);
}
