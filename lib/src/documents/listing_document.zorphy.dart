// dart format width=80
part of 'listing_document.dart';

// ignore_for_file: type=lint
final class Listing
    implements ZorphyEntityBase<String>, ZorphyBoundedWireEncodable {
  const Listing.fromTrusted({
    required this.id,
    required this.sellerId,
    required this.title,
    required this.updatedAt,
  });

  final String id;

  final String sellerId;

  final String title;

  final int updatedAt;

  static const ListingLenses lenses = ListingLenses();

  static const ZorphySingleKeyDescriptor<Listing> descriptor =
      _ListingDescriptor._();

  static const String idPointer = '/id';

  static const String sellerIdPointer = '/sellerId';

  static const String titlePointer = '/title';

  static const String updatedAtPointer = '/updatedAt';

  ListingCopyWith get copyWith => _ListingCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Listing &&
        this.id == other.id &&
        this.sellerId == other.sellerId &&
        this.title == other.title &&
        this.updatedAt == other.updatedAt;
  }

  @override
  int get hashCode => Object.hashAll([id, sellerId, title, updatedAt]);

  @override
  String toString() =>
      'Listing(id: ${id}, sellerId: ${sellerId}, title: ${title}, updatedAt: ${updatedAt})';

  String get principalKey => id;

  static ZorphyBoundaryResult<Listing> fromWire(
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
      return BoundaryErr<Listing>(
        targetType: 'Listing',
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
        if (!<String>{'id', 'sellerId', 'title', 'updatedAt'}.contains(key)) {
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
    final Object? raw_id = rawMap['id'];
    final String? _id = _boundaryAs<String>(raw_id, idPointer, violations);
    final Object? raw_sellerId = rawMap['sellerId'];
    final String? _sellerId = _boundaryAs<String>(
      raw_sellerId,
      sellerIdPointer,
      violations,
    );
    final Object? raw_title = rawMap['title'];
    final String? _title = _boundaryAs<String>(
      raw_title,
      titlePointer,
      violations,
    );
    final Object? raw_updatedAt = rawMap['updatedAt'];
    final int? _updatedAt = _boundaryAs<int>(
      raw_updatedAt,
      updatedAtPointer,
      violations,
    );
    if (violations.isNotEmpty) {
      return BoundaryErr<Listing>(
        targetType: 'Listing',
        violations: violations,
      );
    }
    return BoundaryOk<Listing>(
      Listing.fromTrusted(
        id: _id!,
        sellerId: _sellerId!,
        title: _title!,
        updatedAt: _updatedAt!,
      ),
    );
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding Listing',
      );
    }
    final map = <String, Object?>{};
    map['id'] = this.id;
    map['sellerId'] = this.sellerId;
    map['title'] = this.title;
    map['updatedAt'] = this.updatedAt;
    return map;
  }

  static ZorphyBoundaryResult<Listing> fromJson(Map<String, dynamic> json) {
    return Listing.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [Listing].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<Listing, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      idPointer => ZorphyLens<Listing, Object?>(
        path: idPointer,
        get: (root) => root.id,
        set: (root, value) => root.copyWith(id: value as String),
      ),
      sellerIdPointer => ZorphyLens<Listing, Object?>(
        path: sellerIdPointer,
        get: (root) => root.sellerId,
        set: (root, value) => root.copyWith(sellerId: value as String),
      ),
      titlePointer => ZorphyLens<Listing, Object?>(
        path: titlePointer,
        get: (root) => root.title,
        set: (root, value) => root.copyWith(title: value as String),
      ),
      updatedAtPointer => ZorphyLens<Listing, Object?>(
        path: updatedAtPointer,
        get: (root) => root.updatedAt,
        set: (root, value) => root.copyWith(updatedAt: value as int),
      ),
      _ => null,
    };
  }
}

abstract interface class ListingCopyWith {
  Listing call({String? id, String? sellerId, String? title, int? updatedAt});
}

final class _ListingCopyWith implements ListingCopyWith {
  const _ListingCopyWith(this._value);

  final Listing _value;

  @override
  Listing call({
    Object? id,
    Object? sellerId,
    Object? title,
    Object? updatedAt,
  }) {
    _value;
    return Listing.fromTrusted(
      id: id == null ? _value.id : id as String,
      sellerId: sellerId == null ? _value.sellerId : sellerId as String,
      title: title == null ? _value.title : title as String,
      updatedAt: updatedAt == null ? _value.updatedAt : updatedAt as int,
    );
  }
}

