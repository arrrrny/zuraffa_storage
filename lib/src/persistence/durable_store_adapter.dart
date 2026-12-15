/// The typed v8 durable adapter: a `ZfaStoreAdapter<T>` over this package's
/// wire-level backends (v8, STO-V8-000).
///
/// v8's durable boundary is the generic [ZfaStoreAdapter] from
/// `package:zuraffa_core`: one adapter per entity type, resolving keys,
/// patches and codecs through the generated [ZorphyEntityDescriptor]. This
/// class supplies that typed face while the actual bytes live in a
/// [ZfaFreshnessAdapter] (the in-memory or local-file backend), so TTL,
/// retention, schema migrations and deterministic fault injection keep
/// applying to persisted documents.
///
/// The adapter is a DESCRIPTOR, not a service locator: it is constructed with
/// its descriptor and backend, registered on a bootstrap builder by
/// `StorageModule.configure`, and owns exactly one entity type.
library;

import 'dart:async';

import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

import 'stored_document.dart';
import 'zfa_freshness_adapter.dart';
import 'zfa_persistence_policy.dart';

/// The retained-read face the freshness layer needs from a durable adapter.
abstract interface class RetainedReader<T extends ZorphyEntityBase> {
  /// The entity descriptor retained documents decode through.
  ZorphyEntityDescriptor<T> get descriptor;

  /// The retained record for [id], ignoring TTL but respecting retention.
  StoredDocument? readRetained(String id);

  /// Every retained record, ignoring TTL but respecting retention.
  Iterable<StoredDocument> readAllRetained();

  /// Writes [entity] through the durable backend.
  Future<void> persistEntity(T entity);
}

