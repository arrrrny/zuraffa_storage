// dart format width=80
part of 'price_snapshot_document.dart';

// ignore_for_file: type=lint
final class PriceSnapshot
    implements ZorphyEntityBase<String>, ZorphyBoundedWireEncodable {
  const PriceSnapshot.fromTrusted({
    required this.id,
    required this.sellerId,
    required this.priceCents,
    required this.capturedAt,
  });

  final String id;

  final String sellerId;

  final int priceCents;

  final int capturedAt;

  static const PriceSnapshotLenses lenses = PriceSnapshotLenses();

  static const ZorphySingleKeyDescriptor<PriceSnapshot> descriptor =
      _PriceSnapshotDescriptor._();

  static const String idPointer = '/id';

  static const String sellerIdPointer = '/sellerId';

  static const String priceCentsPointer = '/priceCents';

  static const String capturedAtPointer = '/capturedAt';

  PriceSnapshotCopyWith get copyWith => _PriceSnapshotCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PriceSnapshot &&
        this.id == other.id &&
        this.sellerId == other.sellerId &&
        this.priceCents == other.priceCents &&
        this.capturedAt == other.capturedAt;
  }

  @override
  int get hashCode => Object.hashAll([id, sellerId, priceCents, capturedAt]);

  @override
  String toString() =>
      'PriceSnapshot(id: ${id}, sellerId: ${sellerId}, priceCents: ${priceCents}, capturedAt: ${capturedAt})';

  String get principalKey => id;

  static ZorphyBoundaryResult<PriceSnapshot> fromWire(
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
      return BoundaryErr<PriceSnapshot>(
        targetType: 'PriceSnapshot',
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
          'id',
          'sellerId',
          'priceCents',
          'capturedAt',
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
    final Object? raw_id = rawMap['id'];
    final String? _id = _boundaryAs<String>(raw_id, idPointer, violations);
    final Object? raw_sellerId = rawMap['sellerId'];
    final String? _sellerId = _boundaryAs<String>(
      raw_sellerId,
      sellerIdPointer,
      violations,
    );
    final Object? raw_priceCents = rawMap['priceCents'];
    final int? _priceCents = _boundaryAs<int>(
      raw_priceCents,
      priceCentsPointer,
      violations,
    );
    final Object? raw_capturedAt = rawMap['capturedAt'];
    final int? _capturedAt = _boundaryAs<int>(
      raw_capturedAt,
      capturedAtPointer,
      violations,
    );
    if (violations.isNotEmpty) {
      return BoundaryErr<PriceSnapshot>(
        targetType: 'PriceSnapshot',
        violations: violations,
      );
    }
    return BoundaryOk<PriceSnapshot>(
      PriceSnapshot.fromTrusted(
        id: _id!,
        sellerId: _sellerId!,
        priceCents: _priceCents!,
        capturedAt: _capturedAt!,
      ),
    );
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding PriceSnapshot',
      );
    }
    final map = <String, Object?>{};
    map['id'] = this.id;
    map['sellerId'] = this.sellerId;
    map['priceCents'] = this.priceCents;
    map['capturedAt'] = this.capturedAt;
    return map;
  }

  static ZorphyBoundaryResult<PriceSnapshot> fromJson(
    Map<String, dynamic> json,
  ) {
    return PriceSnapshot.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [PriceSnapshot].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<PriceSnapshot, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      idPointer => ZorphyLens<PriceSnapshot, Object?>(
        path: idPointer,
        get: (root) => root.id,
        set: (root, value) => root.copyWith(id: value as String),
      ),
      sellerIdPointer => ZorphyLens<PriceSnapshot, Object?>(
        path: sellerIdPointer,
        get: (root) => root.sellerId,
        set: (root, value) => root.copyWith(sellerId: value as String),
      ),
      priceCentsPointer => ZorphyLens<PriceSnapshot, Object?>(
        path: priceCentsPointer,
        get: (root) => root.priceCents,
        set: (root, value) => root.copyWith(priceCents: value as int),
      ),
      capturedAtPointer => ZorphyLens<PriceSnapshot, Object?>(
        path: capturedAtPointer,
        get: (root) => root.capturedAt,
        set: (root, value) => root.copyWith(capturedAt: value as int),
      ),
      _ => null,
    };
  }
}

