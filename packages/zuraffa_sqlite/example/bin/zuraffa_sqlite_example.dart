import 'dart:async';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';
import 'package:zuraffa_sqlite/zuraffa_sqlite.dart';

import 'package:zuraffa_sqlite_example/example_item/example_item.dart';

Future<void> main() async {
  final rootDir = Directory.systemTemp.createTempSync(
    'zuraffa_sqlite_example_',
  );
  try {
    await _runReq08(rootDir);
    await _runReq09(rootDir);
    stdout.writeln('ALL CHECKS PASSED');
  } finally {
    if (rootDir.existsSync()) {
      rootDir.deleteSync(recursive: true);
    }
  }
}

void _check(bool condition, String message) {
  if (!condition) {
    throw StateError('Assertion failed: $message');
  }
}

void _checkEq(Object? actual, Object? expected, String message) {
  if (actual != expected) {
    throw StateError(
      'Assertion failed: $message (expected: $expected, actual: $actual)',
    );
  }
}

void _pass(String id, String title) {
  stdout.writeln('[PASS] $id: $title');
}

// ---------------------------------------------------------------------------
// REQ-08: SqliteDurableStorage (WAL journal, outbox, idempotency, tasks)
// ---------------------------------------------------------------------------

Future<void> _runReq08(Directory rootDir) async {
  // 1) In-memory attach mode.
  final memDb = sqlite3.openInMemory();
  final memStorage = await SqliteDurableStorage.attach(memDb);
  await memStorage.saveCursor('mem-cursor-1');
  _checkEq(await memStorage.loadCursor(), 'mem-cursor-1', 'in-memory cursor');
  await memStorage.close();
  // Attaching does not close caller-owned database handle.
  memDb.close();

  // 2) Disk-backed durable storage + restart verification.
  final dbFile = File('${rootDir.path}/durable.db');
  final storage = await SqliteDurableStorage.open(dbFile);
  final lockFile = File('${dbFile.path}.lock');
  _check(lockFile.existsSync(), 'single-owner lockfile created on open');

  // Probe: second live open is refused with storage.lock_held.
  var lockRefused = false;
  try {
    await SqliteDurableStorage.open(dbFile);
  } on AppFailure catch (failure) {
    lockRefused = failure.code == 'storage.lock_held';
  }
  _check(lockRefused, 'second live open refused with storage.lock_held');

  // Journal + cursor.
  final wal1 = ZfaWalRecord.fromTrusted(
    sequence: 1,
    intentName: 'CreateItem',
    intentDigest: 'digest-1',
    wirePayload: const <String, Object?>{'id': 'a'},
    replaySafe: true,
    status: ZfaWalStatus.pending,
  );
  final wal2 = ZfaWalRecord.fromTrusted(
    sequence: 2,
    intentName: 'UpdateItem',
    intentDigest: 'digest-2',
    wirePayload: const <String, Object?>{'id': 'a', 'title': 'next'},
    replaySafe: true,
    status: ZfaWalStatus.pending,
  );
  await storage.append(wal1);
  await storage.append(wal2);
  _checkEq(await storage.maxSequence(), 2, 'WAL maxSequence');
  _checkEq((await storage.readUncommitted()).length, 2, 'WAL uncommitted=2');
  await storage.markCommitted(wal1.recordId);
  _checkEq((await storage.readUncommitted()).length, 1, 'WAL uncommitted=1');
  await storage.saveCursor('cursor-42');

  // Sync outbox.
  final outboxKey = const <String, Object?>{'id': 'item-1'};
  final outboxEntry = ZfaOutboxEntry.fromTrusted(
    entryId: 'out-1',
    entityType: 'ExampleItem',
    entityKeyWire: outboxKey,
    requestId: 'req-out-1',
    patchWire: const <String, Object?>{'title': 'Updated'},
    createdAtMillis: 1000,
  );
  await storage.enqueue(outboxEntry);
  _checkEq(
    (await storage.findByKey('ExampleItem', outboxKey))?.entryId,
    'out-1',
    'outbox findByKey',
  );
  _checkEq((await storage.readPending()).length, 1, 'outbox readPending=1');
  _checkEq((await storage.readDue(1500)).length, 1, 'outbox readDue=1');
  await storage.stampAttempt(
    const ['out-1'],
    attemptDelta: 1,
    nextRetryAtMillis: 5000,
    lastError: 'transient',
  );
  _checkEq((await storage.readDue(2000)).length, 0, 'outbox deferred retry');
  _checkEq((await storage.readDue(6000)).length, 1, 'outbox due at 6000');

  // Idempotency.
  final idem = ZfaIdempotencyRecord.fromTrusted(
    requestId: 'req-1',
    ownerId: 'worker-a',
    leaseExpiresAtMillis: 10000,
    status: ZfaIdempotencyStatus.inFlight,
    replayPolicy: ZfaReplayPolicy.safe,
  );
  _check(
    await storage.tryAcquire(idem, nowMillis: 1000),
    'idempotency first tryAcquire wins',
  );
  final duplicate = idem.copyWith(ownerId: 'worker-b');
  _check(
    !await storage.tryAcquire(duplicate, nowMillis: 2000),
    'duplicate idempotency tryAcquire refused',
  );
  _check(
    await storage.renew(
      requestId: 'req-1',
      ownerId: 'worker-a',
      newLeaseExpiresAtMillis: 20000,
    ),
    'idempotency renew succeeded',
  );
  final committedIdem = idem.copyWith(
    status: ZfaIdempotencyStatus.committed,
    wireOutput: const <String, Object?>{'ok': true},
    completedAtMillis: 3000,
  );
  await storage.commit(committedIdem);
  _check(
    !await storage.tryAcquire(duplicate, nowMillis: 99999),
    'committed idempotency key permanently refuses re-acquire',
  );

  // Tasks + checkpoints.
  final task = ZfaTaskRecord.fromTrusted(
    taskId: 'task-1',
    taskName: 'SyncCatalog',
    taskVersion: 1,
    status: ZfaTaskStatus.running,
    initialWireInput: const <String, Object?>{'seller': 'a'},
    ownerId: 'worker-a',
    leaseExpiresAtMillis: 10000,
  );
  _check(
    await storage.tryAcquire(task, nowMillis: 1000),
    'task first tryAcquire wins',
  );
  final checkpoint = ZfaTaskCheckpoint.fromTrusted(
    taskId: 'task-1',
    taskName: 'SyncCatalog',
    taskVersion: 1,
    phaseName: 'fetch',
    phaseIndex: 0,
    status: ZfaCheckpointStatus.committed,
    wireInput: const <String, Object?>{'page': 1},
    wireOutput: const <String, Object?>{'count': 10},
  );
  _check(
    await storage.saveCheckpoint(checkpoint, ownerId: 'worker-a'),
    'task saveCheckpoint succeeded',
  );
  _check(
    await storage.renewLease(
      taskId: 'task-1',
      ownerId: 'worker-a',
      newLeaseExpiresAtMillis: 25000,
    ),
    'task renewLease succeeded',
  );

  // Close cleanly, verify double-close is idempotent, verify post-close error.
  await storage.close();
  await storage.close();
  _check(!lockFile.existsSync(), 'lockfile removed after close');

  var writeAfterCloseFailed = false;
  try {
    await storage.saveCursor('nope');
  } on StateError {
    writeAfterCloseFailed = true;
  }
  _check(writeAfterCloseFailed, 'write after close throws StateError');

  // Reopen from disk and verify ALL durable seams survived restart.
  final reopened = await SqliteDurableStorage.open(dbFile);
  try {
    _checkEq(
      await reopened.loadCursor(),
      'cursor-42',
      'cursor survived restart',
    );
    _checkEq(
      (await reopened.readAll()).length,
      2,
      'WAL records survived restart',
    );
    _checkEq(
      (await reopened.readUncommitted()).length,
      1,
      'WAL commit status survived restart',
    );
    _checkEq(
      (await reopened.readPending()).length,
      1,
      'outbox survived restart',
    );
    _checkEq(
      (await reopened.load('req-1'))?.status,
      ZfaIdempotencyStatus.committed,
      'idempotency record survived restart',
    );
    _checkEq(
      (await reopened.loadTask('task-1'))?.ownerId,
      'worker-a',
      'task record survived restart',
    );
    _checkEq(
      (await reopened.loadCheckpoints('task-1')).length,
      1,
      'task checkpoint survived restart',
    );

    // Finish lifecycle: ack/compact outbox, compact WAL/idempotency/tasks.
    await reopened.markDelivered('out-1');
    await reopened.compactDelivered();
    _checkEq((await reopened.readPending()).length, 0, 'outbox compacted');
    await reopened.compactThrough(1);
    _checkEq((await reopened.readAll()).length, 1, 'WAL compacted through 1');
    await reopened.clearCursor();
    _checkEq(await reopened.loadCursor(), null, 'cursor cleared');
    _checkEq(
      await reopened.compactExpired(beforeMillis: 5000),
      1,
      'expired idempotency compacted',
    );
    _check(
      await reopened.updateTaskStatus(
        'task-1',
        ZfaTaskStatus.completed,
        ownerId: 'worker-a',
      ),
      'task completed',
    );
    await reopened.compactCompletedBefore(0);
    _checkEq(
      await reopened.loadTask('task-1'),
      null,
      'completed task compacted',
    );
  } finally {
    await reopened.close();
  }

  _pass(
    'REQ-08',
    'SqliteDurableStorage (WAL journal, outbox, idempotency, tasks)',
  );
}

