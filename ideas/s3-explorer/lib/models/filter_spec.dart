/// File categories derived from the key's extension. S3 listings carry no
/// content type, so the extension is all we have.
enum FileTypeCategory {
  images('images', 'Images'),
  video('video', 'Video'),
  audio('audio', 'Audio'),
  documents('documents', 'Documents'),
  archives('archives', 'Archives'),
  codeText('code-text', 'Code / text'),
  other('other', 'Other');

  const FileTypeCategory(this.id, this.label);

  final String id;
  final String label;

  static FileTypeCategory fromId(String id) {
    for (final value in values) {
      if (value.id == id) return value;
    }
    return other;
  }
}

final Map<String, FileTypeCategory> _extensionCategories = {
  for (final ext in [
    'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'svg', 'heic', 'heif', 'tif',
    'tiff', 'avif', 'ico',
  ])
    ext: FileTypeCategory.images,
  for (final ext in [
    'mp4', 'mkv', 'mov', 'avi', 'webm', 'm4v', 'mpeg', 'mpg', 'wmv', 'flv',
  ])
    ext: FileTypeCategory.video,
  for (final ext in [
    'mp3', 'wav', 'flac', 'aac', 'ogg', 'm4a', 'wma', 'opus',
  ])
    ext: FileTypeCategory.audio,
  for (final ext in [
    'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'odt', 'ods', 'odp',
    'rtf', 'pages', 'numbers',
  ])
    ext: FileTypeCategory.documents,
  for (final ext in [
    'zip', 'tar', 'gz', 'tgz', 'bz2', 'xz', '7z', 'rar', 'zst', 'iso',
  ])
    ext: FileTypeCategory.archives,
  for (final ext in [
    'txt', 'md', 'markdown', 'json', 'xml', 'yaml', 'yml', 'toml', 'ini',
    'cfg', 'conf', 'csv', 'tsv', 'log', 'html', 'htm', 'css', 'scss', 'js',
    'jsx', 'ts', 'tsx', 'dart', 'py', 'java', 'kt', 'kts', 'c', 'h', 'cpp',
    'hpp', 'cc', 'cs', 'go', 'rs', 'rb', 'php', 'swift', 'sh', 'bash', 'zsh',
    'sql', 'r', 'lua', 'pl', 'vue', 'svelte',
  ])
    ext: FileTypeCategory.codeText,
};

/// Lowercase extension of the last path segment, or null when there is none.
String? extensionOfKey(String key) {
  final slash = key.lastIndexOf('/');
  final name = slash < 0 ? key : key.substring(slash + 1);
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return null;
  return name.substring(dot + 1).toLowerCase();
}

FileTypeCategory categoryForKey(String key) {
  final ext = extensionOfKey(key);
  if (ext == null) return FileTypeCategory.other;
  return _extensionCategories[ext] ?? FileTypeCategory.other;
}

enum SortField { name, size, modified }

enum SortDirection { asc, desc }

class BucketFilter {
  const BucketFilter({
    this.fragment = '',
    this.category,
    this.minBytes,
    this.maxBytes,
    this.sortField = SortField.name,
    this.sortDirection = SortDirection.asc,
  });

  final String fragment;
  final FileTypeCategory? category;
  final int? minBytes;
  final int? maxBytes;
  final SortField sortField;
  final SortDirection sortDirection;

  /// True when at least one whole-bucket filter is set. Sorting alone does not
  /// make a filter active.
  bool get isActive =>
      fragment.trim().isNotEmpty ||
      category != null ||
      minBytes != null ||
      maxBytes != null;

  static const Object _unset = Object();

  BucketFilter copyWith({
    String? fragment,
    Object? category = _unset,
    Object? minBytes = _unset,
    Object? maxBytes = _unset,
    SortField? sortField,
    SortDirection? sortDirection,
  }) {
    return BucketFilter(
      fragment: fragment ?? this.fragment,
      category: identical(category, _unset)
          ? this.category
          : category as FileTypeCategory?,
      minBytes: identical(minBytes, _unset) ? this.minBytes : minBytes as int?,
      maxBytes: identical(maxBytes, _unset) ? this.maxBytes : maxBytes as int?,
      sortField: sortField ?? this.sortField,
      sortDirection: sortDirection ?? this.sortDirection,
    );
  }
}
