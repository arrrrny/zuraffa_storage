// Ported from package:zuraffa 8.0.0-dev.36
// (lib/src/persistence/sqlite_store_datasource.dart) into zuraffa_sqlite,
// the native SQLite companion of zuraffa_core (issue #8).

import 'dart:async';

import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

import 'sqlite_store_rows.dart';

part 'sqlite_store_adapter/internals.dart';

/// Persistent SQLite [ZfaStoreAdapter] over one entity type.
///
/// The store keeps the hot in-memory view; every mutation is also committed
/// to the SQLite rows driver, so [load] rehydrates the store from disk after
/// a restart.
final class SqliteStoreAdapter<T extends ZorphyEntityBase>
    implements ZfaStoreAdapter<T> {
  factory SqliteStoreAdapter(
    ZfaStore store,
    ZorphyEntityDescriptor<T> descriptor, {
    required SqliteStoreRows rows,
  }) => SqliteStoreAdapter._(store, descriptor, rows);

  SqliteStoreAdapter._(this._store, this._descriptor, this._rows);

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

  /// Decodes a persisted wire row through the schema-migration seam and the strict boundary, optionally off the main isolate.
  ///
  /// [computePool] is the Layer 3 offload hook (zuraffa_core#349): when given, the same pure strict decode runs through [ZfaComputePool.run]; a `null` pool decodes inline, and [InlineComputePool] keeps a proof deterministic.
  @override
  Future<Result<T, AppFailure>> decode(
    Map<String, Object?> raw, {
    ZfaComputePool? computePool,
  }) async {
    final pool = computePool;
    if (pool == null) {
      return _store.decode<T>(_descriptor, raw, mode: ZorphyWireMode.strict);
    }
    final outcome = await pool.run<Map<String, Object?>, Result<T, AppFailure>>(
      raw,
      (wire) =>
          _store.decode<T>(_descriptor, wire, mode: ZorphyWireMode.strict),
    );
    return outcome.fold((decoded) => decoded, Err<T, AppFailure>.new);
  }

  @override
  Future<Result<T, AppFailure>> upsert(T entity) async {
    final key = _descriptor.zfaPrincipalKeyOf(entity);
    final previous = _store.read<T>(_descriptor, key);
    try {
      // Persist first: a failed row write must leave the hot store untouched,
      // or memory would hold an entity the disk never received.
      await _persist(this, entity);
      _store.upsert<T>(_descriptor, entity);
    } on Object catch (error, stackTrace) {
      await _restoreRow(this, key, previous);
      return Result<T, AppFailure>.err(
        AppFailure.storage(
          message:
              'upsert failed: ${AppFailure.from(error, stackTrace).message}',
          code: 'store.upsert.unsupported',
        ),
      );
    }
    _notify(this);
    return Result<T, AppFailure>.ok(entity);
  }

  @override
  Future<Result<T, AppFailure>> patch(Object key, ZorphyPatch<T> patch) async {
    final previous = _store.read<T>(_descriptor, key);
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
      await _persist(this, next);
    } on Object catch (error, stackTrace) {
      // The store is already patched: put the previous entity back so memory
      // and disk agree on the error path.
      if (previous != null) {
        _restoreStore(this, previous);
      }
      return Result<T, AppFailure>.err(
        AppFailure.storage(
          message:
              'patch failed: ${AppFailure.from(error, stackTrace).message}',
          code: 'store.patch.failed',
        ),
      );
    }
    _notify(this);
    return Result<T, AppFailure>.ok(next);
  }

  /// One atomic conditional write over the rows driver.
  ///
  /// The predicate and the next builder are Dart callbacks, so the observed
  /// row is read first, both run against it, and the write is then guarded by
  /// that exact observation: [SqliteStoreRows.putIfUnchanged] performs the
  /// check and the write as ONE SQL statement. A racing writer (another
  /// isolate or process) that changed the row in between makes the guarded
  /// statement match nothing, so it writes nothing and this answers [Ok] with
  /// `null` exactly like a refusal.
  @override
  Future<Result<T?, AppFailure>> compareAndSet(
    Object key,
    bool Function(T? current) predicate,
    T Function(T? current) next,
  ) async {
    return _compareAndSetImpl(this, key, predicate, next);
  }

  @override
  Future<Result<bool, AppFailure>> delete(Object key) async {
    final previous = _store.read<T>(_descriptor, key);
    try {
      // Erase first: a failed row delete must leave the hot store untouched.
      await _rows.erase(_descriptor.typeName, key);
      final removed = _store.delete<T>(_descriptor, key);
      _notify(this);
      return Result<bool, AppFailure>.ok(removed);
    } on Object catch (error, stackTrace) {
      // The row may already be gone when the store refused the removal: put
      // the previous entity back so memory and disk agree on the error path.
      if (previous != null) {
        await _restoreRow(this, key, previous);
      }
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
          // One transaction: a partial flush never reaches the disk.
          await _rows.transaction(() => _flush(this, value));
        } on Object catch (error, stackTrace) {
          // The rows rolled back; mirror that rollback in the hot store so
          // memory and disk agree on the error path.
          await _resync(this, value.entries.map((entry) => entry.typeName));
          return Result<ZfaStoreMutation, AppFailure>.err(
            AppFailure.storage(
              message:
                  'batch failed: ${AppFailure.from(error, stackTrace).message}',
              code: 'store.batch.failed',
            ),
          );
        }
        _notify(this);
        return Result<ZfaStoreMutation, AppFailure>.ok(value);
    }
  }

  /// A typed query over this adapter's entity type. The optional [where] predicate is translated into the store's `ZfaQuery`, so filtering and ordering run through the generated field descriptors.
  @override
  ZfaQuery<T> query({ZorphyFilter<T>? where}) {
    final base = _store.query<T>(_descriptor);
    return where == null ? base : base.where(where);
  }

  /// Emits the matching entities on listen and again after every mutation — the reactive sibling of [query].
  @override
  Stream<List<T>> watch({ZorphyFilter<T>? where}) {
    final controller = StreamController<List<T>>();
    late final StreamSubscription<void> subscription;
    controller.onListen = () {
      subscription = _changes.stream.listen((_) {
        try {
          controller.add(_snapshot(this, where));
        } on Object catch (error, stackTrace) {
          controller.addError(error, stackTrace);
        }
      }, onDone: () => controller.close());
      controller.add(_snapshot(this, where));
    };
    controller.onCancel = () => subscription.cancel();
    return controller.stream;
  }

  /// A backpressured live view of [query]'s window (issue #345).
  ///
  /// [ZfaStore.watchQuery] owns the scoped recomputation; this stream adds the
  /// contract around it: the current window on listen, a single pending
  /// re-evaluation while paused (delivered on resume), [debounce] folding a
  /// burst, and a re-evaluation equal to the last emission dropped. [query]
  /// must be built against this adapter's store. Cancelling the subscription
  /// disposes the underlying watch.
  @override
  Stream<List<T>> watchQuery(
    ZfaQuery<T> query, {
    Duration debounce = Duration.zero,
  }) {
    return _watchQueryImpl(this, query, debounce: debounce);
  }

  /// The live [watchQuery] controllers, closed by [dispose].
  final Set<StreamController<List<T>>> _queryWatches =
      <StreamController<List<T>>>{};

  /// Closes the mutation stream and every live query watch; a disposed adapter serves no watchers.
  @override
  Future<void> dispose() async {
    _disposed = true;
    // Bounded closes: a paused subscription defers its done event forever.
    for (final controller in _queryWatches) {
      unawaited(controller.close());
    }
    _queryWatches.clear();
    await _changes.close();
  }

  bool _disposed = false;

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
    final decoded = await _decodeAll(this, rows);
    if (decoded case Ok(:final value)) {
      for (final stale in _store.readAll<T>(_descriptor)) {
        _store.delete<T>(_descriptor, _descriptor.zfaPrincipalKeyOf(stale));
      }
      for (final entity in value) {
        _store.upsert<T>(_descriptor, entity);
      }
      _notify(this);
    }
    return decoded;
  }
}
