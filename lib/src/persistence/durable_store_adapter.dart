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
abstract interface class RetainedReader<T extends ZorphyEntityBase<Object>> {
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
final class DurableDocumentAdapter<T extends ZorphyEntityBase<Object>>
    implements ZfaStoreAdapter<T>, RetainedReader<T> {
  /// Creates the adapter for [descriptor] over [backend].
  ///
  /// [policy] carries the injected clock and the per-type TTL / retention the
  /// backend applies; [store] optionally shares a host-owned mirror, and a
  /// private one is minted otherwise.
  factory DurableDocumentAdapter({
    required ZorphyEntityDescriptor<T> descriptor,
    required ZfaFreshnessAdapter backend,
    ZfaPersistencePolicy? policy,
    ZfaStore? store,
  }) => DurableDocumentAdapter._(
    descriptor,
    backend,
    policy ?? ZfaPersistencePolicy(),
    store ?? ZfaStore(registry: ZfaTypeRegistry()..register(descriptor)),
  );

  DurableDocumentAdapter._(
    this._descriptor,
    this._backend,
    this._policy,
    this._store,
  );

  final ZorphyEntityDescriptor<T> _descriptor;
  final ZfaFreshnessAdapter _backend;
  final ZfaPersistencePolicy _policy;
  final ZfaStore _store;
  final StreamController<Object?> _changes =
      StreamController<Object?>.broadcast(sync: true);

  /// The tail of the compareAndSet queue: each call starts only after every
  /// earlier one settled, so no two CAS bodies interleave.
  Future<void> _casTail = Future<void>.value();

  /// Runs [action] after the queued compareAndSet before it settled.
  Future<R> _serialized<R>(Future<R> Function() action) {
    final previous = _casTail;
    final next = previous.then((_) => action());
    _casTail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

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

  /// Decodes a persisted wire row, optionally off the main isolate.
  ///
  /// [computePool] is the Layer 3 offload hook (zuraffa_core#349): when given,
  /// the same pure strict decode runs through [ZfaComputePool.run], so an
  /// isolate-backed provider keeps a large document off the UI isolate. A
  /// `null` pool decodes inline, and [InlineComputePool] keeps a proof
  /// deterministic.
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
    try {
      await persistEntity(entity);
      return Ok<T, AppFailure>(entity);
    } on Object catch (error, stackTrace) {
      return Result<T, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
  }

  /// Re-points the mirror at what the durable backend holds for [key].
  ///
  /// A throwing write does not prove nothing landed: an `afterCommit` fault
  /// throws once the write is durable, and a best-effort undo can itself fail.
  /// The backend is therefore the only trustworthy state after a failure, and
  /// the mirror is reconciled to it instead of to an assumed snapshot.
  void _reconcileMirror(Object key) {
    final retained = _backend.readRaw(T, _idOfKey(key));
    if (retained == null) {
      _store.delete<T>(_descriptor, key);
      return;
    }
    switch (_store.decode<T>(_descriptor, retained.wire)) {
      case Ok(:final value):
        _store.upsert<T>(_descriptor, value);
      case Err():
        // The backend holds a wire the mirror cannot represent: drop the
        // mirror row rather than keep a value disk does not back.
        _store.delete<T>(_descriptor, key);
    }
  }

  @override
  Future<Result<T, AppFailure>> patch(Object key, ZorphyPatch<T> patch) async {
    try {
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
        // Reconcile rather than restore an assumed pre-state: the write may
        // have committed before throwing, so memory must follow disk.
        _reconcileMirror(key);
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

  /// Atomically replaces the entity stored under [key] when [predicate]
  /// accepts the current value.
  ///
  /// The durable backend, not the mirror, is the source of the current value:
  /// a fresh adapter has an empty mirror, so a mirror read would answer `null`
  /// for a record disk holds. Calls on one adapter are serialized, so the
  /// read-check-write of one call has no other compareAndSet interleaved: two
  /// racers through this adapter can never both observe the same current
  /// value and both write. Across adapters or isolates the backend cannot
  /// express a conditional write, so that case is the backend's contract.
  /// [next] must return an entity keyed by [key] (code `store.cas.key`
  /// otherwise), and a throwing [predicate] or [next] answers code
  /// `store.cas.invalid`, matching the core adapters.
  @override
  Future<Result<T?, AppFailure>> compareAndSet(
    Object key,
    bool Function(T? current) predicate,
    T Function(T? current) next,
  ) {
    return _serialized(() => _compareAndSet(key, predicate, next));
  }

  Future<Result<T?, AppFailure>> _compareAndSet(
    Object key,
    bool Function(T? current) predicate,
    T Function(T? current) next,
  ) async {
    final T? current;
    try {
      final retained = _backend.readRaw(T, _idOfKey(key));
      if (retained == null || _isPastTtl(retained.storedAt)) {
        current = null;
      } else {
        switch (_store.decode<T>(_descriptor, retained.wire)) {
          case Ok(:final value):
            current = value;
          case Err(:final failure):
            return Result<T?, AppFailure>.err(failure);
        }
      }
    } on Object catch (error, stackTrace) {
      return Result<T?, AppFailure>.err(AppFailure.from(error, stackTrace));
    }

    final T replacement;
    try {
      if (!predicate(current)) {
        return Ok<T?, AppFailure>(null);
      }
      replacement = next(current);
    } on Object catch (error) {
      return Result<T?, AppFailure>.err(
        AppFailure.storage(
          message: 'compareAndSet failed: $error',
          code: 'store.cas.invalid',
        ),
      );
    }

    if (zfaPrincipalKeyDigest(
          _descriptor,
          _descriptor.zfaPrincipalKeyOf(replacement),
        ) !=
        zfaPrincipalKeyDigest(_descriptor, key)) {
      return Result<T?, AppFailure>.err(
        AppFailure.storage(
          message:
              'compareAndSet under "$key" built a ${_descriptor.typeName} '
              'keyed elsewhere',
          code: 'store.cas.key',
        ),
      );
    }

    try {
      await persistEntity(replacement);
    } on Object catch (error, stackTrace) {
      return Result<T?, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
    return Ok<T?, AppFailure>(replacement);
  }

  @override
  Future<Result<ZfaStoreMutation, AppFailure>> batch(
    void Function(ZfaStoreBatch batch) mutations,
  ) async {
    // Snapshot the DURABLE pre-state before the batch applies. The mirror is
    // not a substitute: a fresh adapter over an existing backend has an empty
    // mirror, so a missing mirror row must never be read as "nothing existed".
    // The snapshot is keyed by the backend's own id, the address the undo uses.
    final durableBefore = <String, Map<String, Object?>>{};
    final Result<ZfaStoreMutation, AppFailure> applied;
    try {
      for (final retained in _backend.readAllRaw(T)) {
        durableBefore[retained.id] = retained.wire;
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
          // Undo the durable writes that already landed, newest first,
          // restoring the pre-batch document (or removing what the batch
          // created). Only a key absent from the BACKEND snapshot is safe to
          // remove: an absent mirror row proves nothing.
          for (final key in persisted.reversed) {
            final id = _idOfKey(key);
            final before = durableBefore[id];
            try {
              if (before == null) {
                await _backend.remove(T, id);
              } else {
                await _backend.persist(T, before);
              }
            } on Object {
              // Best effort: the original failure is the one reported.
            }
          }
          // The undo is best effort and an `afterCommit` fault throws after
          // its write is durable, so reconcile the mirror with the backend
          // instead of restoring an assumed pre-batch state.
          for (final entry in value.entries) {
            _reconcileMirror(entry.key);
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

  /// A backpressured live view of [query]'s window (issue #345).
  ///
  /// The kernel store owns the scoped recomputation: [ZfaStore.watchQuery]
  /// subscribes only to the query's index/type scopes, so a mutation outside
  /// them never re-evaluates the window. On top of it this stream:
  ///
  /// * emits the current window on listen;
  /// * collapses changes while the subscription is paused into one pending
  ///   re-evaluation, delivered on resume;
  /// * folds a burst inside [debounce] into one emission;
  /// * drops a re-evaluation equal to the last emission.
  ///
  /// [query] must be built against this adapter's [store] (as [query] builds
  /// it). Cancelling the subscription disposes the underlying watch.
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

  /// The live [watchQuery] controllers, closed by [dispose]: a listener
  /// awaiting the next window would otherwise wait forever on a store that
  /// is gone.
  final Set<StreamController<List<T>>> _queryWatches =
      <StreamController<List<T>>>{};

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
    // Bounded closes: a paused subscription defers its done event forever, so
    // the closes are not awaited one by one.
    for (final controller in _queryWatches) {
      unawaited(controller.close());
    }
    _queryWatches.clear();
    await _changes.close();
    _store.dispose();
  }

  void _notify() {
    if (_changes.isClosed) return;
    _changes.add(null);
  }
}
