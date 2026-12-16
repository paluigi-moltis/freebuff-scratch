String formatBytes(int bytes) {
  if (bytes < 0) bytes = 0;
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var index = 0;
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024;
    index++;
  }
  final digits = value >= 100 ? 0 : 1;
  return '${value.toStringAsFixed(digits)} ${units[index]}';
}

String formatDateTime(DateTime? value) {
  if (value == null) return '—';
  final v = value.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${v.year}-${two(v.month)}-${two(v.day)} ${two(v.hour)}:${two(v.minute)}';
}

String formatDuration(Duration duration) {
  if (duration.inMilliseconds < 1000) {
    return '${(duration.inMilliseconds / 1000).toStringAsFixed(1)}s';
  }
  if (duration.inSeconds < 60) return '${duration.inSeconds}s';
  final minutes = duration.inMinutes;
  final seconds = duration.inSeconds % 60;
  return '${minutes}m ${seconds}s';
}

String baseName(String key) {
  var end = key.length;
  while (end > 0 && key[end - 1] == '/') {
    end--;
  }
  final trimmed = key.substring(0, end);
  final slash = trimmed.lastIndexOf('/');
  return slash < 0 ? trimmed : trimmed.substring(slash + 1);
}

/// Escapes a user string for use inside a SQL LIKE pattern with ESCAPE '\'.
String escapeLikePattern(String input) {
  return input
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');
}

/// Makes a safe file name from a key or user string. Never returns an empty
/// string or a path separator.
String sanitizeFileName(String name) {
  var value = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]'), '_').trim();
  if (value.isEmpty || value == '.' || value == '..') return 'download';
  return value;
}

/// Adds " (n)" before the extension until [exists] returns false.
String uniqueFileName(String name, bool Function(String name) exists) {
  if (!exists(name)) return name;
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  var index = 1;
  while (true) {
    final candidate = '$stem ($index)$ext';
    if (!exists(candidate)) return candidate;
    index++;
  }
}
