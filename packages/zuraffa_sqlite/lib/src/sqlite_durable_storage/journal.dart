part of '../sqlite_durable_storage.dart';

// Journal + cursor domain: the ZfaJournalStorage surface, WAL compaction, and
// the pull cursor. Every function takes the storage and reaches its
// library-private fields; the shared SQL primitives (`_append`, `_rewrite`)
// live in `core.dart`.

Future<void> _journalAppend(SqliteDurableStorage s, ZfaWalRecord record) async {
  s._ensureOpen();
  if (record.sequence > s._walMaxSequence) {
    s._walMaxSequence = record.sequence;
  }
  s._journal[record.recordId] = record;
  await _append(s, 'wal', 'upsert', record.recordId, record.toWire());
}

/// Marks [recordId] committed, keeping every other field of the record.
///
/// [commitMetadata] is accepted for the [ZfaJournalStorage] contract but is
/// NOT persisted: [ZfaWalRecord] has no field for it, so the committed
/// record is rebuilt from the stored one alone. Callers must not assume it
/// round-trips through [readAll].
Future<void> _journalMarkCommitted(
  SqliteDurableStorage s,
  String recordId, {
  Map<String, Object?>? commitMetadata,
}) async {
  s._ensureOpen();
  final existing = s._journal[recordId];
  if (existing == null) return;
  final committed = existing.copyWith(status: ZfaWalStatus.committed);
  s._journal[recordId] = committed;
  await _append(s, 'wal', 'upsert', recordId, committed.toWire());
}

Future<List<ZfaWalRecord>> _journalReadUncommitted(
  SqliteDurableStorage s,
) async {
  return _journalOrdered(s)
      .where((r) => r.status == ZfaWalStatus.pending)
      .toList(growable: false);
}

Future<List<ZfaWalRecord>> _journalReadAll(SqliteDurableStorage s) async {
  return List<ZfaWalRecord>.unmodifiable(_journalOrdered(s));
}

Future<void> _journalCompactThrough(
  SqliteDurableStorage s,
  int sequenceNumber,
) async {
  s._ensureOpen();
  final doomed = s._journal.values
      .where((r) => r.sequence <= sequenceNumber)
      .map((r) => r.recordId)
      .toList();
  for (final recordId in doomed) {
    s._journal.remove(recordId);
  }
  await _rewrite(s);
}

Future<int> _journalMaxSequence(SqliteDurableStorage s) async {
  return s._walMaxSequence;
}

List<ZfaWalRecord> _journalOrdered(SqliteDurableStorage s) {
  final records = s._journal.values.toList()
    ..sort((a, b) => a.sequence.compareTo(b.sequence));
  return records;
}

// --- cursor ---

/// The base the last committed pull advanced to, or `null` when no pull has committed one.
Future<String?> _cursorLoad(SqliteDurableStorage s) async {
  return s._cursor;
}

/// Commits [cursor] as the base the next pull advances from, ahead of the call returning.
Future<void> _cursorSave(SqliteDurableStorage s, String cursor) async {
  s._ensureOpen();
  s._cursor = cursor;
  await _append(
    s,
    'cursor',
    'save',
    SqliteDurableStorage._cursorRecordId,
    <String, Object?>{'cursor': cursor},
  );
}

/// Clears the stored cursor, so the next pull asks for the whole remote state.
Future<void> _cursorClear(SqliteDurableStorage s) async {
  s._ensureOpen();
  s._cursor = null;
  await _append(
    s,
    'cursor',
    'clear',
    SqliteDurableStorage._cursorRecordId,
    const <String, Object?>{},
  );
}
