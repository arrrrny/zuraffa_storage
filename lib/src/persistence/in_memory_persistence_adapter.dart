/// In-memory [ZfaPersistenceAdapter] with injected clock, per-type TTL and
/// retention, and deterministic fault injection (v8, STO-V8-000).
///
/// The in-memory backend is the deterministic test double for the persistence
/// boundary: it implements the full [ZfaPersistenceAdapter] contract plus the
/// freshness surface ([readRaw] / [readAllRaw]) over a plain `Map`, so a test
/// can exercise TTL expiry, retention purge, seller-scoped round-trips and
/// crash safety with an injected clock and a [WriteFaultInjector] — no disk, no
/// sleeps, no wall-clock dependence.
///
/// Records are indexed per entity [Type] by the principal id read from the
/// [idField] of the stored wire map (default `'id'`). This is the same field
/// `ZfaPersistenceAdapter.persistEntity` populates from the registered
/// descriptor, so both `persist` and `persistEntity` index identically.
library;

import 'dart:collection';

import 'package:zuraffa/zuraffa.dart';

import 'fault_injection.dart';
import 'stored_document.dart';
import 'zfa_freshness_adapter.dart';
import 'zfa_persistence_policy.dart';

/// An in-memory persistence backend.
class InMemoryZfaPersistenceAdapter extends ZfaFreshnessAdapter {
  /// Creates an empty in-memory backend.
  ///
  /// [policy] carries the injected clock, per-type TTL/retention and any armed
  /// [WriteFaultInjector]; it defaults to a wall-clock policy with no expiry.
  /// [idField] names the wire field the principal id is read from (default
  /// `'id'`).
  InMemoryZfaPersistenceAdapter({
    ZfaPersistencePolicy? policy,
    this.idField = 'id',
  }) : _policy = policy ?? ZfaPersistencePolicy();

  final ZfaPersistencePolicy _policy;

  /// The wire field the principal id is read from.
  final String idField;

  final Map<Type, HashMap<String, _Entry>> _data =
      <Type, HashMap<String, _Entry>>{};

  HashMap<String, _Entry> _bucket(Type type) =>
      _data.putIfAbsent(type, () => HashMap<String, _Entry>());

  @override
  Future<void> persist(Type entityType, Map<String, Object?> document) async {
    final fault = _policy.fault;
    fault?.beforeWrite(entityType);
    final id = _idOf(document);
    final storedAt = _policy.now();
    _bucket(entityType)[id] = _Entry(
      wire: _deepCopy(document),
      storedAt: storedAt,
    );
    fault?.afterCommit(entityType);
  }

  @override
  Future<Map<String, Object?>?> load(Type entityType, String id) async {
    _purgeExpired(entityType);
    final entry = _bucket(entityType)[id];
    if (entry == null) return null;
    if (_isPastTtl(entityType, entry)) return null;
    return _deepCopy(entry.wire);
  }

  @override
  Future<List<Map<String, Object?>>> loadAll(Type entityType) async {
    _purgeExpired(entityType);
    final result = <Map<String, Object?>>[];
    for (final entry in _bucket(entityType).values) {
      if (_isPastTtl(entityType, entry)) continue;
      result.add(_deepCopy(entry.wire));
    }
    return result;
  }

  @override
  Future<void> remove(Type entityType, String id) async {
    _bucket(entityType).remove(id);
  }

  @override
  Future<void> clear(Type entityType) async {
    _bucket(entityType).clear();
  }

  @override
  StoredDocument? readRaw(Type entityType, String id) {
    _purgeExpired(entityType);
    final entry = _bucket(entityType)[id];
    if (entry == null) return null;
    return StoredDocument(
      id: id,
      wire: _deepCopy(entry.wire),
      storedAt: entry.storedAt,
    );
  }

  @override
  Iterable<StoredDocument> readAllRaw(Type entityType) {
    _purgeExpired(entityType);
    final result = <StoredDocument>[];
    _bucket(entityType).forEach((id, entry) {
      result.add(
        StoredDocument(
          id: id,
          wire: _deepCopy(entry.wire),
          storedAt: entry.storedAt,
        ),
      );
    });
    return result;
  }

  String _idOf(Map<String, Object?> document) {
    final id = document[idField];
    if (id is! String) {
      throw ArgumentError.value(
        idField,
        'idField',
        'stored document has no String principal id under "$idField"',
      );
    }
    return id;
  }

  bool _isPastTtl(Type type, _Entry entry) {
    final ttl = _policy.ttl(type);
    if (ttl == null) return false;
    final age = _policy.now().difference(entry.storedAt);
    return age > ttl;
  }

  /// Drops every record past its retention horizon — the purge that makes a
  /// retention expiry indistinguishable from an absent document.
  void _purgeExpired(Type type) {
    final retention = _policy.retention(type);
    if (retention == null) return;
    final bucket = _data[type];
    if (bucket == null) return;
    final now = _policy.now();
    bucket.removeWhere(
      (_, entry) => now.difference(entry.storedAt) > retention,
    );
  }

  static Map<String, Object?> _deepCopy(Map<String, Object?> source) =>
      <String, Object?>{for (final e in source.entries) e.key: _clone(e.value)};

  static Object? _clone(Object? value) {
    if (value is Map<String, Object?>) return _deepCopy(value);
    if (value is Map) return Map<String, Object?>.from(value);
    if (value is List) {
      // Deep-clone each element — wrapping alone leaves nested maps aliased to
      // the stored record, breaking the adapter's isolation guarantee.
      return List<Object?>.unmodifiable(value.map(_clone));
    }
    return value;
  }
}

/// One in-memory record: the wire map plus the instant it was stored.
final class _Entry {
  _Entry({required this.wire, required this.storedAt});

  final Map<String, Object?> wire;
  final DateTime storedAt;
}
