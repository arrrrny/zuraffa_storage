// dart format width=80
part of 'example_item.dart';

// ignore_for_file: type=lint
final class ExampleItem
    implements ZorphyEntityBase<String>, ZorphyBoundedWireEncodable {
  const ExampleItem.fromTrusted({
    required this.id,
    required this.title,
    required this.count,
  });

  final String id;

  final String title;

  final int count;

  static const ExampleItemLenses lenses = ExampleItemLenses();

  static const ZorphySingleKeyDescriptor<ExampleItem> descriptor =
      _ExampleItemDescriptor._();

  static const String idPointer = '/id';

  static const String titlePointer = '/title';

  static const String countPointer = '/count';

  ExampleItemCopyWith get copyWith => _ExampleItemCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ExampleItem &&
        this.id == other.id &&
        this.title == other.title &&
        this.count == other.count;
  }

  @override
  int get hashCode => Object.hashAll([id, title, count]);

  @override
  String toString() =>
      'ExampleItem(id: ${id}, title: ${title}, count: ${count})';

  String get principalKey => id;

  static ZorphyBoundaryResult<ExampleItem> fromWire(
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
      return BoundaryErr<ExampleItem>(
        targetType: 'ExampleItem',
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
        if (!<String>{'id', 'title', 'count'}.contains(key)) {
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
    final Object? raw_title = rawMap['title'];
    final String? _title = _boundaryAs<String>(
      raw_title,
      titlePointer,
      violations,
    );
    final Object? raw_count = rawMap['count'];
    final int? _count = _boundaryAs<int>(raw_count, countPointer, violations);
    if (violations.isNotEmpty) {
      return BoundaryErr<ExampleItem>(
        targetType: 'ExampleItem',
        violations: violations,
      );
    }
    return BoundaryOk<ExampleItem>(
      ExampleItem.fromTrusted(id: _id!, title: _title!, count: _count!),
    );
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding ExampleItem',
      );
    }
    final map = <String, Object?>{};
    map['id'] = this.id;
    map['title'] = this.title;
    map['count'] = this.count;
    return map;
  }

  static ZorphyBoundaryResult<ExampleItem> fromJson(Map<String, dynamic> json) {
    return ExampleItem.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [ExampleItem].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<ExampleItem, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      idPointer => ZorphyLens<ExampleItem, Object?>(
        path: idPointer,
        get: (root) => root.id,
        set: (root, value) => root.copyWith(id: value as String),
      ),
      titlePointer => ZorphyLens<ExampleItem, Object?>(
        path: titlePointer,
        get: (root) => root.title,
        set: (root, value) => root.copyWith(title: value as String),
      ),
      countPointer => ZorphyLens<ExampleItem, Object?>(
        path: countPointer,
        get: (root) => root.count,
        set: (root, value) => root.copyWith(count: value as int),
      ),
      _ => null,
    };
  }
}

abstract interface class ExampleItemCopyWith {
  ExampleItem call({String? id, String? title, int? count});
}

final class _ExampleItemCopyWith implements ExampleItemCopyWith {
  const _ExampleItemCopyWith(this._value);

  final ExampleItem _value;

  @override
  ExampleItem call({Object? id, Object? title, Object? count}) {
    _value;
    return ExampleItem.fromTrusted(
      id: id == null ? _value.id : id as String,
      title: title == null ? _value.title : title as String,
      count: count == null ? _value.count : count as int,
    );
  }
}

final class ExampleItemPatch implements ZorphyPatch<ExampleItem> {
  ExampleItemPatch({
    PatchValue<String> id = const PatchValue.unchanged(),
    PatchValue<String> title = const PatchValue.unchanged(),
    PatchValue<int> count = const PatchValue.unchanged(),
  }) : id = id,
       title = title,
       count = count;

  final PatchValue<String> id;

  final PatchValue<String> title;

  final PatchValue<int> count;

  ExampleItemPatch withId(String value) {
    return ExampleItemPatch(
      id: PatchValue.set(value),
      title: this.title,
      count: this.count,
    );
  }

