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
      await _persist(entity);
      _store.upsert<T>(_descriptor, entity);
    } on Object catch (error, stackTrace) {
      await _restoreRow(key, previous);
      return Result<T, AppFailure>.err(
        AppFailure.storage(
          message:
              'upsert failed: ${AppFailure.from(error, stackTrace).message}',
          code: 'store.upsert.unsupported',
        ),
      );
    }
    _notify();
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
      await _persist(next);
    } on Object catch (error, stackTrace) {
      // The store is already patched: put the previous entity back so memory
      // and disk agree on the error path.
      if (previous != null) {
        _restoreStore(previous);
      }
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
    final String keyDigest;
    try {
      keyDigest = zfaPrincipalKeyDigest(_descriptor, key);
    } on Object catch (error, stackTrace) {
      return Result<T?, AppFailure>.err(
        _casFailure(
          'compareAndSet failed',
          error,
          stackTrace,
          code: 'store.cas.unsupported',
        ),
      );
    }

    final ({String wire, Map<String, Object?> row})? observed;
    try {
      observed = await _rows.observe(_descriptor.typeName, key);
    } on Object catch (error, stackTrace) {
      return Result<T?, AppFailure>.err(
        _casFailure(
          'compareAndSet failed',
          error,
          stackTrace,
          code: 'store.cas.unsupported',
        ),
      );
    }

    final T? current;
    if (observed == null) {
      current = null;
    } else {
      final decoded = _store.decode<T>(
        _descriptor,
        observed.row,
        mode: ZorphyWireMode.strict,
      );
      switch (decoded) {
        case Ok(:final value):
          current = value;
        case Err(:final failure):
          return Result<T?, AppFailure>.err(failure);
      }
    }

    final T replacement;
    try {
      if (!predicate(current)) {
        // A refusal proves the hot view may be wrong: when the durable row
        // disagrees with it, reconcile before answering so a later read does
        // not keep the stale value.
        if (observed != null && _store.read<T>(_descriptor, key) != current) {
          await _refreshFromRows(key);
        }
        return Result<T?, AppFailure>.ok(null);
      }
      replacement = next(current);
      if (keyDigest !=
          zfaPrincipalKeyDigest(
            _descriptor,
            _descriptor.zfaPrincipalKeyOf(replacement),
          )) {
        return Result<T?, AppFailure>.err(
          AppFailure.storage(
            message:
                'compareAndSet under "$key" built a '
                '${_descriptor.typeName} keyed elsewhere',
            code: 'store.cas.key',
          ),
        );
      }
    } on Object catch (error, stackTrace) {
      return Result<T?, AppFailure>.err(
        _casFailure(
          'compareAndSet failed',
          error,
          stackTrace,
          code: 'store.cas.invalid',
        ),
      );
    }

    final bool written;
    try {
      written = await _rows.putIfUnchanged(
        _descriptor.typeName,
        key,
        observed?.wire,
        _descriptor.toWire(replacement),
      );
    } on Object catch (error, stackTrace) {
      return Result<T?, AppFailure>.err(
        _casFailure(
          'compareAndSet failed',
          error,
          stackTrace,
          code: 'store.cas.unsupported',
        ),
      );
    }
    if (!written) {
      // Lost the race: the winner's row is the truth now, so the hot view is
      // refreshed from it before answering the refusal.
      await _refreshFromRows(key);
      return Result<T?, AppFailure>.ok(null);
    }
    _store.upsert<T>(_descriptor, replacement);
    _notify();
    return Result<T?, AppFailure>.ok(replacement);
  }

  @override
  Future<Result<bool, AppFailure>> delete(Object key) async {
    final previous = _store.read<T>(_descriptor, key);
    try {
      // Erase first: a failed row delete must leave the hot store untouched.
      await _rows.erase(_descriptor.typeName, key);
      final removed = _store.delete<T>(_descriptor, key);
      _notify();
      return Result<bool, AppFailure>.ok(removed);
    } on Object catch (error, stackTrace) {
      // The row may already be gone when the store refused the removal: put
      // the previous entity back so memory and disk agree on the error path.
      if (previous != null) {
        await _restoreRow(key, previous);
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
          await _rows.transaction(() => _flush(value));
        } on Object catch (error, stackTrace) {
          // The rows rolled back; mirror that rollback in the hot store so
          // memory and disk agree on the error path.
          await _resync(value.entries.map((entry) => entry.typeName));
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
    late final StreamController<List<T>> controller;
    ZfaWatch<List<T>>? watch;
    void Function()? stop;
    Timer? timer;
    List<T>? last;
    var pending = false;

    void emit() {
      timer = null;
      if (controller.isClosed) return;
      if (controller.isPaused) {
        pending = true;
        return;
      }
      pending = false;
      final next = watch!.value;
      final previous = last;
      if (previous != null && _sameEntities(previous, next)) return;
      last = next;
      controller.add(next);
    }

    void schedule() {
      timer?.cancel();
      if (debounce == Duration.zero) {
        emit();
        return;
      }
      timer = Timer(debounce, emit);
    }

    void detach() {
      timer?.cancel();
      timer = null;
      stop?.call();
      stop = null;
      watch?.dispose();
      watch = null;
    }

    controller = StreamController<List<T>>(
      onListen: () {
        if (_disposed) {
          unawaited(controller.close());
          return;
        }
        watch = _store.watchQuery(query);
        stop = _store.onChange(schedule);
        emit();
      },
      onResume: () {
        if (pending) emit();
      },
      onCancel: () {
        _queryWatches.remove(controller);
        detach();
      },
    );
    _queryWatches.add(controller);
    return controller.stream;
  }

  bool _sameEntities(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (var index = 0; index < a.length; index++) {
      if (a[index] != b[index]) return false;
    }
    return true;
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

  /// Puts the row for [key] back to [previous] (or removes it when there was
  /// none), so a store write that failed after its row landed leaves disk at
  /// the state memory holds.
  Future<void> _restoreRow(Object key, T? previous) async {
    try {
      if (previous == null) {
        await _rows.erase(_descriptor.typeName, key);
      } else {
        await _rows.put(
          _descriptor.typeName,
          key,
          _descriptor.toWire(previous),
        );
      }
    } on Object {
      // Best effort: the caller still sees the original failure.
    }
  }

  /// Puts [entity] back in the hot store after a failed persist.
  void _restoreStore(T entity) {
    try {
      _store.upsert<T>(_descriptor, entity);
    } on Object {
      // Best effort: the caller still sees the original failure.
    }
  }

  /// Replaces the store's view of each of [typeNames] with what the rows
  /// driver holds, after a failed flush left the in-memory batch applied.
  Future<void> _resync(Iterable<String> typeNames) async {
    try {
      for (final typeName in typeNames.toSet()) {
        final descriptor = _store.registry.require(typeName);
        final rows = await _rows.rows(typeName);
        for (final stale in _store.readAll<ZorphyEntityBase>(descriptor)) {
          _store.delete<ZorphyEntityBase>(
            descriptor,
            descriptor.zfaPrincipalKeyOf(stale),
          );
        }
        for (final raw in rows) {
          final decoded = _store.decode<ZorphyEntityBase>(
            descriptor,
            raw,
            mode: ZorphyWireMode.strict,
          );
          if (decoded case Ok(:final value)) {
            _store.upsert<ZorphyEntityBase>(descriptor, value);
          }
        }
      }
    } on Object {
      // Best effort: the caller still sees the flush failure.
    }
  }

  /// Re-reads the row under [key] from the rows driver into the hot store
  /// after a lost compare-and-set race, so the loser's later reads see what
  /// the winner wrote instead of its own stale observation.
  Future<void> _refreshFromRows(Object key) async {
    try {
      final observed = await _rows.observe(_descriptor.typeName, key);
      if (observed == null) {
        _store.delete<T>(_descriptor, key);
        return;
      }
      final decoded = _store.decode<T>(
        _descriptor,
        observed.row,
        mode: ZorphyWireMode.strict,
      );
      if (decoded case Ok(:final value)) {
        _store.upsert<T>(_descriptor, value);
      }
    } on Object {
      // Best effort: the lost race already answers Ok(null).
    }
  }

  AppFailure _casFailure(
    String operation,
    Object error,
    StackTrace stackTrace, {
    required String code,
  }) => AppFailure.storage(
    message: '$operation: ${AppFailure.from(error, stackTrace).message}',
    code: code,
  );
}