abstract interface class PriceSnapshotCopyWith {
  PriceSnapshot call({
    String? id,
    String? sellerId,
    int? priceCents,
    int? capturedAt,
  });
}

final class _PriceSnapshotCopyWith implements PriceSnapshotCopyWith {
  const _PriceSnapshotCopyWith(this._value);

  final PriceSnapshot _value;

  @override
  PriceSnapshot call({
    Object? id,
    Object? sellerId,
    Object? priceCents,
    Object? capturedAt,
  }) {
    _value;
    return PriceSnapshot.fromTrusted(
      id: id == null ? _value.id : id as String,
      sellerId: sellerId == null ? _value.sellerId : sellerId as String,
      priceCents: priceCents == null ? _value.priceCents : priceCents as int,
      capturedAt: capturedAt == null ? _value.capturedAt : capturedAt as int,
    );
  }
}

final class PriceSnapshotPatch implements ZorphyPatch<PriceSnapshot> {
  PriceSnapshotPatch({
    PatchValue<String> id = const PatchValue.unchanged(),
    PatchValue<String> sellerId = const PatchValue.unchanged(),
    PatchValue<int> priceCents = const PatchValue.unchanged(),
    PatchValue<int> capturedAt = const PatchValue.unchanged(),
  }) : id = id,
       sellerId = sellerId,
       priceCents = priceCents,
       capturedAt = capturedAt;

  final PatchValue<String> id;

  final PatchValue<String> sellerId;

  final PatchValue<int> priceCents;

  final PatchValue<int> capturedAt;

  PriceSnapshotPatch withId(String value) {
    return PriceSnapshotPatch(
      id: PatchValue.set(value),
      sellerId: this.sellerId,
      priceCents: this.priceCents,
      capturedAt: this.capturedAt,
    );
  }

  PriceSnapshotPatch withSellerId(String value) {
    return PriceSnapshotPatch(
      id: this.id,
      sellerId: PatchValue.set(value),
      priceCents: this.priceCents,
      capturedAt: this.capturedAt,
    );
  }

  PriceSnapshotPatch withPriceCents(int value) {
    return PriceSnapshotPatch(
      id: this.id,
      sellerId: this.sellerId,
      priceCents: PatchValue.set(value),
      capturedAt: this.capturedAt,
    );
  }

  PriceSnapshotPatch withCapturedAt(int value) {
    return PriceSnapshotPatch(
      id: this.id,
      sellerId: this.sellerId,
      priceCents: this.priceCents,
      capturedAt: PatchValue.set(value),
    );
  }

