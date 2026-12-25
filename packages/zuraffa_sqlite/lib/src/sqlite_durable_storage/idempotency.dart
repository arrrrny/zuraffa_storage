part of '../sqlite_durable_storage.dart';

// Idempotency domain: the ZfaIdempotencyStorage surface, expired-record
// compaction, and the conditional idempotency-acquire branch of `tryAcquire`.
// Every function takes the storage and reaches its library-private fields; the
// shared SQL primitives (`_rowWire`, `_putIfUnchanged`, `_decodeWire`,
// `_append`) live in `core.dart`.

Future<ZfaIdempotencyRecord?> _idemLoad(
  SqliteDurableStorage s,
  String requestId,
) async {
  return s._idempotency[requestId];
}

Future<bool> _idemRenew(
  SqliteDurableStorage s, {
  required String requestId,
  required String ownerId,
  required int newLeaseExpiresAtMillis,
}) async {
  s._ensureOpen();
  final existing = s._idempotency[requestId];
  if (existing == null ||
      existing.status != ZfaIdempotencyStatus.inFlight ||
      existing.ownerId != ownerId) {
    return false;
  }
  final renewed = existing.copyWith(
    leaseExpiresAtMillis: newLeaseExpiresAtMillis,
  );
  s._idempotency[requestId] = renewed;
  await _append(s, 'idem', 'upsert', requestId, renewed.toWire());
  return true;
}

Future<void> _idemCommit(
  SqliteDurableStorage s,
  ZfaIdempotencyRecord record,
) async {
  s._ensureOpen();
  s._idempotency[record.requestId] = record;
  await _append(s, 'idem', 'upsert', record.requestId, record.toWire());
}

Future<void> _idemRelease(
  SqliteDurableStorage s,
  String requestId, {
  required String ownerId,
}) async {
  s._ensureOpen();
  final existing = s._idempotency[requestId];
  if (existing == null ||
      existing.status != ZfaIdempotencyStatus.inFlight ||
      existing.ownerId != ownerId) {
    return;
  }
  s._idempotency.remove(requestId);
  await _append(s, 'idem', 'delete', requestId, const <String, Object?>{});
}

Future<int> _idemCompactExpired(
  SqliteDurableStorage s, {
  required int beforeMillis,
}) async {
  s._ensureOpen();
  final doomed = <String>[];
  for (final entry in s._idempotency.entries) {
    final record = entry.value;
    if (record.status == ZfaIdempotencyStatus.committed &&
        record.completedAtMillis != null &&
        record.completedAtMillis! < beforeMillis) {
      doomed.add(entry.key);
    }
  }
  for (final requestId in doomed) {
    s._idempotency.remove(requestId);
    await _append(s, 'idem', 'delete', requestId, const <String, Object?>{});
  }
  return doomed.length;
}

/// The `ZfaIdempotencyRecord` branch of `tryAcquire`: a committed or
/// replay-unsafe record, or one still inside its lease, is not acquirable; the
/// write is guarded by the observed wire in ONE SQL statement, so two handles
/// on one database can never both win.
bool _idempotencyTryAcquire(
  SqliteDurableStorage s,
  ZfaIdempotencyRecord record,
  int nowMillis,
) {
  final observedWire = _rowWire(s, 'idempotency', record.requestId);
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
    s,
    'idempotency',
    record.requestId,
    observedWire,
    record.toWire(),
  )) {
    _idempotencyRefresh(s, record.requestId);
    return false;
  }
  s._idempotency[record.requestId] = record;
  return true;
}

/// Re-reads idempotency record [id] into the hot map after a lost race.
void _idempotencyRefresh(SqliteDurableStorage s, String id) {
  final wire = _rowWire(s, 'idempotency', id);
  if (wire == null) {
    s._idempotency.remove(id);
    return;
  }
  try {
    s._idempotency[id] = ZfaIdempotencyRecord.fromWire(_decodeWire(wire))
        .getOrThrow();
  } on Object {
    // Keep the last decodable view.
  }
}