  ExampleItemPatch withTitle(String value) {
    return ExampleItemPatch(
      id: this.id,
      title: PatchValue.set(value),
      count: this.count,
    );
  }

  ExampleItemPatch withCount(int value) {
    return ExampleItemPatch(
      id: this.id,
      title: this.title,
      count: PatchValue.set(value),
    );
  }

  @override
  bool get isEmpty {
    return id.isUnchanged && title.isUnchanged && count.isUnchanged;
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
            ? ExampleItem.idPointer
            : '${ExampleItem.idPointer}$pointer',
      );
    }
    for (final pointer in this.title.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? ExampleItem.titlePointer
            : '${ExampleItem.titlePointer}$pointer',
      );
    }
    for (final pointer in this.count.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? ExampleItem.countPointer
            : '${ExampleItem.countPointer}$pointer',
      );
    }
    return paths;
  }

  @override
  ExampleItem apply(covariant ExampleItem target) {
    if (isEmpty) return target;
    return target.copyWith(
      id: this.id.isUnchanged ? target.id : this.id.valueOrNull,
      title: this.title.isUnchanged ? target.title : this.title.valueOrNull,
      count: this.count.isUnchanged ? target.count : this.count.valueOrNull,
    );
  }

  @override
  ExampleItemPatch compose(ZorphyPatch<ExampleItem> next) {
    if (next.isEmpty) return this;
    if (next is! ExampleItemPatch) {
      throw ArgumentError.value(
        next,
        'next',
        'ExampleItemPatch cannot compose ${next.runtimeType}',
      );
    }
    if (isEmpty) return next;
    return ExampleItemPatch(
      id: next.id.isUnchanged ? this.id : next.id,
      title: next.title.isUnchanged ? this.title : next.title,
      count: next.count.isUnchanged ? this.count : next.count,
    );
  }

  @override
  ExampleItemPatch invert(ExampleItem before) {
    return ExampleItemPatch(
      id: this.id.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.id),
      title: this.title.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.title),
      count: this.count.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.count),
    );
  }

  @override
  Map<String, Object?> toWire() {
    final wire = <String, Object?>{};
    if (this.id.isSet) wire['id'] = this.id.valueOrNull;
    if (this.title.isSet) wire['title'] = this.title.valueOrNull;
    if (this.count.isSet) wire['count'] = this.count.valueOrNull;
    return wire;
  }

  Map<String, Object?> toEnvelope({Object? principalKey}) {
    return <String, Object?>{
      'entityType': 'ExampleItem',
      'patchKind': 'ExampleItem',
      'principalKey': principalKey,
      'ops': toWire(),
    };
  }

  static ExampleItemPatch diff(ExampleItem previous, ExampleItem next) {
    if (identical(previous, next)) return ExampleItemPatch();
    final patch_id = previous.id != next.id
        ? PatchValue<String>.set(next.id)
        : const PatchValue<String>.unchanged();
    final patch_title = previous.title != next.title
        ? PatchValue<String>.set(next.title)
        : const PatchValue<String>.unchanged();
    final patch_count = previous.count != next.count
        ? PatchValue<int>.set(next.count)
        : const PatchValue<int>.unchanged();
    return ExampleItemPatch(
      id: patch_id,
      title: patch_title,
      count: patch_count,
    );
  }

  static ZorphyBoundaryResult<ExampleItemPatch> fromWire(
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
    PatchValue<int>? countValue;
    if (ops != null && ops.containsKey('count')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['count'],
        '$prefix/count',
        violations,
      );
      countValue = (() {
        final countDecoded = ZorphyPatchWire.as<int>(
          rawValue,
          '$prefix/count',
          violations,
        );
        return countDecoded == null ? null : PatchValue<int>.set(countDecoded);
      })();
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<ExampleItemPatch>(
        targetType: 'ExampleItemPatch',
        violations: violations,
      );
    }
    return BoundaryOk<ExampleItemPatch>(
      ExampleItemPatch(
        id: idValue ?? const PatchValue<String>.unchanged(),
        title: titleValue ?? const PatchValue<String>.unchanged(),
        count: countValue ?? const PatchValue<int>.unchanged(),
      ),
    );
  }
}

