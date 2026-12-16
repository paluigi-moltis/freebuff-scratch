/// A saved connection profile. The secret key is never part of this model.
class StorageProfile {
  const StorageProfile({
    this.id,
    required this.name,
    required this.endpoint,
    required this.region,
    required this.accessKey,
    required this.pathStyle,
  });

  final int? id;
  final String name;
  final String endpoint;
  final String region;
  final String accessKey;
  final bool pathStyle;

  StorageProfile copyWith({
    int? id,
    String? name,
    String? endpoint,
    String? region,
    String? accessKey,
    bool? pathStyle,
  }) {
    return StorageProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      endpoint: endpoint ?? this.endpoint,
      region: region ?? this.region,
      accessKey: accessKey ?? this.accessKey,
      pathStyle: pathStyle ?? this.pathStyle,
    );
  }
}
