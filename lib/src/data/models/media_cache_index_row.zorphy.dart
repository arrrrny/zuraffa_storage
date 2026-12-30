// dart format width=80
part of 'media_cache_index_row.dart';

// ignore_for_file: type=lint
final class _ZorphyCopyWithSentinel {
  const _ZorphyCopyWithSentinel();
}

const Object _sentinel = _ZorphyCopyWithSentinel();
bool _zorphyCopyWithIdentical(Object? a, Object? b) {
  return identical(a, b);
}

final class MediaCacheIndexRow
    implements ZorphyValueBase, ZorphyBoundedWireEncodable {
  const MediaCacheIndexRow.fromTrusted({
    required this.uri,
    required this.file,
    required this.bytes,
    required this.fetchedAt,
    required this.lastUsed,
    this.contentType,
  });

  final String uri;

  final String file;

  final int bytes;

  final int fetchedAt;

  final int lastUsed;

  final String? contentType;

  static const MediaCacheIndexRowLenses lenses = MediaCacheIndexRowLenses();

  static const ZorphyValueDescriptor<MediaCacheIndexRow> descriptor =
      _MediaCacheIndexRowDescriptor._();

  static const String uriPointer = '/uri';

  static const String filePointer = '/file';

  static const String bytesPointer = '/bytes';

  static const String fetchedAtPointer = '/fetchedAt';

  static const String lastUsedPointer = '/lastUsed';

  static const String contentTypePointer = '/contentType';

  MediaCacheIndexRowCopyWith get copyWith => _MediaCacheIndexRowCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MediaCacheIndexRow &&
        this.uri == other.uri &&
        this.file == other.file &&
        this.bytes == other.bytes &&
        this.fetchedAt == other.fetchedAt &&
        this.lastUsed == other.lastUsed &&
        this.contentType == other.contentType;
  }

  @override
  int get hashCode =>
      Object.hashAll([uri, file, bytes, fetchedAt, lastUsed, contentType]);

  @override
  String toString() =>
      'MediaCacheIndexRow(uri: ${uri}, file: ${file}, bytes: ${bytes}, fetchedAt: ${fetchedAt}, lastUsed: ${lastUsed}, contentType: ${contentType})';

  static ZorphyBoundaryResult<MediaCacheIndexRow> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
    int depth = 0,
    int maxDepth = 64,
  }) {
    final violations = <FieldViolation>[];
    var rawMap = raw;
    final persistedVersion = rawMap['schemaVersion'] ?? 1;
    if (persistedVersion is! int) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion > 1) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int <= 1',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion < 1) {
      rawMap = rawMap;
    }
    if (rawMap.containsKey('schemaVersion')) {
      rawMap = Map<String, Object?>.of(rawMap)..remove('schemaVersion');
    }
    if (depth > maxDepth) {
      return BoundaryErr<MediaCacheIndexRow>(
        targetType: 'MediaCacheIndexRow',
        violations: <FieldViolation>[
          FieldViolation(
            path: '',
            expected: 'depth <= $maxDepth',
            actual: 'depth $depth',
            code: 'max_depth_exceeded',
          ),
        ],
      );
    }
    if (mode == ZorphyWireMode.strict) {
      for (final key in rawMap.keys) {
        if (!<String>{
          'uri',
          'file',
          'bytes',
          'fetchedAt',
          'lastUsed',
          'contentType',
        }.contains(key)) {
          violations.add(
            FieldViolation(
              path: '/${ZorphyPatchWire.pointerToken(key)}',
              expected: 'a declared field',
              actual: 'unknown key',
              code: 'unknown_field',
            ),
          );
        }
      }
    }
    final Object? raw_uri = rawMap['uri'];
    final String? _uri = _boundaryAs<String>(raw_uri, uriPointer, violations);
    final Object? raw_file = rawMap['file'];
    final String? _file = _boundaryAs<String>(
      raw_file,
      filePointer,
      violations,
    );
    final Object? raw_bytes = rawMap['bytes'];
    final int? _bytes = _boundaryAs<int>(raw_bytes, bytesPointer, violations);
    final Object? raw_fetchedAt = rawMap['fetchedAt'];
    final int? _fetchedAt = _boundaryAs<int>(
      raw_fetchedAt,
      fetchedAtPointer,
      violations,
    );
    final Object? raw_lastUsed = rawMap['lastUsed'];
    final int? _lastUsed = _boundaryAs<int>(
      raw_lastUsed,
      lastUsedPointer,
      violations,
    );
    final Object? raw_contentType = rawMap['contentType'];
    String? _contentType;
    if (raw_contentType != null) {
      _contentType = _boundaryAs<String>(
        raw_contentType,
        contentTypePointer,
        violations,
      );
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<MediaCacheIndexRow>(
        targetType: 'MediaCacheIndexRow',
        violations: violations,
      );
    }
    return BoundaryOk<MediaCacheIndexRow>(
      MediaCacheIndexRow.fromTrusted(
        uri: _uri!,
        file: _file!,
        bytes: _bytes!,
        fetchedAt: _fetchedAt!,
        lastUsed: _lastUsed!,
        contentType: _contentType,
      ),
    );
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding MediaCacheIndexRow',
      );
    }
    final map = <String, Object?>{};
    map['uri'] = this.uri;
    map['file'] = this.file;
    map['bytes'] = this.bytes;
    map['fetchedAt'] = this.fetchedAt;
    map['lastUsed'] = this.lastUsed;
    final _contentType = this.contentType;
    if (_contentType != null) {
      map['contentType'] = _contentType;
    }
    return map;
  }

  static ZorphyBoundaryResult<MediaCacheIndexRow> fromJson(
    Map<String, dynamic> json,
  ) {
    return MediaCacheIndexRow.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [MediaCacheIndexRow].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<MediaCacheIndexRow, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      uriPointer => ZorphyLens<MediaCacheIndexRow, Object?>(
        path: uriPointer,
        get: (root) => root.uri,
        set: (root, value) => root.copyWith(uri: value as String),
      ),
      filePointer => ZorphyLens<MediaCacheIndexRow, Object?>(
        path: filePointer,
        get: (root) => root.file,
        set: (root, value) => root.copyWith(file: value as String),
      ),
      bytesPointer => ZorphyLens<MediaCacheIndexRow, Object?>(
        path: bytesPointer,
        get: (root) => root.bytes,
        set: (root, value) => root.copyWith(bytes: value as int),
      ),
      fetchedAtPointer => ZorphyLens<MediaCacheIndexRow, Object?>(
        path: fetchedAtPointer,
        get: (root) => root.fetchedAt,
        set: (root, value) => root.copyWith(fetchedAt: value as int),
      ),
      lastUsedPointer => ZorphyLens<MediaCacheIndexRow, Object?>(
        path: lastUsedPointer,
        get: (root) => root.lastUsed,
        set: (root, value) => root.copyWith(lastUsed: value as int),
      ),
      contentTypePointer => ZorphyLens<MediaCacheIndexRow, Object?>(
        path: contentTypePointer,
        get: (root) => root.contentType,
        set: (root, value) => root.copyWith(contentType: value as String?),
      ),
      _ => null,
    };
  }
}

