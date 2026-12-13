// Ported from package:zuraffa 8.0.0-dev.36
// (lib/src/persistence/sqlite_store_datasource.dart) into zuraffa_sqlite,
// the native SQLite companion of zuraffa_core (issue #8).

import 'dart:async';

import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

import 'sqlite_store_rows.dart';

/// Persistent SQLite [ZfaStoreAdapter] over one entity type.
///
/// The store keeps the hot in-memory view; every mutation is also committed
/// to the SQLite rows driver, so [load] rehydrates the store from disk after
/// a restart.
final class SqliteStoreAdapter<T extends ZorphyEntityBase>
    implements ZfaStoreAdapter<T> {
  SqliteStoreAdapter(
    ZfaStore store,
    ZorphyEntityDescriptor<T> descriptor, {
    required SqliteStoreRows rows,
  }) : _store = store,
       _descriptor = descriptor,
       // ignore: prefer_initializing_formals -- a named parameter cannot be private.
       _rows = rows;

  final ZfaStore _store;

  final ZorphyEntityDescriptor<T> _descriptor;

  final SqliteStoreRows _rows;

  final StreamController<Object?> _changes =
      StreamController<Object?>.broadcast(sync: true);

  @override
  ZorphyEntityDescriptor<T> get descriptor {
    return _descriptor;
  }

  @override
  Future<Result<T?, AppFailure>> read(Object key) async {
    return Result<T?, AppFailure>.ok(_store.read<T>(_descriptor, key));
  }

  @override
  Future<Result<List<T>, AppFailure>> readAll() async {
    return Result<List<T>, AppFailure>.ok(
      List<T>.unmodifiable(_store.readAll<T>(_descriptor)),
    );
  }

  /// Decodes a persisted wire row through the schema-migration seam and the strict boundary: a key the entity does not declare is a boundary violation, not an ignored extra.
  @override
  Future<Result<T, AppFailure>> decode(Map<String, Object?> raw) async {
    return _store.decode<T>(_descriptor, raw, mode: ZorphyWireMode.strict);
  }

  @override
  Future<Result<T, AppFailure>> upsert(T entity) async {
    try {
      _store.upsert<T>(_descriptor, entity);
      await _persist(entity);
      _notify();
      return Result<T, AppFailure>.ok(entity);
    } on Object catch (error, stackTrace) {
      return Result<T, AppFailure>.err(
        AppFailure.storage(
          message:
              'upsert failed: ${AppFailure.from(error, stackTrace).message}',
          code: 'store.upsert.unsupported',
        ),
      );
    }
  }

  @override
  Future<Result<T, AppFailure>> patch(Object key, ZorphyPatch<T> patch) async {
    final T? next;
    try {
      next = _store.patch<T>(_descriptor, key, patch);
    } on Object catch (error, stackTrace) {
      return Result<T, AppFailure>.err(
        AppFailure.storage(
          message:
              'patch failed: ${AppFailure.from(error, stackTrace).message}',
          code: 'store.patch.invalid',
        ),
      );
    }
    if (next == null) {
      return Result<T, AppFailure>.err(
        AppFailure.notFound(
          message: 'No ${_descriptor.typeName} is stored under "$key"',
          code: 'store.missing',
        ),
      );
    }
    try {
      await _persist(next);
    } on Object catch (error, stackTrace) {
      return Result<T, AppFailure>.err(
        AppFailure.storage(
          message:
              'patch failed: ${AppFailure.from(error, stackTrace).message}',
          code: 'store.patch.failed',
        ),
      );
    }
    _notify();
    return Result<T, AppFailure>.ok(next);
  }

  @override
  Future<Result<bool, AppFailure>> delete(Object key) async {
    try {
      final removed = _store.delete<T>(_descriptor, key);
      await _rows.erase(_descriptor.typeName, key);
      _notify();
      return Result<bool, AppFailure>.ok(removed);
    } on Object catch (error, stackTrace) {
      return Result<bool, AppFailure>.err(
        AppFailure.storage(
          message:
              'delete failed: ${AppFailure.from(error, stackTrace).message}',
          code: 'store.delete.failed',
        ),
      );
    }
  }

  /// Applies [mutations] as one store change, then persists exactly the writes the commit reports.
  @override
  Future<Result<ZfaStoreMutation, AppFailure>> batch(
    void Function(ZfaStoreBatch batch) mutations,
  ) async {
    final Result<ZfaStoreMutation, AppFailure> applied;
    try {
      applied = _store.batchResult(mutations);
    } on Object catch (error, stackTrace) {
      return Result<ZfaStoreMutation, AppFailure>.err(
        AppFailure.storage(
          message:
              'batch failed: ${AppFailure.from(error, stackTrace).message}',
          code: 'store.batch.failed',
        ),
      );
    }
    switch (applied) {
      case Err(:final failure):
        return Result<ZfaStoreMutation, AppFailure>.err(failure);
      case Ok(:final value):
        try {
          await _flush(value);
        } on Object catch (error, stackTrace) {
          return Result<ZfaStoreMutation, AppFailure>.err(
            AppFailure.storage(
              message:
                  'batch failed: ${AppFailure.from(error, stackTrace).message}',
              code: 'store.batch.failed',
            ),
          );
        }
        _notify();
        return Result<ZfaStoreMutation, AppFailure>.ok(value);
    }
  }

  /// A typed query over this adapter's entity type. The optional [where] predicate is translated into the store's `ZfaQuery`, so filtering and ordering run through the generated field descriptors.
  @override
  ZfaQuery<T> query({ZorphyFilter<T>? where}) {
    final base = _store.query<T>(_descriptor);
    return where == null ? base : base.where(where);
  }

  List<T> _snapshot(ZorphyFilter<T>? where) {
    return query(where: where).all();
  }

  /// Emits the matching entities on listen and again after every mutation — the reactive sibling of [query].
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

  /// Closes the mutation stream; a disposed adapter serves no watchers.
  @override
  Future<void> dispose() {
    return _changes.close();
  }

  void _notify() {
    if (_changes.isClosed) return;
    _changes.add(null);
  }

  /// Hydrates every row the backing driver persisted for this entity type, each one decoded through the schema-migration and strict boundary seam, and mirrors the decoded rows into the store so [query] and [watch] agree with what was loaded.
  @override
  Future<Result<List<T>, AppFailure>> load() async {
    final List<Map<String, Object?>> rows;
    try {
      rows = await _rows.rows(_descriptor.typeName);
    } on Object catch (error, stackTrace) {
      return Result<List<T>, AppFailure>.err(
        AppFailure.storage(
          message: 'load failed: ${AppFailure.from(error, stackTrace).message}',
          code: 'store.load.failed',
        ),
      );
    }
    final decoded = await _decodeAll(rows);
    if (decoded case Ok(:final value)) {
      for (final stale in _store.readAll<T>(_descriptor)) {
        _store.delete<T>(_descriptor, _descriptor.zfaPrincipalKeyOf(stale));
      }
      for (final entity in value) {
        _store.upsert<T>(_descriptor, entity);
      }
      _notify();
    }
    return decoded;
  }

  Future<Result<List<T>, AppFailure>> _decodeAll(
    List<Map<String, Object?>> rows,
  ) async {
    final decoded = <T>[];
    for (final raw in rows) {
      final result = _store.decode<T>(
        _descriptor,
        raw,
        mode: ZorphyWireMode.strict,
      );
      switch (result) {
        case Ok(:final value):
          decoded.add(value);
        case Err(:final failure):
          return Result<List<T>, AppFailure>.err(failure);
      }
    }
    return Result<List<T>, AppFailure>.ok(List<T>.unmodifiable(decoded));
  }

  /// Persists [entity] through the mechanism's rows driver.
  Future<void> _persist(T entity) async {
    await _rows.put(
      _descriptor.typeName,
      _descriptor.zfaPrincipalKeyOf(entity),
      _descriptor.toWire(entity),
    );
  }

  /// Persists every write [mutation] applied, in staged order.
  Future<void> _flush(ZfaStoreMutation mutation) async {
    for (final entry in mutation.entries) {
      if (entry.kind == ZfaStoreMutationKind.delete) {
        await _rows.erase(entry.typeName, entry.key);
        continue;
      }
      final entity = entry.entity;
      if (entity == null) continue;
      await _rows.put(
        entry.typeName,
        entry.key,
        _store.registry.require(entry.typeName).toWire(entity),
      );
    }
  }
}