/// A [ZfaStoreAdapter] over a [ZfaFreshnessAdapter] backend for one entity
/// type [T].
///
/// Writes go to both the normalized [ZfaStore] mirror (so [query] / [watch]
/// see them at once) and the durable backend; [load] rehydrates the mirror
/// from the backend, applying TTL and retention as it goes.
final class DurableDocumentAdapter<T extends ZorphyEntityBase>
    implements ZfaStoreAdapter<T>, RetainedReader<T> {
  /// Creates the adapter for [descriptor] over [backend].
  ///
  /// [policy] carries the injected clock and the per-type TTL / retention the
  /// backend applies; [store] optionally shares a host-owned mirror, and a
  /// private one is minted otherwise.
  DurableDocumentAdapter({
    required ZorphyEntityDescriptor<T> descriptor,
    required ZfaFreshnessAdapter backend,
    ZfaPersistencePolicy? policy,
    ZfaStore? store,
  }) : _descriptor = descriptor,
       // ignore: prefer_initializing_formals -- a named parameter cannot be private.
       _backend = backend,
       _policy = policy ?? ZfaPersistencePolicy(),
       _store =
           store ?? ZfaStore(registry: ZfaTypeRegistry()..register(descriptor));

  final ZorphyEntityDescriptor<T> _descriptor;
  final ZfaFreshnessAdapter _backend;
  final ZfaPersistencePolicy _policy;
  final ZfaStore _store;
  final StreamController<Object?> _changes =
      StreamController<Object?>.broadcast(sync: true);

  @override
  ZorphyEntityDescriptor<T> get descriptor => _descriptor;

  /// The normalized mirror the typed reads run against.
  ZfaStore get store => _store;

  /// The durable backend the documents live in.
  ZfaFreshnessAdapter get backend => _backend;

  /// The principal-id string a [key] is stored under.
  ///
  /// A string key is used verbatim; any other key shape is stored as its
  /// canonical text form.
  String _idOfKey(Object key) => key is String ? key : key.toString();

  bool _isPastTtl(DateTime storedAt) {
    final ttl = _policy.ttl(T);
    if (ttl == null) return false;
    return _policy.now().difference(storedAt) > ttl;
  }

  @override
  Future<Result<T?, AppFailure>> read(Object key) async {
    try {
      final retained = _backend.readRaw(T, _idOfKey(key));
      if (retained == null) {
        _store.delete<T>(_descriptor, key);
        return Ok<T?, AppFailure>(null);
      }
      if (_isPastTtl(retained.storedAt)) {
        return Ok<T?, AppFailure>(null);
      }
      // Decode the durable record, not the mirror: the mirror is only
      // hydrated by load/upsert/persistEntity/patch/batch, so a fresh adapter
      // over an existing backend would answer null for a durable record.
      switch (_store.decode<T>(_descriptor, retained.wire)) {
        case Ok(:final value):
          return Ok<T?, AppFailure>(value);
        case Err(:final failure):
          return Result<T?, AppFailure>.err(failure);
      }
    } on Object catch (error, stackTrace) {
      return Result<T?, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
  }

  @override
  Future<Result<List<T>, AppFailure>> readAll() async {
    try {
      final all = <T>[];
      for (final retained in _backend.readAllRaw(T)) {
        if (_isPastTtl(retained.storedAt)) continue;
        final decoded = _store.decode<T>(_descriptor, retained.wire);
        switch (decoded) {
          case Ok(:final value):
            all.add(value);
          case Err(:final failure):
            return Result<List<T>, AppFailure>.err(failure);
        }
      }
      return Ok<List<T>, AppFailure>(List<T>.unmodifiable(all));
    } on Object catch (error, stackTrace) {
      return Result<List<T>, AppFailure>.err(
        AppFailure.from(error, stackTrace),
      );
    }
  }

  @override
  Future<Result<T, AppFailure>> decode(Map<String, Object?> raw) async {
    return _store.decode<T>(_descriptor, raw, mode: ZorphyWireMode.strict);
  }

  @override
  Future<Result<T, AppFailure>> upsert(T entity) async {
    try {
      await persistEntity(entity);
      return Ok<T, AppFailure>(entity);
    } on Object catch (error, stackTrace) {
      return Result<T, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
  }

  @override
  Future<Result<T, AppFailure>> patch(Object key, ZorphyPatch<T> patch) async {
    try {
      final previous = _store.read<T>(_descriptor, key);
      final next = _store.patch<T>(_descriptor, key, patch);
      if (next == null) {
        return Result<T, AppFailure>.err(
          AppFailure.notFound(
            message: 'No ${_descriptor.typeName} is stored under "$key"',
            code: 'store.missing',
          ),
        );
      }
      try {
        await _backend.persist(T, _descriptor.toWire(next));
      } on Object {
        // The durable write did not land: drop the mirror's copy of the patch
        // so memory never runs ahead of disk.
        if (previous == null) {
          _store.delete<T>(_descriptor, key);
        } else {
          _store.upsert<T>(_descriptor, previous);
        }
        rethrow;
      }
      _notify();
      return Ok<T, AppFailure>(next);
    } on Object catch (error, stackTrace) {
      return Result<T, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
  }

  @override
  Future<Result<bool, AppFailure>> delete(Object key) async {
    try {
      await _backend.remove(T, _idOfKey(key));
      final removed = _store.delete<T>(_descriptor, key);
      _notify();
      return Ok<bool, AppFailure>(removed);
    } on Object catch (error, stackTrace) {
      return Result<bool, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
  }

  @override
  Future<Result<ZfaStoreMutation, AppFailure>> batch(
    void Function(ZfaStoreBatch batch) mutations,
  ) async {
    // Snapshot every key the batch may touch before it applies, so a failed
    // durable write can restore the mirror instead of leaving memory ahead of
    // disk.
    final previous = <Object, T>{};
    final Result<ZfaStoreMutation, AppFailure> applied;
    try {
      for (final entity in _store.readAll<T>(_descriptor)) {
        previous[_descriptor.zfaPrincipalKeyOf(entity)] = entity;
      }
      applied = _store.batchResult(mutations);
    } on Object catch (error, stackTrace) {
      return Result<ZfaStoreMutation, AppFailure>.err(
        AppFailure.from(error, stackTrace),
      );
    }
    switch (applied) {
      case Err(:final failure):
        return Result<ZfaStoreMutation, AppFailure>.err(failure);
      case Ok(:final value):
        final persisted = <Object>[];
        try {
          for (final entry in value.entries) {
            if (entry.kind == ZfaStoreMutationKind.delete) {
              await _backend.remove(T, _idOfKey(entry.key));
              persisted.add(entry.key);
              continue;
            }
            final entity = entry.entity;
            if (entity == null) continue;
            await _backend.persist(T, _descriptor.toWire(entity as T));
            persisted.add(entry.key);
          }
          _notify();
          return Ok<ZfaStoreMutation, AppFailure>(value);
        } on Object catch (error, stackTrace) {
          // Undo the durable writes that already landed, newest first.
          for (final key in persisted.reversed) {
            final before = previous[key];
            try {
              if (before == null) {
                await _backend.remove(T, _idOfKey(key));
              } else {
                await _backend.persist(T, _descriptor.toWire(before));
              }
            } on Object {
              // Best effort: the original failure is the one reported.
            }
          }
          // Restore the mirror to its pre-batch state.
          for (final entry in value.entries) {
            final before = previous[entry.key];
            if (before == null) {
              _store.delete<T>(_descriptor, entry.key);
            } else {
              _store.upsert<T>(_descriptor, before);
            }
          }
          return Result<ZfaStoreMutation, AppFailure>.err(
            AppFailure.from(error, stackTrace),
          );
        }
    }
  }

  @override
  ZfaQuery<T> query({ZorphyFilter<T>? where}) {
    final base = _store.query<T>(_descriptor);
    return where == null ? base : base.where(where);
  }

  List<T> _snapshot(ZorphyFilter<T>? where) => query(where: where).all();

  @override
  Stream<List<T>> watch({ZorphyFilter<T>? where}) {
    final controller = StreamController<List<T>>();
    late final StreamSubscription<void> subscription;
    controller.onListen = () {
      subscription = _changes.stream.listen((_) {
        try {
          controller.add(_snapshot(where));
        } on Object catch (error, stackTrace) {
          controller.addError(error, stackTrace);
        }
      }, onDone: () => controller.close());
      controller.add(_snapshot(where));
    };
    controller.onCancel = () => subscription.cancel();
    return controller.stream;
  }

  @override
  Future<Result<List<T>, AppFailure>> load() async {
    try {
      final rows = _backend.readAllRaw(T).toList();
      final decoded = <T>[];
      for (final retained in rows) {
        // TTL is the adapter's filter, not the backend's: readAllRaw ignores
        // it, and load() is documented as the async face of readAll().
        if (_isPastTtl(retained.storedAt)) continue;
        final result = _store.decode<T>(
          _descriptor,
          retained.wire,
          mode: ZorphyWireMode.strict,
        );
        switch (result) {
          case Ok(:final value):
            decoded.add(value);
          case Err(:final failure):
            return Result<List<T>, AppFailure>.err(failure);
        }
      }
      for (final stale in _store.readAll<T>(_descriptor)) {
        _store.delete<T>(_descriptor, _descriptor.zfaPrincipalKeyOf(stale));
      }
      for (final entity in decoded) {
        _store.upsert<T>(_descriptor, entity);
      }
      _notify();
      return Ok<List<T>, AppFailure>(List<T>.unmodifiable(decoded));
    } on Object catch (error, stackTrace) {
      return Result<List<T>, AppFailure>.err(
        AppFailure.from(error, stackTrace),
      );
    }
  }

  @override
  StoredDocument? readRetained(String id) => _backend.readRaw(T, id);

  @override
  Iterable<StoredDocument> readAllRetained() => _backend.readAllRaw(T);

  @override
  Future<void> persistEntity(T entity) async {
    await _backend.persist(T, _descriptor.toWire(entity));
    _store.upsert<T>(_descriptor, entity);
    _notify();
  }

  bool _disposed = false;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _changes.close();
    _store.dispose();
  }

  void _notify() {
    if (_changes.isClosed) return;
    _changes.add(null);
  }
}