abstract interface class MediaCacheIndexRowCopyWith {
  MediaCacheIndexRow call({
    String? uri,
    String? file,
    int? bytes,
    int? fetchedAt,
    int? lastUsed,
    Object? contentType = _sentinel,
  });
}

final class _MediaCacheIndexRowCopyWith implements MediaCacheIndexRowCopyWith {
  const _MediaCacheIndexRowCopyWith(this._value);

  final MediaCacheIndexRow _value;

  @override
  MediaCacheIndexRow call({
    Object? uri,
    Object? file,
    Object? bytes,
    Object? fetchedAt,
    Object? lastUsed,
    Object? contentType = _sentinel,
  }) {
    _value;
    return MediaCacheIndexRow.fromTrusted(
      uri: uri == null ? _value.uri : uri as String,
      file: file == null ? _value.file : file as String,
      bytes: bytes == null ? _value.bytes : bytes as int,
      fetchedAt: fetchedAt == null ? _value.fetchedAt : fetchedAt as int,
      lastUsed: lastUsed == null ? _value.lastUsed : lastUsed as int,
      contentType: _zorphyCopyWithIdentical(contentType, _sentinel)
          ? _value.contentType
          : contentType as String?,
    );
  }
}

class MediaCacheIndexRowMockData {
  MediaCacheIndexRowMockData._();

  static MediaCacheIndexRow single({int seed = 0, int depth = 0}) {
    return MediaCacheIndexRow.fromTrusted(
      uri: 'uri-${seed}',
      file: 'file-${seed}',
      bytes: seed % 97 + 491,
      fetchedAt: seed % 97 + 444,
      lastUsed: seed % 97 + 827,
      contentType: 'contenttype-${seed}',
    );
  }

  static MediaCacheIndexRow? maybeSingle({int seed = 0, int depth = 0}) {
    try {
      return single(seed: seed, depth: depth);
    } on UnsupportedError {
      return null;
    }
  }

