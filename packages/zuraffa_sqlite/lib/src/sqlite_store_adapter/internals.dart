part of '../sqlite_store_adapter.dart';

// Issue #44: top-level extraction of [SqliteStoreAdapter]'s private helpers
// and its two largest cohesive operations so the root class stays under the
// 600-LOC ceiling and each resulting file lands in the 200–500 target. Same
// library, so the adapter's private members stay reachable through the
// instance and the public API is untouched. Call sites pass the adapter as
// the first argument.

List<T> _snapshot<T extends ZorphyEntityBase>(
  SqliteStoreAdapter<T> adapter,
  ZorphyFilter<T>? where,
) => adapter.query(where: where).all();

bool _sameEntities<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var index = 0; index < a.length; index++) {
    if (a[index] != b[index]) return false;
  }
  return true;
}

void _notify<T extends ZorphyEntityBase>(SqliteStoreAdapter<T> adapter) {
  if (adapter._changes.isClosed) return;
  adapter._changes.add(null);
}

Future<Result<List<T>, AppFailure>> _decodeAll<T extends ZorphyEntityBase>(
  SqliteStoreAdapter<T> adapter,
  List<Map<String, Object?>> rows,
) async {
  final decoded = <T>[];
  for (final raw in rows) {
    final result = adapter._store.decode<T>(
      adapter._descriptor,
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

Future<void> _persist<T extends ZorphyEntityBase>(
  SqliteStoreAdapter<T> adapter,
  T entity,
) async {
  await adapter._rows.put(
    adapter._descriptor.typeName,
    adapter._descriptor.zfaPrincipalKeyOf(entity),
    adapter._descriptor.toWire(entity),
  );
}

Future<void> _flush<T extends ZorphyEntityBase>(
  SqliteStoreAdapter<T> adapter,
  ZfaStoreMutation mutation,
) async {
  for (final entry in mutation.entries) {
    if (entry.kind == ZfaStoreMutationKind.delete) {
      await adapter._rows.erase(entry.typeName, entry.key);
      continue;
    }
    final entity = entry.entity;
    if (entity == null) continue;
    await adapter._rows.put(
      entry.typeName,
      entry.key,
      adapter._store.registry.require(entry.typeName).toWire(entity),
    );
  }
}

Future<void> _restoreRow<T extends ZorphyEntityBase>(
  SqliteStoreAdapter<T> adapter,
  Object key,
  T? previous,
) async {
  try {
    if (previous == null) {
      await adapter._rows.erase(adapter._descriptor.typeName, key);
    } else {
      await adapter._rows.put(
        adapter._descriptor.typeName,
        key,
        adapter._descriptor.toWire(previous),
      );
    }
  } on Object {
    // Best effort: the caller still sees the original failure.
  }
}

void _restoreStore<T extends ZorphyEntityBase>(
  SqliteStoreAdapter<T> adapter,
  T entity,
) {
  try {
    adapter._store.upsert<T>(adapter._descriptor, entity);
  } on Object {
    // Best effort: the caller still sees the original failure.
  }
}

Future<void> _resync<T extends ZorphyEntityBase>(
  SqliteStoreAdapter<T> adapter,
  Iterable<String> typeNames,
) async {
  try {
    for (final typeName in typeNames.toSet()) {
      final descriptor = adapter._store.registry.require(typeName);
      final rows = await adapter._rows.rows(typeName);
      for (final stale in adapter._store.readAll<ZorphyEntityBase>(
        descriptor,
      )) {
        adapter._store.delete<ZorphyEntityBase>(
          descriptor,
          descriptor.zfaPrincipalKeyOf(stale),
        );
      }
      for (final raw in rows) {
        final decoded = adapter._store.decode<ZorphyEntityBase>(
          descriptor,
          raw,
          mode: ZorphyWireMode.strict,
        );
        if (decoded case Ok(:final value)) {
          adapter._store.upsert<ZorphyEntityBase>(descriptor, value);
        }
      }
    }
  } on Object {
    // Best effort: the caller still sees the flush failure.
  }
}

Future<void> _refreshFromRows<T extends ZorphyEntityBase>(
  SqliteStoreAdapter<T> adapter,
  Object key,
) async {
  try {
    final observed = await adapter._rows.observe(
      adapter._descriptor.typeName,
      key,
    );
    if (observed == null) {
      adapter._store.delete<T>(adapter._descriptor, key);
      return;
    }
    final decoded = adapter._store.decode<T>(
      adapter._descriptor,
      observed.row,
      mode: ZorphyWireMode.strict,
    );
    if (decoded case Ok(:final value)) {
      adapter._store.upsert<T>(adapter._descriptor, value);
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

/// The compare-and-set operation, extracted so the root class stays within the
/// LOC ceiling. Identical logic to the previous `SqliteStoreAdapter`
/// method; the public entry point delegates here.
Future<Result<T?, AppFailure>> _compareAndSetImpl<T extends ZorphyEntityBase>(
  SqliteStoreAdapter<T> adapter,
  Object key,
  bool Function(T? current) predicate,
  T Function(T? current) next,
) async {
  final String keyDigest;
  try {
    keyDigest = zfaPrincipalKeyDigest(adapter._descriptor, key);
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
    observed = await adapter._rows.observe(adapter._descriptor.typeName, key);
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
    final decoded = adapter._store.decode<T>(
      adapter._descriptor,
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
      if (observed != null &&
          adapter._store.read<T>(adapter._descriptor, key) != current) {
        await _refreshFromRows(adapter, key);
      }
      return Result<T?, AppFailure>.ok(null);
    }
    replacement = next(current);
    if (keyDigest !=
        zfaPrincipalKeyDigest(
          adapter._descriptor,
          adapter._descriptor.zfaPrincipalKeyOf(replacement),
        )) {
      return Result<T?, AppFailure>.err(
        AppFailure.storage(
          message:
              'compareAndSet under "$key" built a '
              '${adapter._descriptor.typeName} keyed elsewhere',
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
    written = await adapter._rows.putIfUnchanged(
      adapter._descriptor.typeName,
      key,
      observed?.wire,
      adapter._descriptor.toWire(replacement),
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
    await _refreshFromRows(adapter, key);
    return Result<T?, AppFailure>.ok(null);
  }
  adapter._store.upsert<T>(adapter._descriptor, replacement);
  _notify(adapter);
  return Result<T?, AppFailure>.ok(replacement);
}

/// The backpressured live view of [query]'s window (issue #345), extracted so
/// the root class stays within the LOC ceiling. Identical logic to the
/// previous `SqliteStoreAdapter` method; the public entry point delegates here.
Stream<List<T>> _watchQueryImpl<T extends ZorphyEntityBase>(
  SqliteStoreAdapter<T> adapter,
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
      if (adapter._disposed) {
        unawaited(controller.close());
        return;
      }
      watch = adapter._store.watchQuery(query);
      stop = adapter._store.onChange(schedule);
      emit();
    },
    onResume: () {
      if (pending) emit();
    },
    onCancel: () {
      adapter._queryWatches.remove(controller);
      detach();
    },
  );
  adapter._queryWatches.add(controller);
  return controller.stream;
}
