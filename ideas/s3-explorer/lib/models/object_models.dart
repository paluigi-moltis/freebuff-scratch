import 'filter_spec.dart';

class StorageObject {
  const StorageObject({
    required this.key,
    required this.size,
    this.lastModified,
  });

  final String key;
  final int size;
  final DateTime? lastModified;
}

class ObjectPage {
  const ObjectPage({
    this.objects = const [],
    this.commonPrefixes = const [],
    this.nextToken,
    this.isTruncated = false,
  });

  final List<StorageObject> objects;
  final List<String> commonPrefixes;
  final String? nextToken;
  final bool isTruncated;

  bool get hasNextPage => isTruncated && nextToken != null;
}

class DownloadStream {
  const DownloadStream({required this.stream, this.contentLength});

  final Stream<List<int>> stream;
  final int? contentLength;
}

class IndexedObject {
  const IndexedObject({
    required this.key,
    required this.sizeBytes,
    required this.modifiedUtc,
    required this.type,
  });

  final String key;
  final int sizeBytes;

  /// Epoch seconds in UTC. Zero when the server gave no date.
  final int modifiedUtc;
  final FileTypeCategory type;

  DateTime? get modified => modifiedUtc == 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(modifiedUtc * 1000, isUtc: true);
}

IndexedObject indexedObjectFor(StorageObject object) {
  final modified = object.lastModified;
  return IndexedObject(
    key: object.key,
    sizeBytes: object.size,
    modifiedUtc: modified == null
        ? 0
        : modified.toUtc().millisecondsSinceEpoch ~/ 1000,
    type: categoryForKey(object.key),
  );
}