final class ListingPatch implements ZorphyPatch<Listing> {
  ListingPatch({
    PatchValue<String> id = const PatchValue.unchanged(),
    PatchValue<String> sellerId = const PatchValue.unchanged(),
    PatchValue<String> title = const PatchValue.unchanged(),
    PatchValue<int> updatedAt = const PatchValue.unchanged(),
  }) : id = id,
       sellerId = sellerId,
       title = title,
       updatedAt = updatedAt;

  final PatchValue<String> id;

  final PatchValue<String> sellerId;

  final PatchValue<String> title;

  final PatchValue<int> updatedAt;

  ListingPatch withId(String value) {
    return ListingPatch(
      id: PatchValue.set(value),
      sellerId: this.sellerId,
      title: this.title,
      updatedAt: this.updatedAt,
    );
  }

  ListingPatch withSellerId(String value) {
    return ListingPatch(
      id: this.id,
      sellerId: PatchValue.set(value),
      title: this.title,
      updatedAt: this.updatedAt,
    );
  }

  ListingPatch withTitle(String value) {
    return ListingPatch(
      id: this.id,
      sellerId: this.sellerId,
      title: PatchValue.set(value),
      updatedAt: this.updatedAt,
    );
  }

  ListingPatch withUpdatedAt(int value) {
    return ListingPatch(
      id: this.id,
      sellerId: this.sellerId,
      title: this.title,
      updatedAt: PatchValue.set(value),
    );
  }

  @override
  bool get isEmpty {
    return id.isUnchanged &&
        sellerId.isUnchanged &&
        title.isUnchanged &&
        updatedAt.isUnchanged;
  }

  @override
  bool get isNotEmpty {
    return !isEmpty;
  }