// ---------------------------------------------------------------------------
// REQ-09: SqliteStoreAdapter, SqliteStoreRows & ZuraffaSqliteModule
// ---------------------------------------------------------------------------

ZfaStore _newStore() => ZfaStore(
  registry: ZfaTypeRegistry(<ZorphyEntityDescriptor>[ExampleItem.descriptor]),
);

Future<void> _runReq09(Directory rootDir) async {
  final dbFile = File('${rootDir.path}/store.db');
  final storage = await SqliteDurableStorage.open(dbFile);
  final rows = SqliteStoreRows(database: storage.database);
  final store = _newStore();
  final adapter = SqliteStoreAdapter<ExampleItem>(
    store,
    ExampleItem.descriptor,
    rows: rows,
  );
  final module = ZuraffaSqliteModule(
    storage: storage,
    storeAdapters: <ZfaStoreAdapter<ZorphyEntityBase<Object>>>[adapter],
  );

  // Register on ZfaBootstrapBuilder & start.
  final builder = ZfaBootstrapBuilder();
  module.configure(builder);
  _checkEq(module.id, 'zuraffa_sqlite', 'ZuraffaSqliteModule.id');
  _checkEq(
    builder.storeAdapters.length,
    1,
    'ZuraffaSqliteModule registered adapter on ZfaBootstrapBuilder',
  );
  _check(
    (await module.start(ZfaContext.root())).isOk,
    'ZuraffaSqliteModule.start ok',
  );

  // Probe: empty table load() returns empty list cleanly.
  final emptyLoad = await adapter.load();
  _check(
    emptyLoad.isOk && (emptyLoad.valueOrNull?.isEmpty ?? false),
    'empty table load returns Ok([])',
  );

  // CRUD + repeated upsert of same primary key.
  final item1 = ExampleItem.fromTrusted(id: 'item-1', title: 'Alpha', count: 1);
  final item2 = ExampleItem.fromTrusted(id: 'item-2', title: 'Beta', count: 2);
  _check((await adapter.upsert(item1)).isOk, 'upsert item-1');
  _check(
    (await adapter.upsert(item1.copyWith(title: 'Alpha v2', count: 3))).isOk,
    'repeated upsert item-1 updates in place',
  );
  _check((await adapter.upsert(item2)).isOk, 'upsert item-2');

  final patched = await adapter.patch(
    'item-2',
    ExampleItemPatch(count: PatchValue.set(20)),
  );
  _checkEq(patched.valueOrNull?.count, 20, 'patch updated count');

  final cas = await adapter.compareAndSet(
    'item-1',
    (current) => current?.count == 3,
    (current) => current!.copyWith(count: 30),
  );
  _checkEq(cas.valueOrNull?.count, 30, 'compareAndSet updated count');

  // Batch insert + delete.
  final item3 = ExampleItem.fromTrusted(id: 'item-3', title: 'Gamma', count: 3);
  final batchResult = await adapter.batch((batch) {
    batch.upsert(ExampleItem.descriptor, item3);
    batch.delete(ExampleItem.descriptor, 'item-2');
  });
  _check(batchResult.isOk, 'batch upsert+delete ok');

  // Direct SqliteStoreRows inspection.
  final rawRows = await rows.rows(ExampleItem.descriptor.typeName);
  _checkEq(rawRows.length, 2, 'SqliteStoreRows reflects 2 surviving rows');
  final observed = await rows.observe(
    ExampleItem.descriptor.typeName,
    'item-1',
  );
  _check(observed != null, 'SqliteStoreRows.observe finds item-1');
  _check(
    !await rows.putIfUnchanged(
      ExampleItem.descriptor.typeName,
      'item-1',
      '{"stale":true}',
      const <String, Object?>{'id': 'item-1'},
    ),
    'putIfUnchanged rejects stale wire',
  );

  // Live watch closes cleanly when module stops.
  final watcher = adapter.watch().toList();
  await module.stop();
  await module.stop(); // idempotent
  _check(module.isStopped, 'module.isStopped true');
  await watcher.timeout(const Duration(seconds: 2));

  final startAfterStop = await module.start(ZfaContext.root());
  _check(
    startAfterStop.isErr &&
        startAfterStop.errorOrNull?.code == 'storage.module_stopped',
    'start after stop returns storage.module_stopped',
  );

  // Restart fresh instance over the same file and verify load() rehydrates.
  final reopenedStorage = await SqliteDurableStorage.open(dbFile);
  final reopenedAdapter = SqliteStoreAdapter<ExampleItem>(
    _newStore(),
    ExampleItem.descriptor,
    rows: SqliteStoreRows(database: reopenedStorage.database),
  );
  final reopenedModule = ZuraffaSqliteModule(
    storage: reopenedStorage,
    storeAdapters: <ZfaStoreAdapter<ZorphyEntityBase<Object>>>[reopenedAdapter],
  );
  try {
    final loaded = await reopenedAdapter.load();
    final items = loaded.valueOrNull ?? const <ExampleItem>[];
    _checkEq(items.length, 2, 'rehydrated row count=2');
    _checkEq(
      (await reopenedAdapter.read('item-1')).valueOrNull,
      ExampleItem.fromTrusted(id: 'item-1', title: 'Alpha v2', count: 30),
      'rehydrated item-1 matches committed state',
    );
    _checkEq(
      (await reopenedAdapter.read('item-2')).valueOrNull,
      null,
      'deleted item-2 absent after restart',
    );
    _checkEq(
      (await reopenedAdapter.read('item-3')).valueOrNull,
      item3,
      'rehydrated item-3 matches committed state',
    );
  } finally {
    await reopenedModule.stop();
  }

  _pass('REQ-09', 'SqliteStoreAdapter, SqliteStoreRows & ZuraffaSqliteModule');
}