class ExampleItemMockData {
  ExampleItemMockData._();

  static ExampleItem single({int seed = 0, int depth = 0}) {
    return ExampleItem.fromTrusted(
      id: 'id-${seed}',
      title: 'title-${seed}',
      count: seed % 97 + 343,
    );
  }

  static ExampleItem? maybeSingle({int seed = 0, int depth = 0}) {
    try {
      return single(seed: seed, depth: depth);
    } on UnsupportedError {
      return null;
    }
  }

  static List<ExampleItem> list({int count = 10}) {
    return List<ExampleItem>.generate(count, (index) => single(seed: index));
  }

  static ExampleItemPatch samplePatch() {
    var patch = ExampleItemPatch();
    patch = patch.withId('id-${0}');
    patch = patch.withTitle('title-${0}');
    patch = patch.withCount(0 % 97 + 343);
    return patch;
  }
}

class ExampleItemWireFixtures {
  ExampleItemWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return ExampleItemMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('id'));
    maps.add(Map<String, Object?>.of(base)..['id'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('title'));
    maps.add(Map<String, Object?>.of(base)..['title'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('count'));
    maps.add(Map<String, Object?>.of(base)..['count'] = 'not-an-int');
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

/// Typed lenses over [ExampleItem] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `ExampleItem.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class ExampleItemLenses {
  const ExampleItemLenses();

  ZorphyLens<ExampleItem, String> get id =>
      const ZorphyLens<ExampleItem, String>(
        path: ExampleItem.idPointer,
        get: _getId,
        set: _setId,
      );

  static String _getId(ExampleItem root) => root.id;

  static ExampleItem _setId(ExampleItem root, String value) =>
      root.copyWith(id: value);

  ZorphyLens<ExampleItem, String> get title =>
      const ZorphyLens<ExampleItem, String>(
        path: ExampleItem.titlePointer,
        get: _getTitle,
        set: _setTitle,
      );

  static String _getTitle(ExampleItem root) => root.title;

  static ExampleItem _setTitle(ExampleItem root, String value) =>
      root.copyWith(title: value);

  ZorphyLens<ExampleItem, int> get count => const ZorphyLens<ExampleItem, int>(
    path: ExampleItem.countPointer,
    get: _getCount,
    set: _setCount,
  );

  static int _getCount(ExampleItem root) => root.count;

  static ExampleItem _setCount(ExampleItem root, int value) =>
      root.copyWith(count: value);
}

/// Typed field descriptors over [ExampleItem] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `ExampleItemFields.all`.
abstract final class ExampleItemFields {
  static const ZorphyField<ExampleItem, String> id =
      ZorphyField<ExampleItem, String>(
        name: 'id',
        jsonKey: 'id',
        pointer: ExampleItem.idPointer,
        get: _getId,
        set: _setId,
      );

  static const ZorphyField<ExampleItem, String> title =
      ZorphyField<ExampleItem, String>(
        name: 'title',
        jsonKey: 'title',
        pointer: ExampleItem.titlePointer,
        get: _getTitle,
        set: _setTitle,
      );

  static const ZorphyField<ExampleItem, int> count =
      ZorphyField<ExampleItem, int>(
        name: 'count',
        jsonKey: 'count',
        pointer: ExampleItem.countPointer,
        get: _getCount,
        set: _setCount,
      );

  static final List<ZorphyField<ExampleItem, Object?>> all = List.unmodifiable([
    id.asObject,
    title.asObject,
    count.asObject,
  ]);

  static String _getId(ExampleItem root) => root.id;

  static ExampleItem _setId(ExampleItem root, String value) =>
      root.copyWith(id: value);

  static String _getTitle(ExampleItem root) => root.title;

  static ExampleItem _setTitle(ExampleItem root, String value) =>
      root.copyWith(title: value);

  static int _getCount(ExampleItem root) => root.count;

  static ExampleItem _setCount(ExampleItem root, int value) =>
      root.copyWith(count: value);
}

/// The reflection-free descriptor for [ExampleItem] (issue #251).
final class _ExampleItemDescriptor
    implements
        ZorphySingleKeyDescriptor<ExampleItem>,
        ZorphyPatchWireDecodable<ExampleItem>,
        ZorphyKeyMapDigestible<ExampleItem>,
        ZorphySingleKeyDigestible<ExampleItem> {
  const _ExampleItemDescriptor._();

  String get typeName {
    return 'ExampleItem';
  }

  int get schemaVersion {
    return 1;
  }

  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire {
    return null;
  }

  List<Field<ExampleItem, Object?>> get principalKeyFields {
    return [
      Field<ExampleItem, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
    ];
  }

  Field<ExampleItem, Object?> get principalKeyField {
    return principalKeyFields.single;
  }

  Map<String, Object?> encodeKey(ExampleItem entity) {
    return <String, Object?>{'id': entity.id};
  }

  ZorphyBoundaryResult<void> validateKey(ExampleItem entity) {
    final violations = <FieldViolation>[];
    if (violations.isEmpty) return const BoundaryOk<void>(null);
    return BoundaryErr<void>(
      targetType: 'ExampleItem',
      violations: List<FieldViolation>.unmodifiable(violations),
    );
  }

  String keyDigest(ExampleItem entity) {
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

  Object? keyComponent(ExampleItem entity, String field) {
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
          path: ExampleItem.idPointer,
          expected: 'String',
          actual: c0 == null ? 'null' : c0.runtimeType.toString(),
          code: c0 == null ? 'missing_principal_key' : 'invalid_principal_key',
        ),
      );
    }
    if (violations.isNotEmpty) {
      return BoundaryErr(
        targetType: 'ExampleItem',
        violations: List<FieldViolation>.unmodifiable(violations),
      );
    }
    return BoundaryOk(c0 as String);
  }

  List<Field<ExampleItem, Object?>> get fields {
    return [
      Field<ExampleItem, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
      Field<ExampleItem, Object?>(
        'title',
        (entity) => entity.title,
        (entity, value) => entity.copyWith(title: value as String),
      ),
      Field<ExampleItem, Object?>(
        'count',
        (entity) => entity.count,
        (entity, value) => entity.copyWith(count: value as int),
      ),
    ];
  }

  List<ZorphyIndex<ExampleItem>> get indexes {
    return const <ZorphyIndex<ExampleItem>>[];
  }

  ZorphyPatch<ExampleItem> diff(ExampleItem previous, ExampleItem next) {
    return ExampleItemPatch.diff(previous, next);
  }

  ExampleItem applyPatch(ExampleItem entity, ZorphyPatch<ExampleItem> patch) {
    return patch.apply(entity);
  }

  Map<String, Object?> toWire(ExampleItem entity) {
    return entity.toWire();
  }

  ZorphyBoundaryResult<ExampleItem> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
  }) {
    return ExampleItem.fromWire(raw, mode: mode);
  }

  ZorphyBoundaryResult<ZorphyPatch<ExampleItem>> patchFromWire(
    Map<String, Object?> raw,
  ) {
    return ExampleItemPatch.fromWire(raw)
        .fold<ZorphyBoundaryResult<ZorphyPatch<ExampleItem>>>(
          (value) => BoundaryOk<ZorphyPatch<ExampleItem>>(value),
          (error) => BoundaryErr<ZorphyPatch<ExampleItem>>(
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

  Object principalKeyOf(ExampleItem entity) {
    return entity.id;
  }

  Field<ExampleItem, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.startsWith('/')
        ? jsonPointer.substring(1)
        : jsonPointer;
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  Set<String> conflictingPaths(
    ZorphyPatch<ExampleItem> a,
    ZorphyPatch<ExampleItem> b,
  ) {
    final mine = a.toWire().keys.toSet();
    final theirs = b.toWire().keys.toSet();
    return <String>{for (final key in mine.intersection(theirs)) '/$key'};
  }

  ZorphyPatch<ExampleItem> composePatches(
    ZorphyPatch<ExampleItem> base,
    ZorphyPatch<ExampleItem> next,
  ) {
    return base.compose(next);
  }
}