  @override
  Set<String> get changedPaths {
    final paths = <String>{};
    for (final pointer in this.id.changedPaths) {
      paths.add(
        pointer.isEmpty ? Listing.idPointer : '${Listing.idPointer}$pointer',
      );
    }
    for (final pointer in this.sellerId.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? Listing.sellerIdPointer
            : '${Listing.sellerIdPointer}$pointer',
      );
    }
    for (final pointer in this.title.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? Listing.titlePointer
            : '${Listing.titlePointer}$pointer',
      );
    }
    for (final pointer in this.updatedAt.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? Listing.updatedAtPointer
            : '${Listing.updatedAtPointer}$pointer',
      );
    }
    return paths;
  }

  @override
  Listing apply(covariant Listing target) {
    if (isEmpty) return target;
    return target.copyWith(
      id: this.id.isUnchanged ? target.id : this.id.valueOrNull,
      sellerId: this.sellerId.isUnchanged
          ? target.sellerId
          : this.sellerId.valueOrNull,
      title: this.title.isUnchanged ? target.title : this.title.valueOrNull,
      updatedAt: this.updatedAt.isUnchanged
          ? target.updatedAt
          : this.updatedAt.valueOrNull,
    );
  }

  @override
  ListingPatch compose(ZorphyPatch<Listing> next) {
    if (next.isEmpty) return this;
    if (next is! ListingPatch) {
      throw ArgumentError.value(
        next,
        'next',
        'ListingPatch cannot compose ${next.runtimeType}',
      );
    }
    if (isEmpty) return next;
    return ListingPatch(
      id: next.id.isUnchanged ? this.id : next.id,
      sellerId: next.sellerId.isUnchanged ? this.sellerId : next.sellerId,
      title: next.title.isUnchanged ? this.title : next.title,
      updatedAt: next.updatedAt.isUnchanged ? this.updatedAt : next.updatedAt,
    );
  }

  @override
  ListingPatch invert(Listing before) {
    return ListingPatch(
      id: this.id.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.id),
      sellerId: this.sellerId.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.sellerId),
      title: this.title.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.title),
      updatedAt: this.updatedAt.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.updatedAt),
    );
  }

  @override
  Map<String, Object?> toWire() {
    final wire = <String, Object?>{};
    if (this.id.isSet) wire['id'] = this.id.valueOrNull;
    if (this.sellerId.isSet) wire['sellerId'] = this.sellerId.valueOrNull;
    if (this.title.isSet) wire['title'] = this.title.valueOrNull;
    if (this.updatedAt.isSet) wire['updatedAt'] = this.updatedAt.valueOrNull;
    return wire;
  }

  Map<String, Object?> toEnvelope({Object? principalKey}) {
    return <String, Object?>{
      'entityType': 'Listing',
      'patchKind': 'Listing',
      'principalKey': principalKey,
      'ops': toWire(),
    };
  }

  static ListingPatch diff(Listing previous, Listing next) {
    if (identical(previous, next)) return ListingPatch();
    final patch_id = previous.id != next.id
        ? PatchValue<String>.set(next.id)
        : const PatchValue<String>.unchanged();
    final patch_sellerId = previous.sellerId != next.sellerId
        ? PatchValue<String>.set(next.sellerId)
        : const PatchValue<String>.unchanged();
    final patch_title = previous.title != next.title
        ? PatchValue<String>.set(next.title)
        : const PatchValue<String>.unchanged();
    final patch_updatedAt = previous.updatedAt != next.updatedAt
        ? PatchValue<int>.set(next.updatedAt)
        : const PatchValue<int>.unchanged();
    return ListingPatch(
      id: patch_id,
      sellerId: patch_sellerId,
      title: patch_title,
      updatedAt: patch_updatedAt,
    );
  }

  static ZorphyBoundaryResult<ListingPatch> fromWire(Map<String, Object?> raw) {
    final violations = <FieldViolation>[];
    final ops = ZorphyPatchWire.opsOf(raw, '', violations);
    final prefix = ZorphyPatchWire.opsPathOf(raw);
    PatchValue<String>? idValue;
    if (ops != null && ops.containsKey('id')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['id'],
        '$prefix/id',
        violations,
      );
      idValue = (() {
        final idDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/id',
          violations,
        );
        return idDecoded == null ? null : PatchValue<String>.set(idDecoded);
      })();
    }
    PatchValue<String>? sellerIdValue;
    if (ops != null && ops.containsKey('sellerId')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['sellerId'],
        '$prefix/sellerId',
        violations,
      );
      sellerIdValue = (() {
        final sellerIdDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/sellerId',
          violations,
        );
        return sellerIdDecoded == null
            ? null
            : PatchValue<String>.set(sellerIdDecoded);
      })();
    }
    PatchValue<String>? titleValue;
    if (ops != null && ops.containsKey('title')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['title'],
        '$prefix/title',
        violations,
      );
      titleValue = (() {
        final titleDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/title',
          violations,
        );
        return titleDecoded == null
            ? null
            : PatchValue<String>.set(titleDecoded);
      })();
    }
    PatchValue<int>? updatedAtValue;
    if (ops != null && ops.containsKey('updatedAt')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['updatedAt'],
        '$prefix/updatedAt',
        violations,
      );
      updatedAtValue = (() {
        final updatedAtDecoded = ZorphyPatchWire.as<int>(
          rawValue,
          '$prefix/updatedAt',
          violations,
        );
        return updatedAtDecoded == null
            ? null
            : PatchValue<int>.set(updatedAtDecoded);
      })();
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<ListingPatch>(
        targetType: 'ListingPatch',
        violations: violations,
      );
    }
    return BoundaryOk<ListingPatch>(
      ListingPatch(
        id: idValue ?? const PatchValue<String>.unchanged(),
        sellerId: sellerIdValue ?? const PatchValue<String>.unchanged(),
        title: titleValue ?? const PatchValue<String>.unchanged(),
        updatedAt: updatedAtValue ?? const PatchValue<int>.unchanged(),
      ),
    );
  }
}

class ListingMockData {
  ListingMockData._();

  static Listing single({int seed = 0, int depth = 0}) {
    return Listing.fromTrusted(
      id: 'id-${seed}',
      sellerId: 'sellerid-${seed}',
      title: 'title-${seed}',
      updatedAt: seed % 97 + 334,
    );
  }

  static Listing? maybeSingle({int seed = 0, int depth = 0}) {
    try {
      return single(seed: seed, depth: depth);
    } on UnsupportedError {
      return null;
    }
  }

  static List<Listing> list({int count = 10}) {
    return List<Listing>.generate(count, (index) => single(seed: index));
  }

  static ListingPatch samplePatch() {
    var patch = ListingPatch();
    patch = patch.withId('id-${0}');
    patch = patch.withSellerId('sellerid-${0}');
    patch = patch.withTitle('title-${0}');
    patch = patch.withUpdatedAt(0 % 97 + 334);
    return patch;
  }
}

