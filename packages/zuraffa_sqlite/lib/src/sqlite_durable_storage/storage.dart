part of '../sqlite_durable_storage.dart';

// The public class and its lifecycle. All state fields are declared here; every
// behavior delegates to the cohesive free functions in the sibling parts
// (tasks, idempotency, journal, outbox, core), which receive this instance and
// read/write its library-private fields. The single-owner lock primitives are
// private top-level functions below the class. No public API, signature, or
// behavior changes.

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
      _createTables(storage);
      await _replay(storage);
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
    _createTables(storage);
    await _replay(storage);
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

  // --- task storage (delegating) ---

  @override
  Future<void> upsertTask(ZfaTaskRecord record) =>
      _taskUpsertTask(this, record);

  @override
  Future<ZfaTaskRecord?> loadTask(String taskId) => _taskLoadTask(this, taskId);

  @override
  Future<bool> updateTaskStatus(
    String taskId,
    ZfaTaskStatus status, {
    required String ownerId,
  }) => _taskUpdateTaskStatus(this, taskId, status, ownerId: ownerId);

  @override
  Future<bool> renewLease({
    required String taskId,
    required String ownerId,
    required int newLeaseExpiresAtMillis,
  }) => _taskRenewLease(
    this,
    taskId: taskId,
    ownerId: ownerId,
    newLeaseExpiresAtMillis: newLeaseExpiresAtMillis,
  );

  @override
  Future<List<ZfaTaskCheckpoint>> loadCheckpoints(String taskId) =>
      _taskLoadCheckpoints(this, taskId);

  @override
  Future<List<ZfaTaskRecord>> listIncompleteTasks() =>
      _taskListIncompleteTasks(this);

  @override
  Future<List<ZfaTaskRecord>> listDueTasks(int nowMillis) =>
      _taskListDueTasks(this, nowMillis);

  @override
  Future<bool> recordAttempt({
    required String taskId,
    required String ownerId,
    required int attemptCount,
    required int? nextAttemptAtMillis,
    required Map<String, Object?> lastFailure,
    required int updatedAtMillis,
  }) => _taskRecordAttempt(
    this,
    taskId: taskId,
    ownerId: ownerId,
    attemptCount: attemptCount,
    nextAttemptAtMillis: nextAttemptAtMillis,
    lastFailure: lastFailure,
    updatedAtMillis: updatedAtMillis,
  );

  @override
  Future<bool> saveCheckpoint(
    ZfaTaskCheckpoint checkpoint, {
    required String ownerId,
  }) => _taskSaveCheckpoint(this, checkpoint, ownerId: ownerId);

  @override
  Future<void> compactCompletedBefore(int maxRetainedCompleted) =>
      _taskCompactCompletedBefore(this, maxRetainedCompleted);

  // --- idempotency (delegating) ---

  @override
  Future<ZfaIdempotencyRecord?> load(String requestId) =>
      _idemLoad(this, requestId);

  @override
  Future<bool> renew({
    required String requestId,
    required String ownerId,
    required int newLeaseExpiresAtMillis,
  }) => _idemRenew(
    this,
    requestId: requestId,
    ownerId: ownerId,
    newLeaseExpiresAtMillis: newLeaseExpiresAtMillis,
  );

  @override
  Future<void> commit(ZfaIdempotencyRecord record) => _idemCommit(this, record);

  @override
  Future<void> release(String requestId, {required String ownerId}) =>
      _idemRelease(this, requestId, ownerId: ownerId);

  @override
  Future<int> compactExpired({required int beforeMillis}) =>
      _idemCompactExpired(this, beforeMillis: beforeMillis);

  // --- journal (delegating) ---

  @override
  Future<void> append(ZfaWalRecord record) => _journalAppend(this, record);

  @override
  Future<void> markCommitted(
    String recordId, {
    Map<String, Object?>? commitMetadata,
  }) => _journalMarkCommitted(this, recordId, commitMetadata: commitMetadata);

  @override
  Future<List<ZfaWalRecord>> readUncommitted() => _journalReadUncommitted(this);

  @override
  Future<List<ZfaWalRecord>> readAll() => _journalReadAll(this);

  @override
  Future<void> compactThrough(int sequenceNumber) =>
      _journalCompactThrough(this, sequenceNumber);

  @override
  Future<int> maxSequence() => _journalMaxSequence(this);

  // --- outbox (delegating) ---

  @override
  Future<void> enqueue(ZfaOutboxEntry entry) => _outboxEnqueue(this, entry);

  @override
  Future<void> upsert(ZfaOutboxEntry entry) => _outboxUpsert(this, entry);

  @override
  Future<ZfaOutboxEntry?> findByKey(
    String entityType,
    Map<String, Object?> entityKeyWire,
  ) => _outboxFindByKey(this, entityType, entityKeyWire);

  @override
  Future<List<ZfaOutboxEntry>> readPending() => _outboxReadPending(this);

  @override
  Future<List<ZfaOutboxEntry>> readDue(int nowMillis, {int? limit}) =>
      _outboxReadDue(this, nowMillis, limit: limit);

  @override
  Future<void> markDelivered(String entryId) =>
      _outboxMarkDelivered(this, entryId);

  @override
  Future<void> stampAttempt(
    Iterable<String> entryIds, {
    required int attemptDelta,
    required int nextRetryAtMillis,
    required String lastError,
  }) => _outboxStampAttempt(
    this,
    entryIds,
    attemptDelta: attemptDelta,
    nextRetryAtMillis: nextRetryAtMillis,
    lastError: lastError,
  );

  @override
  Future<void> compactDelivered() => _outboxCompactDelivered(this);

  // --- cursor (delegating) ---

  @override
  Future<String?> loadCursor() => _cursorLoad(this);

  @override
  Future<void> saveCursor(String cursor) => _cursorSave(this, cursor);

  @override
  Future<void> clearCursor() => _cursorClear(this);

  // --- conditional-write primitive (dispatcher; branches live in their domains) ---

  /// Acquires [record] through the same conditional-write primitive as
  /// [SqliteStoreAdapter.compareAndSet]: the observed durable row decides the
  /// in-Dart check, and the write is guarded by that exact observation in ONE
  /// SQL statement, so two handles on one database can never both win.
  @override
  Future<bool> tryAcquire(Object record, {required int nowMillis}) async {
    _ensureOpen();
    if (record is ZfaTaskRecord) {
      return _taskTryAcquire(this, record, nowMillis);
    }
    if (record is ZfaIdempotencyRecord) {
      return _idempotencyTryAcquire(this, record, nowMillis);
    }
    return false;
  }
}

// --- single-owner lock primitives (top-level, this part) ---

/// Takes the single-owner lock for [file], or throws when a live process
/// holds it.
///
/// The lock file is created EXCLUSIVELY (`O_CREAT|O_EXCL`), so two processes
/// starting together cannot both become owners: whoever loses the create
/// sees the file, and only a lock whose holder is provably gone is removed
/// and retried.
Future<RandomAccessFile> _acquireLock(File lockFile, File file) async {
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

Future<String> _readLockHolder(File lockFile) async {
  try {
    return (await lockFile.readAsString()).trim();
  } on FileSystemException {
    // The lock was removed between the exclusive open and the read.
    return '';
  }
}

AppFailure _lockHeld(File file) {
  return AppFailure.storage(
    message:
        'SqliteDurableStorage.open refused: the single-owner lock is already held for '
        '$file --> fix: close the current handle before '
        'opening another, or remove a stale <file>.lock left by a '
        'crashed process.',
    code: 'storage.lock_held',
  );
}

bool _pidAlive(int pid) {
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