  @override
  bool get isEmpty {
    return id.isUnchanged &&
        sellerId.isUnchanged &&
        priceCents.isUnchanged &&
        capturedAt.isUnchanged;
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
        pointer.isEmpty
            ? PriceSnapshot.idPointer
            : '${PriceSnapshot.idPointer}$pointer',
      );
    }
    for (final pointer in this.sellerId.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? PriceSnapshot.sellerIdPointer
            : '${PriceSnapshot.sellerIdPointer}$pointer',
      );
    }
    for (final pointer in this.priceCents.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? PriceSnapshot.priceCentsPointer
            : '${PriceSnapshot.priceCentsPointer}$pointer',
      );
    }
    for (final pointer in this.capturedAt.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? PriceSnapshot.capturedAtPointer
            : '${PriceSnapshot.capturedAtPointer}$pointer',
      );
    }
    return paths;
  }

  @override
  PriceSnapshot apply(covariant PriceSnapshot target) {
    if (isEmpty) return target;
    return target.copyWith(
      id: this.id.isUnchanged ? target.id : this.id.valueOrNull,
      sellerId: this.sellerId.isUnchanged
          ? target.sellerId
          : this.sellerId.valueOrNull,
      priceCents: this.priceCents.isUnchanged
          ? target.priceCents
          : this.priceCents.valueOrNull,
      capturedAt: this.capturedAt.isUnchanged
          ? target.capturedAt
          : this.capturedAt.valueOrNull,
    );
  }

  @override
  PriceSnapshotPatch compose(ZorphyPatch<PriceSnapshot> next) {
    if (next.isEmpty) return this;
    if (next is! PriceSnapshotPatch) {
      throw ArgumentError.value(
        next,
        'next',
        'PriceSnapshotPatch cannot compose ${next.runtimeType}',
      );
    }
    if (isEmpty) return next;
    return PriceSnapshotPatch(
      id: next.id.isUnchanged ? this.id : next.id,
      sellerId: next.sellerId.isUnchanged ? this.sellerId : next.sellerId,
      priceCents: next.priceCents.isUnchanged
          ? this.priceCents
          : next.priceCents,
      capturedAt: next.capturedAt.isUnchanged
          ? this.capturedAt
          : next.capturedAt,
    );
  }

  @override
  PriceSnapshotPatch invert(PriceSnapshot before) {
    return PriceSnapshotPatch(
      id: this.id.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.id),
      sellerId: this.sellerId.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.sellerId),
      priceCents: this.priceCents.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.priceCents),
      capturedAt: this.capturedAt.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.capturedAt),
    );
  }

  @override
  Map<String, Object?> toWire() {
    final wire = <String, Object?>{};
    if (this.id.isSet) wire['id'] = this.id.valueOrNull;
    if (this.sellerId.isSet) wire['sellerId'] = this.sellerId.valueOrNull;
    if (this.priceCents.isSet) wire['priceCents'] = this.priceCents.valueOrNull;
    if (this.capturedAt.isSet) wire['capturedAt'] = this.capturedAt.valueOrNull;
    return wire;
  }

  Map<String, Object?> toEnvelope({Object? principalKey}) {
    return <String, Object?>{
      'entityType': 'PriceSnapshot',
      'patchKind': 'PriceSnapshot',
      'principalKey': principalKey,
      'ops': toWire(),
    };
  }

  static PriceSnapshotPatch diff(PriceSnapshot previous, PriceSnapshot next) {
    if (identical(previous, next)) return PriceSnapshotPatch();
    final patch_id = previous.id != next.id
        ? PatchValue<String>.set(next.id)
        : const PatchValue<String>.unchanged();
    final patch_sellerId = previous.sellerId != next.sellerId
        ? PatchValue<String>.set(next.sellerId)
        : const PatchValue<String>.unchanged();
    final patch_priceCents = previous.priceCents != next.priceCents
        ? PatchValue<int>.set(next.priceCents)
        : const PatchValue<int>.unchanged();
    final patch_capturedAt = previous.capturedAt != next.capturedAt
        ? PatchValue<int>.set(next.capturedAt)
        : const PatchValue<int>.unchanged();
    return PriceSnapshotPatch(
      id: patch_id,
      sellerId: patch_sellerId,
      priceCents: patch_priceCents,
      capturedAt: patch_capturedAt,
    );
  }

  static ZorphyBoundaryResult<PriceSnapshotPatch> fromWire(
    Map<String, Object?> raw,
  ) {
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
    PatchValue<int>? priceCentsValue;
    if (ops != null && ops.containsKey('priceCents')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['priceCents'],
        '$prefix/priceCents',
        violations,
      );
      priceCentsValue = (() {
        final priceCentsDecoded = ZorphyPatchWire.as<int>(
          rawValue,
          '$prefix/priceCents',
          violations,
        );
        return priceCentsDecoded == null
            ? null
            : PatchValue<int>.set(priceCentsDecoded);
      })();
    }
    PatchValue<int>? capturedAtValue;
    if (ops != null && ops.containsKey('capturedAt')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['capturedAt'],
        '$prefix/capturedAt',
        violations,
      );
      capturedAtValue = (() {
        final capturedAtDecoded = ZorphyPatchWire.as<int>(
          rawValue,
          '$prefix/capturedAt',
          violations,
        );
        return capturedAtDecoded == null
            ? null
            : PatchValue<int>.set(capturedAtDecoded);
      })();
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<PriceSnapshotPatch>(
        targetType: 'PriceSnapshotPatch',
        violations: violations,
      );
    }
    return BoundaryOk<PriceSnapshotPatch>(
      PriceSnapshotPatch(
        id: idValue ?? const PatchValue<String>.unchanged(),
        sellerId: sellerIdValue ?? const PatchValue<String>.unchanged(),
        priceCents: priceCentsValue ?? const PatchValue<int>.unchanged(),
        capturedAt: capturedAtValue ?? const PatchValue<int>.unchanged(),
      ),
    );
  }
}