class ListingWireFixtures {
  ListingWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return ListingMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('id'));
    maps.add(Map<String, Object?>.of(base)..['id'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('sellerId'));
    maps.add(Map<String, Object?>.of(base)..['sellerId'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('title'));
    maps.add(Map<String, Object?>.of(base)..['title'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('updatedAt'));
    maps.add(Map<String, Object?>.of(base)..['updatedAt'] = 'not-an-int');
    return maps;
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

/// Typed lenses over [Listing] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `Listing.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class ListingLenses {
  const ListingLenses();

  ZorphyLens<Listing, String> get id => const ZorphyLens<Listing, String>(
    path: Listing.idPointer,
    get: _getId,
    set: _setId,
  );

  static String _getId(Listing root) => root.id;

  static Listing _setId(Listing root, String value) => root.copyWith(id: value);

  ZorphyLens<Listing, String> get sellerId => const ZorphyLens<Listing, String>(
    path: Listing.sellerIdPointer,
    get: _getSellerId,
    set: _setSellerId,
  );

  static String _getSellerId(Listing root) => root.sellerId;

  static Listing _setSellerId(Listing root, String value) =>
      root.copyWith(sellerId: value);

  ZorphyLens<Listing, String> get title => const ZorphyLens<Listing, String>(
    path: Listing.titlePointer,
    get: _getTitle,
    set: _setTitle,
  );

  static String _getTitle(Listing root) => root.title;

  static Listing _setTitle(Listing root, String value) =>
      root.copyWith(title: value);

  ZorphyLens<Listing, int> get updatedAt => const ZorphyLens<Listing, int>(
    path: Listing.updatedAtPointer,
    get: _getUpdatedAt,
    set: _setUpdatedAt,
  );

  static int _getUpdatedAt(Listing root) => root.updatedAt;

  static Listing _setUpdatedAt(Listing root, int value) =>
      root.copyWith(updatedAt: value);
}

/// Typed field descriptors over [Listing] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `ListingFields.all`.
abstract final class ListingFields {
  static const ZorphyField<Listing, String> id = ZorphyField<Listing, String>(
    name: 'id',
    jsonKey: 'id',
    pointer: Listing.idPointer,
    get: _getId,
    set: _setId,
  );

  static const ZorphyField<Listing, String> sellerId =
      ZorphyField<Listing, String>(
        name: 'sellerId',
        jsonKey: 'sellerId',
        pointer: Listing.sellerIdPointer,
        get: _getSellerId,
        set: _setSellerId,
      );

  static const ZorphyField<Listing, String> title =
      ZorphyField<Listing, String>(
        name: 'title',
        jsonKey: 'title',
        pointer: Listing.titlePointer,
        get: _getTitle,
        set: _setTitle,
      );

  static const ZorphyField<Listing, int> updatedAt = ZorphyField<Listing, int>(
    name: 'updatedAt',
    jsonKey: 'updatedAt',
    pointer: Listing.updatedAtPointer,
    get: _getUpdatedAt,
    set: _setUpdatedAt,
  );

  static final List<ZorphyField<Listing, Object?>> all = List.unmodifiable([
    id.asObject,
    sellerId.asObject,
    title.asObject,
    updatedAt.asObject,
  ]);

  static String _getId(Listing root) => root.id;

  static Listing _setId(Listing root, String value) => root.copyWith(id: value);

  static String _getSellerId(Listing root) => root.sellerId;

  static Listing _setSellerId(Listing root, String value) =>
      root.copyWith(sellerId: value);

  static String _getTitle(Listing root) => root.title;

  static Listing _setTitle(Listing root, String value) =>
      root.copyWith(title: value);

  static int _getUpdatedAt(Listing root) => root.updatedAt;

  static Listing _setUpdatedAt(Listing root, int value) =>
      root.copyWith(updatedAt: value);
}

/// The reflection-free descriptor for [Listing] (issue #251).
final class _ListingDescriptor
    implements
        ZorphySingleKeyDescriptor<Listing>,
        ZorphyPatchWireDecodable<Listing>,
        ZorphyKeyMapDigestible<Listing>,
        ZorphySingleKeyDigestible<Listing> {
  const _ListingDescriptor._();

  String get typeName {
    return 'Listing';
  }

  int get schemaVersion {
    return 1;
  }

  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire {
    return null;
  }

  List<Field<Listing, Object?>> get principalKeyFields {
    return [
      Field<Listing, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
    ];
  }

  Field<Listing, Object?> get principalKeyField {
    return principalKeyFields.single;
  }

  Map<String, Object?> encodeKey(Listing entity) {
    return <String, Object?>{'id': entity.id};
  }

  ZorphyBoundaryResult<void> validateKey(Listing entity) {
    final violations = <FieldViolation>[];
    if (violations.isEmpty) return const BoundaryOk<void>(null);
    return BoundaryErr<void>(
      targetType: 'Listing',
      violations: List<FieldViolation>.unmodifiable(violations),
    );
  }

  String keyDigest(Listing entity) {
    return _keySegment('id', entity.id);
  }

  static String _keySegment(String field, Object? value) {
    final text = value == null ? '' : value.toString();
    final tag = value == null ? '~' : '=';
    return '${field.length}:$field^@$tag${text.length}:$text|';
  }

  String keyDigestOf(Object key) {
    if (key is! String) {
      throw ArgumentError.value(key, 'id', 'expected String');
    }
    return _keySegment('id', key);
  }

  Object? keyComponent(Listing entity, String field) {
    switch (field) {
      case 'id':
        return entity.id;
    }
    return null;
  }

  ZorphyBoundaryResult<String> decodeKey(Map<String, Object?> key) {
    final violations = <FieldViolation>[];
    final c0 = key['id'];
    if (c0 is! String) {
      violations.add(
        FieldViolation(
          path: Listing.idPointer,
          expected: 'String',
          actual: c0 == null ? 'null' : c0.runtimeType.toString(),
          code: c0 == null ? 'missing_principal_key' : 'invalid_principal_key',
        ),
      );
    }
    if (violations.isNotEmpty) {
      return BoundaryErr(
        targetType: 'Listing',
        violations: List<FieldViolation>.unmodifiable(violations),
      );
    }
    return BoundaryOk(c0 as String);
  }

  List<Field<Listing, Object?>> get fields {
    return [
      Field<Listing, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
      Field<Listing, Object?>(
        'sellerId',
        (entity) => entity.sellerId,
        (entity, value) => entity.copyWith(sellerId: value as String),
      ),
      Field<Listing, Object?>(
        'title',
        (entity) => entity.title,
        (entity, value) => entity.copyWith(title: value as String),
      ),
      Field<Listing, Object?>(
        'updatedAt',
        (entity) => entity.updatedAt,
        (entity, value) => entity.copyWith(updatedAt: value as int),
      ),
    ];
  }

  List<ZorphyIndex<Listing>> get indexes {
    return const <ZorphyIndex<Listing>>[];
  }

  ZorphyPatch<Listing> diff(Listing previous, Listing next) {
    return ListingPatch.diff(previous, next);
  }

  Listing applyPatch(Listing entity, ZorphyPatch<Listing> patch) {
    return patch.apply(entity);
  }

  Map<String, Object?> toWire(Listing entity) {
    return entity.toWire();
  }

  ZorphyBoundaryResult<Listing> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
  }) {
    return Listing.fromWire(raw, mode: mode);
  }

  ZorphyBoundaryResult<ZorphyPatch<Listing>> patchFromWire(
    Map<String, Object?> raw,
  ) {
    return ListingPatch.fromWire(raw)
        .fold<ZorphyBoundaryResult<ZorphyPatch<Listing>>>(
          (value) => BoundaryOk<ZorphyPatch<Listing>>(value),
          (error) => BoundaryErr<ZorphyPatch<Listing>>(
            targetType: error.targetType,
            violations: error.violations,
          ),
        );
  }

  ZorphyBoundaryResult<String> keyDigestFromMap(Map<String, Object?> key) {
    final decoded = decodeKey(key);
    return decoded.fold<ZorphyBoundaryResult<String>>(
      (value) => BoundaryOk<String>(_keySegment('id', value)),
      (error) => BoundaryErr<String>(
        targetType: error.targetType,
        violations: error.violations,
      ),
    );
  }

  Object principalKeyOf(Listing entity) {
    return entity.id;
  }

  Field<Listing, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.startsWith('/')
        ? jsonPointer.substring(1)
        : jsonPointer;
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  Set<String> conflictingPaths(ZorphyPatch<Listing> a, ZorphyPatch<Listing> b) {
    final mine = a.toWire().keys.toSet();
    final theirs = b.toWire().keys.toSet();
    return <String>{for (final key in mine.intersection(theirs)) '/$key'};
  }

  ZorphyPatch<Listing> composePatches(
    ZorphyPatch<Listing> base,
    ZorphyPatch<Listing> next,
  ) {
    return base.compose(next);
  }
}
