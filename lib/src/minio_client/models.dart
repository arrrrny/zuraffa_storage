part of 'package:zuraffa_storage/src/minio_client.dart';

// ---------------------------------------------------------------------------
// Data classes
// ---------------------------------------------------------------------------

/// Metadata/stat result from [MinioClient.statObject].
class ObjectStat {
  /// Creates an object stat.
  const ObjectStat({
    required this.etag,
    required this.size,
    required this.lastModified,
    required this.metadata,
  });

  /// The object's entity tag.
  final String etag;

  /// The object's size in bytes.
  final int size;

  /// When the object was last modified, when the server said.
  final DateTime? lastModified;

  /// The object's custom metadata.
  final Map<String, String> metadata;

  @override
  String toString() =>
      'ObjectStat(etag=$etag, size=$size, lastModified=$lastModified)';
}

/// Info about a listed object.
class ObjectInfo {
  /// Creates an object listing entry.
  const ObjectInfo({
    required this.key,
    required this.size,
    required this.etag,
    this.lastModified,
  });

  /// The object key.
  final String key;

  /// The object's size in bytes.
  final int size;

  /// The object's entity tag.
  final String etag;

  /// When the object was last modified, when the server said.
  final DateTime? lastModified;

  @override
  String toString() => 'ObjectInfo(key=$key, size=$size, etag=$etag)';
}