  static List<MediaCacheIndexRow> list({int count = 10}) {
    return List<MediaCacheIndexRow>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

String _boundaryDescribe(Object? value) {
  if (value == null) {
    return 'null';
  }
  final text = value.toString();
  final clipped = text.length > 60 ? '${text.substring(0, 60)}…' : text;
  return '${value.runtimeType} ("$clipped")';
}

T? _boundaryAs<T>(Object? value, String path, List<FieldViolation> violations) {
  if (value is T) {
    return value;
  }
  violations.add(
    FieldViolation(
      path: path,
      expected: '$T',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}

/// Typed lenses over [MediaCacheIndexRow] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `MediaCacheIndexRow.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class MediaCacheIndexRowLenses {
  const MediaCacheIndexRowLenses();

  ZorphyLens<MediaCacheIndexRow, String> get uri =>
      const ZorphyLens<MediaCacheIndexRow, String>(
        path: MediaCacheIndexRow.uriPointer,
        get: _getUri,
        set: _setUri,
      );

  static String _getUri(MediaCacheIndexRow root) => root.uri;

  static MediaCacheIndexRow _setUri(MediaCacheIndexRow root, String value) =>
      root.copyWith(uri: value);

  ZorphyLens<MediaCacheIndexRow, String> get file =>
      const ZorphyLens<MediaCacheIndexRow, String>(
        path: MediaCacheIndexRow.filePointer,
        get: _getFile,
        set: _setFile,
      );

  static String _getFile(MediaCacheIndexRow root) => root.file;

  static MediaCacheIndexRow _setFile(MediaCacheIndexRow root, String value) =>
      root.copyWith(file: value);

  ZorphyLens<MediaCacheIndexRow, int> get bytes =>
      const ZorphyLens<MediaCacheIndexRow, int>(
        path: MediaCacheIndexRow.bytesPointer,
        get: _getBytes,
        set: _setBytes,
      );

  static int _getBytes(MediaCacheIndexRow root) => root.bytes;

  static MediaCacheIndexRow _setBytes(MediaCacheIndexRow root, int value) =>
      root.copyWith(bytes: value);

  ZorphyLens<MediaCacheIndexRow, int> get fetchedAt =>
      const ZorphyLens<MediaCacheIndexRow, int>(
        path: MediaCacheIndexRow.fetchedAtPointer,
        get: _getFetchedAt,
        set: _setFetchedAt,
      );

  static int _getFetchedAt(MediaCacheIndexRow root) => root.fetchedAt;

  static MediaCacheIndexRow _setFetchedAt(MediaCacheIndexRow root, int value) =>
      root.copyWith(fetchedAt: value);

  ZorphyLens<MediaCacheIndexRow, int> get lastUsed =>
      const ZorphyLens<MediaCacheIndexRow, int>(
        path: MediaCacheIndexRow.lastUsedPointer,
        get: _getLastUsed,
        set: _setLastUsed,
      );

  static int _getLastUsed(MediaCacheIndexRow root) => root.lastUsed;

  static MediaCacheIndexRow _setLastUsed(MediaCacheIndexRow root, int value) =>
      root.copyWith(lastUsed: value);

  ZorphyLens<MediaCacheIndexRow, String?> get contentType =>
      const ZorphyLens<MediaCacheIndexRow, String?>(
        path: MediaCacheIndexRow.contentTypePointer,
        get: _getContentType,
        set: _setContentType,
      );

  static String? _getContentType(MediaCacheIndexRow root) => root.contentType;

  static MediaCacheIndexRow _setContentType(
    MediaCacheIndexRow root,
    String? value,
  ) => root.copyWith(contentType: value);
}

/// Typed field descriptors over [MediaCacheIndexRow] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `MediaCacheIndexRowFields.all`.
abstract final class MediaCacheIndexRowFields {
  static const ZorphyField<MediaCacheIndexRow, String> uri =
      ZorphyField<MediaCacheIndexRow, String>(
        name: 'uri',
        jsonKey: 'uri',
        pointer: MediaCacheIndexRow.uriPointer,
        get: _getUri,
        set: _setUri,
      );

  static const ZorphyField<MediaCacheIndexRow, String> file =
      ZorphyField<MediaCacheIndexRow, String>(
        name: 'file',
        jsonKey: 'file',
        pointer: MediaCacheIndexRow.filePointer,
        get: _getFile,
        set: _setFile,
      );

  static const ZorphyField<MediaCacheIndexRow, int> bytes =
      ZorphyField<MediaCacheIndexRow, int>(
        name: 'bytes',
        jsonKey: 'bytes',
        pointer: MediaCacheIndexRow.bytesPointer,
        get: _getBytes,
        set: _setBytes,
      );

  static const ZorphyField<MediaCacheIndexRow, int> fetchedAt =
      ZorphyField<MediaCacheIndexRow, int>(
        name: 'fetchedAt',
        jsonKey: 'fetchedAt',
        pointer: MediaCacheIndexRow.fetchedAtPointer,
        get: _getFetchedAt,
        set: _setFetchedAt,
      );

  static const ZorphyField<MediaCacheIndexRow, int> lastUsed =
      ZorphyField<MediaCacheIndexRow, int>(
        name: 'lastUsed',
        jsonKey: 'lastUsed',
        pointer: MediaCacheIndexRow.lastUsedPointer,
        get: _getLastUsed,
        set: _setLastUsed,
      );

  static const ZorphyField<MediaCacheIndexRow, String?> contentType =
      ZorphyField<MediaCacheIndexRow, String?>(
        name: 'contentType',
        jsonKey: 'contentType',
        pointer: MediaCacheIndexRow.contentTypePointer,
        get: _getContentType,
        set: _setContentType,
      );

  static final List<ZorphyField<MediaCacheIndexRow, Object?>> all =
      List.unmodifiable([
        uri.asObject,
        file.asObject,
        bytes.asObject,
        fetchedAt.asObject,
        lastUsed.asObject,
        contentType.asObject,
      ]);

  static String _getUri(MediaCacheIndexRow root) => root.uri;

  static MediaCacheIndexRow _setUri(MediaCacheIndexRow root, String value) =>
      root.copyWith(uri: value);

  static String _getFile(MediaCacheIndexRow root) => root.file;

  static MediaCacheIndexRow _setFile(MediaCacheIndexRow root, String value) =>
      root.copyWith(file: value);

  static int _getBytes(MediaCacheIndexRow root) => root.bytes;

  static MediaCacheIndexRow _setBytes(MediaCacheIndexRow root, int value) =>
      root.copyWith(bytes: value);

  static int _getFetchedAt(MediaCacheIndexRow root) => root.fetchedAt;

  static MediaCacheIndexRow _setFetchedAt(MediaCacheIndexRow root, int value) =>
      root.copyWith(fetchedAt: value);

  static int _getLastUsed(MediaCacheIndexRow root) => root.lastUsed;

  static MediaCacheIndexRow _setLastUsed(MediaCacheIndexRow root, int value) =>
      root.copyWith(lastUsed: value);

  static String? _getContentType(MediaCacheIndexRow root) => root.contentType;

  static MediaCacheIndexRow _setContentType(
    MediaCacheIndexRow root,
    String? value,
  ) => root.copyWith(contentType: value);
}

/// The reflection-free value descriptor for [MediaCacheIndexRow] (arrrrny/zorphy#1167).
final class _MediaCacheIndexRowDescriptor
    implements ZorphyValueDescriptor<MediaCacheIndexRow> {
  const _MediaCacheIndexRowDescriptor._();

  String get typeName {
    return 'MediaCacheIndexRow';
  }

  List<Field<MediaCacheIndexRow, Object?>> get fields {
    return [
      Field<MediaCacheIndexRow, Object?>(
        'uri',
        (entity) => entity.uri,
        (entity, value) => entity.copyWith(uri: value as String),
      ),
      Field<MediaCacheIndexRow, Object?>(
        'file',
        (entity) => entity.file,
        (entity, value) => entity.copyWith(file: value as String),
      ),
      Field<MediaCacheIndexRow, Object?>(
        'bytes',
        (entity) => entity.bytes,
        (entity, value) => entity.copyWith(bytes: value as int),
      ),
      Field<MediaCacheIndexRow, Object?>(
        'fetchedAt',
        (entity) => entity.fetchedAt,
        (entity, value) => entity.copyWith(fetchedAt: value as int),
      ),
      Field<MediaCacheIndexRow, Object?>(
        'lastUsed',
        (entity) => entity.lastUsed,
        (entity, value) => entity.copyWith(lastUsed: value as int),
      ),
      Field<MediaCacheIndexRow, Object?>(
        'contentType',
        (entity) => entity.contentType,
        (entity, value) => entity.copyWith(contentType: value as String?),
      ),
    ];
  }

  Map<String, Object?> toWire(MediaCacheIndexRow entity) {
    return entity.toWire();
  }

  ZorphyBoundaryResult<MediaCacheIndexRow> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
  }) {
    return MediaCacheIndexRow.fromWire(raw, mode: mode);
  }

  Field<MediaCacheIndexRow, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.startsWith('/')
        ? jsonPointer.substring(1)
        : jsonPointer;
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }
}
