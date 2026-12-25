part of '../sqlite_durable_storage.dart';

// Outbox domain: the ZfaOutboxStorage surface (enqueue/upsert/findByKey/
// readPending/readDue/markDelivered/stampAttempt/compactDelivered) and the
// entity-key index helpers. Every function takes the storage and reaches its
// library-private fields; the shared SQL primitives (`_append`, `_rewrite`)
// live in `core.dart`.

Future<void> _outboxEnqueue(
  SqliteDurableStorage s,
  ZfaOutboxEntry entry,
) async {
  await _outboxUpsert(s, entry);
}

Future<void> _outboxUpsert(SqliteDurableStorage s, ZfaOutboxEntry entry) async {
  s._ensureOpen();
  final previous = s._outbox[entry.entryId];
  if (previous != null) {
    _dropOutboxKey(s, previous);
  }
  s._outbox[entry.entryId] = entry;
  s._delivered.remove(entry.entryId);
  _indexOutboxEntry(s, entry);
  await _append(s, 'out', 'upsert', entry.entryId, entry.toWire());
}

Future<ZfaOutboxEntry?> _outboxFindByKey(
  SqliteDurableStorage s,
  String entityType,
  Map<String, Object?> entityKeyWire,
) async {
  final entryId =
      s._entryIdByKey[entityType]?[zfaPrincipalKeyWireDigest(entityKeyWire)];
  if (entryId == null) return null;
  return s._outbox[entryId];
}

Future<List<ZfaOutboxEntry>> _outboxReadPending(SqliteDurableStorage s) async {
  final pending =
      s._outbox.values.where((e) => !s._delivered.contains(e.entryId)).toList()
        ..sort((a, b) {
          final byTime = a.createdAtMillis.compareTo(b.createdAtMillis);
          return byTime != 0 ? byTime : a.entryId.compareTo(b.entryId);
        });
  return List<ZfaOutboxEntry>.unmodifiable(pending);
}

Future<List<ZfaOutboxEntry>> _outboxReadDue(
  SqliteDurableStorage s,
  int nowMillis, {
  int? limit,
}) async {
  final due =
      s._outbox.values.where((e) => !s._delivered.contains(e.entryId)).where((
        e,
      ) {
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

Future<void> _outboxMarkDelivered(
  SqliteDurableStorage s,
  String entryId,
) async {
  s._ensureOpen();
  final entry = s._outbox[entryId];
  if (entry == null || !s._delivered.add(entryId)) return;
  _dropOutboxKey(s, entry);
  await _append(s, 'out', 'deliver', entryId, const <String, Object?>{});
}

Future<void> _outboxStampAttempt(
  SqliteDurableStorage s,
  Iterable<String> entryIds, {
  required int attemptDelta,
  required int nextRetryAtMillis,
  required String lastError,
}) async {
  s._ensureOpen();
  for (final entryId in entryIds) {
    final entry = s._outbox[entryId];
    if (entry == null || s._delivered.contains(entryId)) continue;
    final stamped = entry.copyWith(
      attemptCount: entry.attemptCount + attemptDelta,
      nextRetryAtMillis: nextRetryAtMillis,
      lastError: lastError,
    );
    s._outbox[entryId] = stamped;
    await _append(s, 'out', 'upsert', entryId, stamped.toWire());
  }
}

Future<void> _outboxCompactDelivered(SqliteDurableStorage s) async {
  s._ensureOpen();
  s._outbox.removeWhere((id, _) => s._delivered.contains(id));
  s._delivered.clear();
  await _rewrite(s);
}

void _indexOutboxEntry(SqliteDurableStorage s, ZfaOutboxEntry entry) {
  final byKey = s._entryIdByKey[entry.entityType] ??= <String, String>{};
  byKey[zfaPrincipalKeyWireDigest(entry.entityKeyWire)] = entry.entryId;
}

void _dropOutboxKey(SqliteDurableStorage s, ZfaOutboxEntry entry) {
  final byKey = s._entryIdByKey[entry.entityType];
  if (byKey == null) return;
  final digest = zfaPrincipalKeyWireDigest(entry.entityKeyWire);
  if (byKey[digest] == entry.entryId) {
    byKey.remove(digest);
  }
  if (byKey.isEmpty) {
    s._entryIdByKey.remove(entry.entityType);
  }
}
