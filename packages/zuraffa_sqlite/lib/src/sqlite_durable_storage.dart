// Ported from package:zuraffa 8.0.0-dev.36
// (lib/src/infrastructure/durable/sqlite_durable_storage.dart) into
// zuraffa_sqlite, the native SQLite companion of zuraffa_core (issue #8).

import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';

/// A single-owner, crash-safe durable runtime store backed by the
/// native `package:sqlite3` driver.
///
/// The contract is identical to [JsonlDurableStorage] — the four
/// runtime durability interfaces under one single-owner lock — with
/// one table per interface (`tasks`, `checkpoints`, `idempotency`,
/// `journal` and `outbox`). Every mutation is a committed SQL statement,
/// so a crash leaves the database at its last committed transaction.
final class SqliteDurableStorage
    implements
        ZfaTaskStorage,
        ZfaIdempotencyStorage,
        ZfaJournalStorage,
        ZfaOutboxStorage {
  SqliteDurableStorage._();

  File? _lockFile;

  RandomAccessFile? _lockHandle;

  late final Database _db;

  /// Whether [close] disposes [_db]. A storage opened from a file owns its
  /// handle; one attached to a caller's [Database] leaves disposal to that
  /// caller, so a reopened handle still sees the committed rows.
  bool _ownsDatabase = true;

  bool _closed = false;

  /// The SQLite handle every adapter of this storage shares.
  Database get database => _db;

  final Map<String, ZfaTaskRecord> _tasks = <String, ZfaTaskRecord>{};

  final Map<String, ZfaTaskCheckpoint> _checkpoints =
      <String, ZfaTaskCheckpoint>{};

  final Map<String, ZfaIdempotencyRecord> _idempotency =
      <String, ZfaIdempotencyRecord>{};

  final Map<String, ZfaWalRecord> _journal = <String, ZfaWalRecord>{};

  final Map<String, ZfaOutboxEntry> _outbox = <String, ZfaOutboxEntry>{};

  final Set<String> _delivered = <String>{};

  final Map<String, Map<String, String>> _entryIdByKey =
      <String, Map<String, String>>{};

  String? _cursor;

  static const String _cursorRecordId = 'pull';

  int _walMaxSequence = 0;

  final List<String> _terminalOrder = <String>[];

  static Future<SqliteDurableStorage> open(File file) async {
    if (!await file.exists()) {
      await file.create(recursive: true);
    }
    final lockFile = File('${file.path}.lock');
    final lockHandle = await _acquireLock(lockFile, file);
    Database? db;
    try {
      // The PID stamp is part of the open: a failure here must release the
      // lock exactly like a failed database open does.
      await lockHandle.writeString('$pid');
      await lockHandle.flush();
      db = sqlite3.open(file.path);
      db.execute('PRAGMA journal_mode = WAL;');
      db.execute('PRAGMA synchronous = FULL;');
      final storage = SqliteDurableStorage._();
      storage._lockFile = lockFile;
      storage._lockHandle = lockHandle;
      storage._db = db;
      storage._createTables();
      await storage._replay();
      return storage;
    } on Object {
      // A refused open must not leak the lock or the database handle: both were
      // acquired above, and the caller has no object to close.
      db?.close();
      await lockHandle.close();
      if (await lockFile.exists()) {
        await lockFile.delete();
      }
      rethrow;
    }
  }

  /// Wraps a caller-owned [db] without taking ownership of it.
  ///
  /// [close] then only marks the storage closed: the caller keeps the handle,
  /// so a reopened storage over the same [Database] re-reads what was
  /// committed (the in-memory conformance runs depend on that).
  static Future<SqliteDurableStorage> attach(Database db) async {
    final storage = SqliteDurableStorage._();
    storage._db = db;
    storage._ownsDatabase = false;
    storage._createTables();
    await storage._replay();
    return storage;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final handle = _lockHandle;
    final lockFile = _lockFile;
    try {
      if (_ownsDatabase) {
        _db.close();
      }
    } finally {
      // The lock is released even when the database close throws, and the
      // lock file is removed even when the handle fails to close: a leaked
      // lockfile blocks every later open of this database.
      try {
        if (handle != null) {
          await handle.flush();
          await handle.close();
        }
      } finally {
        if (lockFile != null && await lockFile.exists()) {
          await lockFile.delete();
        }
      }
    }
  }

  /// Refuses a mutation once [close] ran, so an attached storage (whose
  /// database is still open) fails exactly like an owned one instead of
  /// happily mutating in-memory maps the closed handle can no longer persist.
  void _ensureOpen() {
    if (_closed) {
      throw StateError('SqliteDurableStorage is closed');
    }
  }

  @override
  Future<void> upsertTask(ZfaTaskRecord record) async {
    _ensureOpen();
    _tasks[record.taskId] = record;
    _noteTerminal(record);
    await _append('task', 'upsert', record.taskId, record.toWire());
  }

  @override
  Future<ZfaTaskRecord?> loadTask(String taskId) async {
    return _tasks[taskId];
  }

  @override
  Future<bool> updateTaskStatus(
    String taskId,
    ZfaTaskStatus status, {
    required String ownerId,
  }) async {
    _ensureOpen();
    final existing = _tasks[taskId];
    if (existing == null || existing.ownerId != ownerId) return false;
    final updated = existing.copyWith(status: status);
    _tasks[taskId] = updated;
    _noteTerminal(updated);
    await _append('task', 'upsert', taskId, updated.toWire());
    return true;
  }

  @override
  Future<bool> renewLease({
    required String taskId,
    required String ownerId,
    required int newLeaseExpiresAtMillis,
  }) async {
    _ensureOpen();
    final existing = _tasks[taskId];
    if (existing == null ||
        _isTerminal(existing.status) ||
        existing.ownerId != ownerId) {
      return false;
    }
    final renewed = existing.copyWith(
      leaseExpiresAtMillis: newLeaseExpiresAtMillis,
    );
    _tasks[taskId] = renewed;
    await _append('task', 'upsert', taskId, renewed.toWire());
    return true;
  }

  @override
  Future<List<ZfaTaskCheckpoint>> loadCheckpoints(String taskId) async {
    final hits = _checkpoints.values.where((c) => c.taskId == taskId).toList()
      ..sort((a, b) => a.phaseIndex.compareTo(b.phaseIndex));
    return List<ZfaTaskCheckpoint>.unmodifiable(hits);
  }

  @override
  Future<List<ZfaTaskRecord>> listIncompleteTasks() async {
    final pending = _tasks.values.where((t) => !_isTerminal(t.status)).toList()
      ..sort((a, b) => a.taskId.compareTo(b.taskId));
    return List<ZfaTaskRecord>.unmodifiable(pending);
  }

  @override
  Future<List<ZfaTaskRecord>> listDueTasks(int nowMillis) async {
    final due =
        _tasks.values.where((t) {
          if (t.status != ZfaTaskStatus.waiting) return false;
          final next = t.nextAttemptAtMillis;
          return next != null && next <= nowMillis;
        }).toList()..sort((a, b) {
          final byDue = a.nextAttemptAtMillis!.compareTo(
            b.nextAttemptAtMillis!,
          );
          return byDue != 0 ? byDue : a.taskId.compareTo(b.taskId);
        });
    return List<ZfaTaskRecord>.unmodifiable(due);
  }

  @override
  Future<bool> recordAttempt({
    required String taskId,
    required String ownerId,
    required int attemptCount,
    required int? nextAttemptAtMillis,
    required Map<String, Object?> lastFailure,
    required int updatedAtMillis,
  }) async {
    _ensureOpen();
    final existing = _tasks[taskId];
    if (existing == null || existing.ownerId != ownerId) return false;
    final parked = nextAttemptAtMillis != null;
    final recorded = existing.copyWith(
      attemptCount: attemptCount,
      nextAttemptAtMillis: nextAttemptAtMillis,
      lastFailure: lastFailure,
      updatedAtMillis: updatedAtMillis,
      status: parked ? ZfaTaskStatus.waiting : existing.status,
      leaseExpiresAtMillis: parked ? 0 : existing.leaseExpiresAtMillis,
    );
    _tasks[taskId] = recorded;
    await _append('task', 'upsert', taskId, recorded.toWire());
    return true;
  }

  @override
  Future<bool> saveCheckpoint(
    ZfaTaskCheckpoint checkpoint, {
    required String ownerId,
  }) async {
    _ensureOpen();
    final task = _tasks[checkpoint.taskId];
    if (task == null || task.ownerId != ownerId) return false;
    final key = _checkpointKey(checkpoint.taskId, checkpoint.phaseIndex);
    _checkpoints[key] = checkpoint;
    await _append('cp', 'upsert', key, checkpoint.toWire());
    return true;
  }

  @override
  Future<void> compactCompletedBefore(int maxRetainedCompleted) async {
    _ensureOpen();
    final keepCount = maxRetainedCompleted < 0 ? 0 : maxRetainedCompleted;
    if (_terminalOrder.length <= keepCount) return;
    final evictCount = _terminalOrder.length - keepCount;
    final toEvict = _terminalOrder.sublist(0, evictCount);
    for (final taskId in toEvict) {
      _tasks.remove(taskId);
      _checkpoints.removeWhere((key, _) => key.startsWith('$taskId|'));
      await _append('task', 'evict', taskId, const <String, Object?>{});
    }
    _terminalOrder.removeRange(0, evictCount);
  }

  /// Acquires [record] through the same conditional-write primitive as
  /// [SqliteStoreAdapter.compareAndSet]: the observed durable row decides the
  /// in-Dart check, and the write is guarded by that exact observation in ONE
  /// SQL statement, so two handles on one database can never both win.
  @override
  Future<bool> tryAcquire(Object record, {required int nowMillis}) async {
    _ensureOpen();
    if (record is ZfaTaskRecord) {
      final observedWire = _rowWire('tasks', record.taskId);
      ZfaTaskRecord? existing;
      if (observedWire != null) {
        try {
          existing = zfaDecodeTaskRecord(_decodeWire(observedWire))
              .getOrThrow();
        } on Object {
          // A row this engine cannot decode is not safely acquirable.
          return false;
        }
      }
      final ZfaTaskRecord acquired;
      if (existing == null) {
        acquired = record;
      } else {
        if (existing.status == ZfaTaskStatus.completed) return false;
        final sameOwner = existing.ownerId == record.ownerId;
        final leaseExpired = existing.leaseExpiresAtMillis <= nowMillis;
        final parkedForRecovery =
            existing.status == ZfaTaskStatus.compensationFailed;
        if (!sameOwner && !leaseExpired && !parkedForRecovery) return false;
        acquired = existing.copyWith(
          ownerId: record.ownerId,
          leaseExpiresAtMillis: record.leaseExpiresAtMillis,
          status: record.status,
          // The wait is over the moment a runner owns the task again: keeping
          // the instant would leave an acquired task looking parked to
          // listDueTasks.
          nextAttemptAtMillis: null,
        );
      }
      if (!_putIfUnchanged(
        'tasks',
        record.taskId,
        observedWire,
        acquired.toWire(),
      )) {
        _refreshTask(record.taskId);
        return false;
      }
      _tasks[record.taskId] = acquired;
      _noteTerminal(acquired);
      return true;
    }
    if (record is ZfaIdempotencyRecord) {
      final observedWire = _rowWire('idempotency', record.requestId);
      ZfaIdempotencyRecord? existing;
      if (observedWire != null) {
        try {
          existing = ZfaIdempotencyRecord.fromWire(_decodeWire(observedWire))
              .getOrThrow();
        } on Object {
          return false;
        }
      }
      if (existing != null &&
          (existing.status == ZfaIdempotencyStatus.committed ||
              existing.replayPolicy == ZfaReplayPolicy.unsafe ||
              existing.leaseExpiresAtMillis > nowMillis)) {
        return false;
      }
      if (!_putIfUnchanged(
        'idempotency',
        record.requestId,
        observedWire,
        record.toWire(),
      )) {
        _refreshIdempotency(record.requestId);
        return false;
      }
      _idempotency[record.requestId] = record;
      return true;
    }
    return false;
  }

  /// The exact stored wire text of the row [id] in [table], or `null`.
  String? _rowWire(String table, String id) {
    final rows = _db.select('SELECT wire FROM $table WHERE id = ?', <Object?>[
      id,
    ]);
    return rows.isEmpty ? null : rows.first['wire']! as String;
  }

  /// Writes [wire] under [id] in [table] only while the stored row still
  /// equals [expectedWire] (a `null` [expectedWire] requires it to still be
  /// absent), answering whether the write landed.
  ///
  /// The check and the write are one SQL statement: a row changed by another
  /// handle since it was observed matches nothing, so the write is refused.
  bool _putIfUnchanged(
    String table,
    String id,
    String? expectedWire,
    Map<String, Object?> wire,
  ) {
    final encoded = jsonEncode(wire);
    final ResultSet changed;
    if (expectedWire == null) {
      changed = _db.select(
        'INSERT INTO $table (id, wire) VALUES (?, ?) '
        'ON CONFLICT(id) DO NOTHING '
        'RETURNING id',
        <Object?>[id, encoded],
      );
    } else {
      changed = _db.select(
        'UPDATE $table SET wire = ? WHERE id = ? AND wire = ? RETURNING id',
        <Object?>[encoded, id, expectedWire],
      );
    }
    return changed.isNotEmpty;
  }

  /// Re-reads task [id] into the hot map after a lost acquire race.
  void _refreshTask(String id) {
    final wire = _rowWire('tasks', id);
    if (wire == null) {
      _tasks.remove(id);
      _terminalOrder.remove(id);
      return;
    }
    try {
      final task = zfaDecodeTaskRecord(_decodeWire(wire)).getOrThrow();
      _tasks[id] = task;
      _noteTerminal(task);
    } on Object {
      // Keep the last decodable view.
    }
  }

  /// Re-reads idempotency record [id] into the hot map after a lost race.
  void _refreshIdempotency(String id) {
    final wire = _rowWire('idempotency', id);
    if (wire == null) {
      _idempotency.remove(id);
      return;
    }
    try {
      _idempotency[id] = ZfaIdempotencyRecord.fromWire(_decodeWire(wire))
          .getOrThrow();
    } on Object {
      // Keep the last decodable view.
    }
  }

  @override
  Future<ZfaIdempotencyRecord?> load(String requestId) async {
    return _idempotency[requestId];
  }

  @override
  Future<bool> renew({
    required String requestId,
    required String ownerId,
    required int newLeaseExpiresAtMillis,
  }) async {
    _ensureOpen();
    final existing = _idempotency[requestId];
    if (existing == null ||
        existing.status != ZfaIdempotencyStatus.inFlight ||
        existing.ownerId != ownerId) {
      return false;
    }
    final renewed = existing.copyWith(
      leaseExpiresAtMillis: newLeaseExpiresAtMillis,
    );
    _idempotency[requestId] = renewed;
    await _append('idem', 'upsert', requestId, renewed.toWire());
    return true;
  }

  @override
  Future<void> commit(ZfaIdempotencyRecord record) async {
    _ensureOpen();
    _idempotency[record.requestId] = record;
    await _append('idem', 'upsert', record.requestId, record.toWire());
  }

  @override
  Future<void> release(String requestId, {required String ownerId}) async {
    _ensureOpen();
    final existing = _idempotency[requestId];
    if (existing == null ||
        existing.status != ZfaIdempotencyStatus.inFlight ||
        existing.ownerId != ownerId) {
      return;
    }
    _idempotency.remove(requestId);
    await _append('idem', 'delete', requestId, const <String, Object?>{});
  }

  @override
  Future<int> compactExpired({required int beforeMillis}) async {
    _ensureOpen();
    final doomed = <String>[];
    for (final entry in _idempotency.entries) {
      final record = entry.value;
      if (record.status == ZfaIdempotencyStatus.committed &&
          record.completedAtMillis != null &&
          record.completedAtMillis! < beforeMillis) {
        doomed.add(entry.key);
      }
    }
    for (final requestId in doomed) {
      _idempotency.remove(requestId);
      await _append('idem', 'delete', requestId, const <String, Object?>{});
    }
    return doomed.length;
  }

  @override
  Future<void> append(ZfaWalRecord record) async {
    _ensureOpen();
    if (record.sequence > _walMaxSequence) {
      _walMaxSequence = record.sequence;
    }
    _journal[record.recordId] = record;
    await _append('wal', 'upsert', record.recordId, record.toWire());
  }

  /// Marks [recordId] committed, keeping every other field of the record.
  ///
  /// [commitMetadata] is accepted for the [ZfaJournalStorage] contract but is
  /// NOT persisted: [ZfaWalRecord] has no field for it, so the committed
  /// record is rebuilt from the stored one alone. Callers must not assume it
  /// round-trips through [readAll].
  @override
  Future<void> markCommitted(
    String recordId, {
    Map<String, Object?>? commitMetadata,
  }) async {
    _ensureOpen();
    final existing = _journal[recordId];
    if (existing == null) return;
    final committed = existing.copyWith(status: ZfaWalStatus.committed);
    _journal[recordId] = committed;
    await _append('wal', 'upsert', recordId, committed.toWire());
  }

  @override
  Future<List<ZfaWalRecord>> readUncommitted() async {
    return _journalOrdered()
        .where((r) => r.status == ZfaWalStatus.pending)
        .toList(growable: false);
  }

  @override
  Future<List<ZfaWalRecord>> readAll() async {
    return List<ZfaWalRecord>.unmodifiable(_journalOrdered());
  }

  @override
  Future<void> compactThrough(int sequenceNumber) async {
    _ensureOpen();
    final doomed = _journal.values
        .where((r) => r.sequence <= sequenceNumber)
        .map((r) => r.recordId)
        .toList();
    for (final recordId in doomed) {
      _journal.remove(recordId);
    }
    await _rewrite();
  }

  @override
  Future<int> maxSequence() async {
    return _walMaxSequence;
  }

  @override
  Future<void> enqueue(ZfaOutboxEntry entry) async {
    return upsert(entry);
  }

  @override
  Future<void> upsert(ZfaOutboxEntry entry) async {
    _ensureOpen();
    final previous = _outbox[entry.entryId];
    if (previous != null) {
      _dropOutboxKey(previous);
    }
    _outbox[entry.entryId] = entry;
    _delivered.remove(entry.entryId);
    _indexOutboxEntry(entry);
    await _append('out', 'upsert', entry.entryId, entry.toWire());
  }

  @override
  Future<ZfaOutboxEntry?> findByKey(
    String entityType,
    Map<String, Object?> entityKeyWire,
  ) async {
    final entryId =
        _entryIdByKey[entityType]?[zfaPrincipalKeyWireDigest(entityKeyWire)];
    if (entryId == null) return null;
    return _outbox[entryId];
  }

  @override
  Future<List<ZfaOutboxEntry>> readPending() async {
    final pending =
        _outbox.values.where((e) => !_delivered.contains(e.entryId)).toList()
          ..sort((a, b) {
            final byTime = a.createdAtMillis.compareTo(b.createdAtMillis);
            return byTime != 0 ? byTime : a.entryId.compareTo(b.entryId);
          });
    return List<ZfaOutboxEntry>.unmodifiable(pending);
  }

  @override
  Future<List<ZfaOutboxEntry>> readDue(int nowMillis, {int? limit}) async {
    final due =
        _outbox.values.where((e) => !_delivered.contains(e.entryId)).where((e) {
          final retryAt = e.nextRetryAtMillis;
          return retryAt == null || retryAt <= nowMillis;
        }).toList()..sort((a, b) {
          final byTime = a.createdAtMillis.compareTo(b.createdAtMillis);
          return byTime != 0 ? byTime : a.entryId.compareTo(b.entryId);
        });
    return List<ZfaOutboxEntry>.unmodifiable(
      limit == null ? due : due.take(limit),
    );
  }

  @override
  Future<void> markDelivered(String entryId) async {
    _ensureOpen();
    final entry = _outbox[entryId];
    if (entry == null || !_delivered.add(entryId)) return;
    _dropOutboxKey(entry);
    await _append('out', 'deliver', entryId, const <String, Object?>{});
  }

  @override
  Future<void> stampAttempt(
    Iterable<String> entryIds, {
    required int attemptDelta,
    required int nextRetryAtMillis,
    required String lastError,
  }) async {
    _ensureOpen();
    for (final entryId in entryIds) {
      final entry = _outbox[entryId];
      if (entry == null || _delivered.contains(entryId)) continue;
      final stamped = entry.copyWith(
        attemptCount: entry.attemptCount + attemptDelta,
        nextRetryAtMillis: nextRetryAtMillis,
        lastError: lastError,
      );
      _outbox[entryId] = stamped;
      await _append('out', 'upsert', entryId, stamped.toWire());
    }
  }

  @override
  Future<void> compactDelivered() async {
    _ensureOpen();
    _outbox.removeWhere((id, _) => _delivered.contains(id));
    _delivered.clear();
    await _rewrite();
  }

  /// The base the last committed pull advanced to, or `null` when no pull has committed one.
  @override
  Future<String?> loadCursor() async {
    return _cursor;
  }

  /// Commits [cursor] as the base the next pull advances from, ahead of the call returning.
  @override
  Future<void> saveCursor(String cursor) async {
    _ensureOpen();
    _cursor = cursor;
    await _append('cursor', 'save', _cursorRecordId, <String, Object?>{
      'cursor': cursor,
    });
  }

  /// Clears the stored cursor, so the next pull asks for the whole remote state.
  @override
  Future<void> clearCursor() async {
    _ensureOpen();
    _cursor = null;
    await _append(
      'cursor',
      'clear',
      _cursorRecordId,
      const <String, Object?>{},
    );
  }

  Future<void> _append(
    String kind,
    String op,
    String id,
    Map<String, Object?> wire,
  ) async {
    final encoded = jsonEncode(wire);
    switch (kind) {
      case 'task':
        if (op == 'evict') {
          _db.execute('DELETE FROM tasks WHERE id = ?', <Object?>[id]);
          // The task's checkpoint rows are keyed `$id|<phaseIndex>` and `_apply`
          // drops them too: leaving them in the table would replay them back into
          // _checkpoints on the next open and grow the table without bound.
          // substr, not LIKE: task ids may contain `%` or `_`.
          _db.execute(
            'DELETE FROM checkpoints WHERE substr(id, 1, ?) = ?',
            <Object?>[id.length + 1, '$id|'],
          );
          return;
        }
        _db.execute(
          'INSERT OR REPLACE INTO tasks (id, wire) VALUES (?, ?)',
          <Object?>[id, encoded],
        );
      case 'cp':
        _db.execute(
          'INSERT OR REPLACE INTO checkpoints (id, wire) VALUES (?, ?)',
          <Object?>[id, encoded],
        );
      case 'idem':
        if (op == 'delete') {
          _db.execute('DELETE FROM idempotency WHERE id = ?', <Object?>[id]);
          return;
        }
        _db.execute(
          'INSERT OR REPLACE INTO idempotency (id, wire) VALUES (?, ?)',
          <Object?>[id, encoded],
        );
      case 'wal':
        _db.execute(
          'INSERT OR REPLACE INTO journal (id, wire) VALUES (?, ?)',
          <Object?>[id, encoded],
        );
      case 'out':
        if (op == 'deliver') {
          _db.execute('UPDATE outbox SET delivered = 1 WHERE id = ?', <Object?>[
            id,
          ]);
          return;
        }
        _db.execute(
          'INSERT OR REPLACE INTO outbox (id, wire, delivered) VALUES (?, ?, 0)',
          <Object?>[id, encoded],
        );
      case 'cursor':
        // A cleared cursor is a row DELETED, not a row holding `null`: the next
        // open must replay "no committed base", and an empty wire map cannot spell
        // that without a second sentinel this engine would have to decode.
        if (op == 'clear') {
          _db.execute('DELETE FROM cursor WHERE id = ?', <Object?>[id]);
          return;
        }
        _db.execute(
          'INSERT OR REPLACE INTO cursor (id, wire) VALUES (?, ?)',
          <Object?>[id, encoded],
        );
    }
  }

  Future<void> _replay() async {
    final skipped = <String>[];
    for (final row in _db.select('SELECT id, wire FROM tasks ORDER BY rowid')) {
      try {
        _apply(
          'task',
          'upsert',
          row['id']! as String,
          _decodeWire(row['wire']! as String),
        );
      } on Object catch (error) {
        skipped.add('tasks ${row['id']}: $error');
      }
    }
    for (final row in _db.select(
      'SELECT id, wire FROM checkpoints ORDER BY rowid',
    )) {
      try {
        _apply(
          'cp',
          'upsert',
          row['id']! as String,
          _decodeWire(row['wire']! as String),
        );
      } on Object catch (error) {
        skipped.add('checkpoints ${row['id']}: $error');
      }
    }
    for (final row in _db.select(
      'SELECT id, wire FROM idempotency ORDER BY rowid',
    )) {
      try {
        _apply(
          'idem',
          'upsert',
          row['id']! as String,
          _decodeWire(row['wire']! as String),
        );
      } on Object catch (error) {
        skipped.add('idempotency ${row['id']}: $error');
      }
    }
    for (final row in _db.select(
      'SELECT id, wire FROM journal ORDER BY rowid',
    )) {
      try {
        _apply(
          'wal',
          'upsert',
          row['id']! as String,
          _decodeWire(row['wire']! as String),
        );
      } on Object catch (error) {
        skipped.add('journal ${row['id']}: $error');
      }
    }
    for (final row in _db.select(
      'SELECT id, wire, delivered FROM outbox ORDER BY rowid',
    )) {
      final id = row['id']! as String;
      try {
        _apply('out', 'upsert', id, _decodeWire(row['wire']! as String));
      } on Object catch (error) {
        skipped.add('outbox $id: $error');
        continue;
      }
      if ((row['delivered']! as int) != 0) {
        _apply('out', 'deliver', id, const <String, Object?>{});
      }
    }
    for (final row in _db.select(
      'SELECT id, wire FROM cursor ORDER BY rowid',
    )) {
      try {
        _apply(
          'cursor',
          'save',
          row['id']! as String,
          _decodeWire(row['wire']! as String),
        );
      } on Object catch (error) {
        skipped.add('cursor ${row['id']}: $error');
      }
    }
    if (skipped.isNotEmpty) {
      throw AppFailure.storage(
        message:
            'Replay skipped ${skipped.length} undecodable durable row(s): '
            '${skipped.join(', ')}',
        code: 'storage.corrupt_record',
      );
    }
    _walMaxSequence = _journal.values.fold<int>(
      0,
      (max, r) => r.sequence > max ? r.sequence : max,
    );
  }

  Future<void> _rewrite() async {
    _db.execute('BEGIN IMMEDIATE');
    try {
      _db.execute('DELETE FROM tasks');
      _db.execute('DELETE FROM checkpoints');
      _db.execute('DELETE FROM idempotency');
      _db.execute('DELETE FROM journal');
      _db.execute('DELETE FROM outbox');
      _db.execute('DELETE FROM cursor');
      for (final e in _tasks.entries) {
        _db.execute(
          'INSERT OR REPLACE INTO tasks (id, wire) VALUES (?, ?)',
          <Object?>[e.key, jsonEncode(e.value.toWire())],
        );
      }
      for (final e in _checkpoints.entries) {
        _db.execute(
          'INSERT OR REPLACE INTO checkpoints (id, wire) VALUES (?, ?)',
          <Object?>[e.key, jsonEncode(e.value.toWire())],
        );
      }
      for (final e in _idempotency.entries) {
        _db.execute(
          'INSERT OR REPLACE INTO idempotency (id, wire) VALUES (?, ?)',
          <Object?>[e.key, jsonEncode(e.value.toWire())],
        );
      }
      for (final e in _journal.entries) {
        _db.execute(
          'INSERT OR REPLACE INTO journal (id, wire) VALUES (?, ?)',
          <Object?>[e.key, jsonEncode(e.value.toWire())],
        );
      }
      for (final e in _outbox.entries) {
        _db.execute(
          'INSERT OR REPLACE INTO outbox (id, wire, delivered) VALUES (?, ?, ?)',
          <Object?>[
            e.key,
            jsonEncode(e.value.toWire()),
            _delivered.contains(e.key) ? 1 : 0,
          ],
        );
      }
      final cursor = _cursor;
      if (cursor != null) {
        _db.execute(
          'INSERT OR REPLACE INTO cursor (id, wire) VALUES (?, ?)',
          <Object?>[
            _cursorRecordId,
            jsonEncode(<String, Object?>{'cursor': cursor}),
          ],
        );
      }
      _db.execute('COMMIT');
    } on Object {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void _createTables() {
    _db.execute(
      'CREATE TABLE IF NOT EXISTS tasks ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS checkpoints ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS idempotency ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS journal ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS outbox ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL, '
      'delivered INTEGER NOT NULL DEFAULT 0)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS cursor ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
    );
  }

  Map<String, Object?> _decodeWire(String encoded) {
    final decoded = jsonDecode(encoded);
    return Map<String, Object?>.from(decoded as Map<Object?, Object?>);
  }

  void _apply(String kind, String op, String id, Map<String, Object?> wire) {
    switch (kind) {
      case 'task':
        if (op == 'evict') {
          _tasks.remove(id);
          _terminalOrder.remove(id);
          _checkpoints.removeWhere((key, _) => key.startsWith('$id|'));
          return;
        }
        if (op == 'status') {
          final existing = _tasks[id];
          if (existing != null) {
            final status = ZfaTaskStatus.values.byName(
              wire['status']! as String,
            );
            final updated = existing.copyWith(status: status);
            _tasks[id] = updated;
            _noteTerminal(updated);
          }
          return;
        }
        final task = zfaDecodeTaskRecord(wire).getOrThrow();
        _tasks[id] = task;
        _noteTerminal(task);
      case 'cp':
        _checkpoints[id] = ZfaTaskCheckpoint.fromWire(wire).getOrThrow();
      case 'idem':
        if (op == 'delete') {
          _idempotency.remove(id);
          return;
        }
        _idempotency[id] = ZfaIdempotencyRecord.fromWire(wire).getOrThrow();
      case 'wal':
        _journal[id] = ZfaWalRecord.fromWire(wire).getOrThrow();
      case 'out':
        if (op == 'deliver') {
          _delivered.add(id);
          final deliveredEntry = _outbox[id];
          if (deliveredEntry != null) {
            _dropOutboxKey(deliveredEntry);
          }
          return;
        }
        final previousEntry = _outbox[id];
        if (previousEntry != null) {
          _dropOutboxKey(previousEntry);
        }
        final appliedEntry = ZfaOutboxEntry.fromWire(wire).getOrThrow();
        _outbox[id] = appliedEntry;
        _delivered.remove(id);
        _indexOutboxEntry(appliedEntry);
      case 'cursor':
        _cursor = op == 'clear' ? null : wire['cursor']! as String;
    }
  }

  void _indexOutboxEntry(ZfaOutboxEntry entry) {
    final byKey = _entryIdByKey[entry.entityType] ??= <String, String>{};
    byKey[zfaPrincipalKeyWireDigest(entry.entityKeyWire)] = entry.entryId;
  }

  void _dropOutboxKey(ZfaOutboxEntry entry) {
    final byKey = _entryIdByKey[entry.entityType];
    if (byKey == null) return;
    final digest = zfaPrincipalKeyWireDigest(entry.entityKeyWire);
    if (byKey[digest] == entry.entryId) {
      byKey.remove(digest);
    }
    if (byKey.isEmpty) {
      _entryIdByKey.remove(entry.entityType);
    }
  }

  bool _isTerminal(ZfaTaskStatus status) {
    return status == ZfaTaskStatus.completed ||
        status == ZfaTaskStatus.failed ||
        status == ZfaTaskStatus.aborted;
  }

  void _noteTerminal(ZfaTaskRecord record) {
    final terminal = _isTerminal(record.status);
    _terminalOrder.remove(record.taskId);
    if (terminal) {
      _terminalOrder.add(record.taskId);
    }
  }

  List<ZfaWalRecord> _journalOrdered() {
    final records = _journal.values.toList()
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    return records;
  }

  static String _checkpointKey(String taskId, int phaseIndex) {
    return '$taskId|$phaseIndex';
  }

  /// Takes the single-owner lock for [file], or throws when a live process
  /// holds it.
  ///
  /// The lock file is created EXCLUSIVELY (`O_CREAT|O_EXCL`), so two processes
  /// starting together cannot both become owners: whoever loses the create
  /// sees the file, and only a lock whose holder is provably gone is removed
  /// and retried.
  static Future<RandomAccessFile> _acquireLock(File lockFile, File file) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await lockFile.create(exclusive: true);
      } on PathExistsException {
        final pid = int.tryParse(await _readLockHolder(lockFile));
        if (pid != null && _pidAlive(pid)) {
          throw _lockHeld(file);
        }
        await lockFile.delete();
        continue;
      }
      return lockFile.open(mode: FileMode.writeOnly);
    }
    // Another process re-created the lock between the stale delete and the
    // retry: the lock is held now.
    throw _lockHeld(file);
  }

  static Future<String> _readLockHolder(File lockFile) async {
    try {
      return (await lockFile.readAsString()).trim();
    } on FileSystemException {
      // The lock was removed between the exclusive open and the read.
      return '';
    }
  }

  static AppFailure _lockHeld(File file) {
    return AppFailure.storage(
      message:
          'SqliteDurableStorage.open refused: the single-owner lock is already held for '
          '$file --> fix: close the current handle before '
          'opening another, or remove a stale <file>.lock left by a '
          'crashed process.',
      code: 'storage.lock_held',
    );
  }

  static bool _pidAlive(int pid) {
    // A non-positive pid is never a real process: `kill -0 -1` would signal
    // EVERY process, so a corrupt or partially-written lock must not read as
    // alive forever.
    if (pid <= 0) return false;
    try {
      final probe = Process.runSync('kill', <String>['-0', '$pid']);
      return probe.exitCode == 0;
    } on Object {
      // Where `Process` is unsupported, liveness cannot be disproved: assume
      // the holder is alive rather than steal its lock.
      return true;
    }
  }
}