class PriceSnapshotMockData {
  PriceSnapshotMockData._();

  static PriceSnapshot single({int seed = 0, int depth = 0}) {
    return PriceSnapshot.fromTrusted(
      id: 'id-${seed}',
      sellerId: 'sellerid-${seed}',
      priceCents: seed % 97 + 970,
      capturedAt: seed % 97 + 817,
    );
  }

  static PriceSnapshot? maybeSingle({int seed = 0, int depth = 0}) {
    try {
      return single(seed: seed, depth: depth);
    } on UnsupportedError {
      return null;
    }
  }

  static List<PriceSnapshot> list({int count = 10}) {
    return List<PriceSnapshot>.generate(count, (index) => single(seed: index));
  }

  static PriceSnapshotPatch samplePatch() {
    var patch = PriceSnapshotPatch();
    patch = patch.withId('id-${0}');
    patch = patch.withSellerId('sellerid-${0}');
    patch = patch.withPriceCents(0 % 97 + 970);
    patch = patch.withCapturedAt(0 % 97 + 817);
    return patch;
  }
}

class PriceSnapshotWireFixtures {
  PriceSnapshotWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return PriceSnapshotMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('id'));
    maps.add(Map<String, Object?>.of(base)..['id'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('sellerId'));
    maps.add(Map<String, Object?>.of(base)..['sellerId'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('priceCents'));
    maps.add(Map<String, Object?>.of(base)..['priceCents'] = 'not-an-int');
    maps.add(Map<String, Object?>.of(base)..remove('capturedAt'));
    maps.add(Map<String, Object?>.of(base)..['capturedAt'] = 'not-an-int');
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

/// Typed lenses over [PriceSnapshot] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `PriceSnapshot.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class PriceSnapshotLenses {
  const PriceSnapshotLenses();

  ZorphyLens<PriceSnapshot, String> get id =>
      const ZorphyLens<PriceSnapshot, String>(
        path: PriceSnapshot.idPointer,
        get: _getId,
        set: _setId,
      );

  static String _getId(PriceSnapshot root) => root.id;

  static PriceSnapshot _setId(PriceSnapshot root, String value) =>
      root.copyWith(id: value);

  ZorphyLens<PriceSnapshot, String> get sellerId =>
      const ZorphyLens<PriceSnapshot, String>(
        path: PriceSnapshot.sellerIdPointer,
        get: _getSellerId,
        set: _setSellerId,
      );

  static String _getSellerId(PriceSnapshot root) => root.sellerId;

  static PriceSnapshot _setSellerId(PriceSnapshot root, String value) =>
      root.copyWith(sellerId: value);

  ZorphyLens<PriceSnapshot, int> get priceCents =>
      const ZorphyLens<PriceSnapshot, int>(
        path: PriceSnapshot.priceCentsPointer,
        get: _getPriceCents,
        set: _setPriceCents,
      );

  static int _getPriceCents(PriceSnapshot root) => root.priceCents;

  static PriceSnapshot _setPriceCents(PriceSnapshot root, int value) =>
      root.copyWith(priceCents: value);

  ZorphyLens<PriceSnapshot, int> get capturedAt =>
      const ZorphyLens<PriceSnapshot, int>(
        path: PriceSnapshot.capturedAtPointer,
        get: _getCapturedAt,
        set: _setCapturedAt,
      );

  static int _getCapturedAt(PriceSnapshot root) => root.capturedAt;

  static PriceSnapshot _setCapturedAt(PriceSnapshot root, int value) =>
      root.copyWith(capturedAt: value);
}

/// Typed field descriptors over [PriceSnapshot] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `PriceSnapshotFields.all`.
abstract final class PriceSnapshotFields {
  static const ZorphyField<PriceSnapshot, String> id =
      ZorphyField<PriceSnapshot, String>(
        name: 'id',
        jsonKey: 'id',
        pointer: PriceSnapshot.idPointer,
        get: _getId,
        set: _setId,
      );

  static const ZorphyField<PriceSnapshot, String> sellerId =
      ZorphyField<PriceSnapshot, String>(
        name: 'sellerId',
        jsonKey: 'sellerId',
        pointer: PriceSnapshot.sellerIdPointer,
        get: _getSellerId,
        set: _setSellerId,
      );

  static const ZorphyField<PriceSnapshot, int> priceCents =
      ZorphyField<PriceSnapshot, int>(
        name: 'priceCents',
        jsonKey: 'priceCents',
        pointer: PriceSnapshot.priceCentsPointer,
        get: _getPriceCents,
        set: _setPriceCents,
      );

  static const ZorphyField<PriceSnapshot, int> capturedAt =
      ZorphyField<PriceSnapshot, int>(
        name: 'capturedAt',
        jsonKey: 'capturedAt',
        pointer: PriceSnapshot.capturedAtPointer,
        get: _getCapturedAt,
        set: _setCapturedAt,
      );

  static final List<ZorphyField<PriceSnapshot, Object?>> all =
      List.unmodifiable([
        id.asObject,
        sellerId.asObject,
        priceCents.asObject,
        capturedAt.asObject,
      ]);

  static String _getId(PriceSnapshot root) => root.id;

  static PriceSnapshot _setId(PriceSnapshot root, String value) =>
      root.copyWith(id: value);

  static String _getSellerId(PriceSnapshot root) => root.sellerId;

  static PriceSnapshot _setSellerId(PriceSnapshot root, String value) =>
      root.copyWith(sellerId: value);

  static int _getPriceCents(PriceSnapshot root) => root.priceCents;

  static PriceSnapshot _setPriceCents(PriceSnapshot root, int value) =>
      root.copyWith(priceCents: value);

  static int _getCapturedAt(PriceSnapshot root) => root.capturedAt;

  static PriceSnapshot _setCapturedAt(PriceSnapshot root, int value) =>
      root.copyWith(capturedAt: value);
}

/// The reflection-free descriptor for [PriceSnapshot] (issue #251).
final class _PriceSnapshotDescriptor
    implements
        ZorphySingleKeyDescriptor<PriceSnapshot>,
        ZorphyPatchWireDecodable<PriceSnapshot>,
        ZorphyKeyMapDigestible<PriceSnapshot>,
        ZorphySingleKeyDigestible<PriceSnapshot> {
  const _PriceSnapshotDescriptor._();

  String get typeName {
    return 'PriceSnapshot';
  }

  int get schemaVersion {
    return 1;
  }

  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire {
    return null;
  }

  List<Field<PriceSnapshot, Object?>> get principalKeyFields {
    return [
      Field<PriceSnapshot, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
    ];
  }

  Field<PriceSnapshot, Object?> get principalKeyField {
    return principalKeyFields.single;
  }

  Map<String, Object?> encodeKey(PriceSnapshot entity) {
    return <String, Object?>{'id': entity.id};
  }

  ZorphyBoundaryResult<void> validateKey(PriceSnapshot entity) {
    final violations = <FieldViolation>[];
    if (violations.isEmpty) return const BoundaryOk<void>(null);
    return BoundaryErr<void>(
      targetType: 'PriceSnapshot',
      violations: List<FieldViolation>.unmodifiable(violations),
    );
  }

  String keyDigest(PriceSnapshot entity) {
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

  Object? keyComponent(PriceSnapshot entity, String field) {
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
          path: PriceSnapshot.idPointer,
          expected: 'String',
          actual: c0 == null ? 'null' : c0.runtimeType.toString(),
          code: c0 == null ? 'missing_principal_key' : 'invalid_principal_key',
        ),
      );
    }
    if (violations.isNotEmpty) {
      return BoundaryErr(
        targetType: 'PriceSnapshot',
        violations: List<FieldViolation>.unmodifiable(violations),
      );
    }
    return BoundaryOk(c0 as String);
  }

  List<Field<PriceSnapshot, Object?>> get fields {
    return [
      Field<PriceSnapshot, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
      Field<PriceSnapshot, Object?>(
        'sellerId',
        (entity) => entity.sellerId,
        (entity, value) => entity.copyWith(sellerId: value as String),
      ),
      Field<PriceSnapshot, Object?>(
        'priceCents',
        (entity) => entity.priceCents,
        (entity, value) => entity.copyWith(priceCents: value as int),
      ),
      Field<PriceSnapshot, Object?>(
        'capturedAt',
        (entity) => entity.capturedAt,
        (entity, value) => entity.copyWith(capturedAt: value as int),
      ),
    ];
  }

  List<ZorphyIndex<PriceSnapshot>> get indexes {
    return const <ZorphyIndex<PriceSnapshot>>[];
  }

  ZorphyPatch<PriceSnapshot> diff(PriceSnapshot previous, PriceSnapshot next) {
    return PriceSnapshotPatch.diff(previous, next);
  }

  PriceSnapshot applyPatch(
    PriceSnapshot entity,
    ZorphyPatch<PriceSnapshot> patch,
  ) {
    return patch.apply(entity);
  }

  Map<String, Object?> toWire(PriceSnapshot entity) {
    return entity.toWire();
  }

  ZorphyBoundaryResult<PriceSnapshot> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
  }) {
    return PriceSnapshot.fromWire(raw, mode: mode);
  }

  ZorphyBoundaryResult<ZorphyPatch<PriceSnapshot>> patchFromWire(
    Map<String, Object?> raw,
  ) {
    return PriceSnapshotPatch.fromWire(raw)
        .fold<ZorphyBoundaryResult<ZorphyPatch<PriceSnapshot>>>(
          (value) => BoundaryOk<ZorphyPatch<PriceSnapshot>>(value),
          (error) => BoundaryErr<ZorphyPatch<PriceSnapshot>>(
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

  Object principalKeyOf(PriceSnapshot entity) {
    return entity.id;
  }

  Field<PriceSnapshot, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.startsWith('/')
        ? jsonPointer.substring(1)
        : jsonPointer;
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  Set<String> conflictingPaths(
    ZorphyPatch<PriceSnapshot> a,
    ZorphyPatch<PriceSnapshot> b,
  ) {
    final mine = a.toWire().keys.toSet();
    final theirs = b.toWire().keys.toSet();
    return <String>{for (final key in mine.intersection(theirs)) '/$key'};
  }

  ZorphyPatch<PriceSnapshot> composePatches(
    ZorphyPatch<PriceSnapshot> base,
    ZorphyPatch<PriceSnapshot> next,
  ) {
    return base.compose(next);
  }
}
