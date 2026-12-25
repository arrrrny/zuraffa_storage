part of '../sqlite_durable_storage.dart';

// Task/checkpoint domain: the ZfaTaskStorage surface, checkpoint compaction,
// and the conditional task-acquire branch of `tryAcquire`. Every function
// takes the storage and reaches its library-private fields; the shared SQL
// primitives (`_rowWire`, `_putIfUnchanged`, `_decodeWire`, `_append`) live in
// `core.dart`.

Future<void> _taskUpsertTask(
  SqliteDurableStorage s,
  ZfaTaskRecord record,
) async {
  s._ensureOpen();
  s._tasks[record.taskId] = record;
  _noteTerminal(s, record);
  await _append(s, 'task', 'upsert', record.taskId, record.toWire());
}

Future<ZfaTaskRecord?> _taskLoadTask(
  SqliteDurableStorage s,
  String taskId,
) async {
  return s._tasks[taskId];
}

Future<bool> _taskUpdateTaskStatus(
  SqliteDurableStorage s,
  String taskId,
  ZfaTaskStatus status, {
  required String ownerId,
}) async {
  s._ensureOpen();
  final existing = s._tasks[taskId];
  if (existing == null || existing.ownerId != ownerId) return false;
  final updated = existing.copyWith(status: status);
  s._tasks[taskId] = updated;
  _noteTerminal(s, updated);
  await _append(s, 'task', 'upsert', taskId, updated.toWire());
  return true;
}

Future<bool> _taskRenewLease(
  SqliteDurableStorage s, {
  required String taskId,
  required String ownerId,
  required int newLeaseExpiresAtMillis,
}) async {
  s._ensureOpen();
  final existing = s._tasks[taskId];
  if (existing == null ||
      _isTerminal(existing.status) ||
      existing.ownerId != ownerId) {
    return false;
  }
  final renewed = existing.copyWith(
    leaseExpiresAtMillis: newLeaseExpiresAtMillis,
  );
  s._tasks[taskId] = renewed;
  await _append(s, 'task', 'upsert', taskId, renewed.toWire());
  return true;
}

Future<List<ZfaTaskCheckpoint>> _taskLoadCheckpoints(
  SqliteDurableStorage s,
  String taskId,
) async {
  final hits = s._checkpoints.values.where((c) => c.taskId == taskId).toList()
    ..sort((a, b) => a.phaseIndex.compareTo(b.phaseIndex));
  return List<ZfaTaskCheckpoint>.unmodifiable(hits);
}

Future<List<ZfaTaskRecord>> _taskListIncompleteTasks(
  SqliteDurableStorage s,
) async {
  final pending = s._tasks.values.where((t) => !_isTerminal(t.status)).toList()
    ..sort((a, b) => a.taskId.compareTo(b.taskId));
  return List<ZfaTaskRecord>.unmodifiable(pending);
}

Future<List<ZfaTaskRecord>> _taskListDueTasks(
  SqliteDurableStorage s,
  int nowMillis,
) async {
  final due =
      s._tasks.values.where((t) {
        if (t.status != ZfaTaskStatus.waiting) return false;
        final next = t.nextAttemptAtMillis;
        return next != null && next <= nowMillis;
      }).toList()..sort((a, b) {
        final byDue = a.nextAttemptAtMillis!.compareTo(b.nextAttemptAtMillis!);
        return byDue != 0 ? byDue : a.taskId.compareTo(b.taskId);
      });
  return List<ZfaTaskRecord>.unmodifiable(due);
}

Future<bool> _taskRecordAttempt(
  SqliteDurableStorage s, {
  required String taskId,
  required String ownerId,
  required int attemptCount,
  required int? nextAttemptAtMillis,
  required Map<String, Object?> lastFailure,
  required int updatedAtMillis,
}) async {
  s._ensureOpen();
  final existing = s._tasks[taskId];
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
  s._tasks[taskId] = recorded;
  await _append(s, 'task', 'upsert', taskId, recorded.toWire());
  return true;
}

Future<bool> _taskSaveCheckpoint(
  SqliteDurableStorage s,
  ZfaTaskCheckpoint checkpoint, {
  required String ownerId,
}) async {
  s._ensureOpen();
  final task = s._tasks[checkpoint.taskId];
  if (task == null || task.ownerId != ownerId) return false;
  final key = _checkpointKey(checkpoint.taskId, checkpoint.phaseIndex);
  s._checkpoints[key] = checkpoint;
  await _append(s, 'cp', 'upsert', key, checkpoint.toWire());
  return true;
}

Future<void> _taskCompactCompletedBefore(
  SqliteDurableStorage s,
  int maxRetainedCompleted,
) async {
  s._ensureOpen();
  final keepCount = maxRetainedCompleted < 0 ? 0 : maxRetainedCompleted;
  if (s._terminalOrder.length <= keepCount) return;
  final evictCount = s._terminalOrder.length - keepCount;
  final toEvict = s._terminalOrder.sublist(0, evictCount);
  for (final taskId in toEvict) {
    s._tasks.remove(taskId);
    s._checkpoints.removeWhere((key, _) => key.startsWith('$taskId|'));
    await _append(s, 'task', 'evict', taskId, const <String, Object?>{});
  }
  s._terminalOrder.removeRange(0, evictCount);
}

/// The `ZfaTaskRecord` branch of `tryAcquire`: the observed durable row
/// decides the in-Dart check, and the write is guarded by that exact
/// observation in ONE SQL statement (`_putIfUnchanged`), so two handles on one
/// database can never both win.
bool _taskTryAcquire(
  SqliteDurableStorage s,
  ZfaTaskRecord record,
  int nowMillis,
) {
  final observedWire = _rowWire(s, 'tasks', record.taskId);
  ZfaTaskRecord? existing;
  if (observedWire != null) {
    try {
      existing = zfaDecodeTaskRecord(_decodeWire(observedWire)).getOrThrow();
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
    s,
    'tasks',
    record.taskId,
    observedWire,
    acquired.toWire(),
  )) {
    _taskRefreshTask(s, record.taskId);
    return false;
  }
  s._tasks[record.taskId] = acquired;
  _noteTerminal(s, acquired);
  return true;
}

/// Re-reads task [id] into the hot map after a lost acquire race.
void _taskRefreshTask(SqliteDurableStorage s, String id) {
  final wire = _rowWire(s, 'tasks', id);
  if (wire == null) {
    s._tasks.remove(id);
    s._terminalOrder.remove(id);
    return;
  }
  try {
    final task = zfaDecodeTaskRecord(_decodeWire(wire)).getOrThrow();
    s._tasks[id] = task;
    _noteTerminal(s, task);
  } on Object {
    // Keep the last decodable view.
  }
}

void _noteTerminal(SqliteDurableStorage s, ZfaTaskRecord record) {
  final terminal = _isTerminal(record.status);
  s._terminalOrder.remove(record.taskId);
  if (terminal) {
    s._terminalOrder.add(record.taskId);
  }
}

bool _isTerminal(ZfaTaskStatus status) {
  return status == ZfaTaskStatus.completed ||
      status == ZfaTaskStatus.failed ||
      status == ZfaTaskStatus.aborted;
}

String _checkpointKey(String taskId, int phaseIndex) {
  return '$taskId|$phaseIndex';
}
