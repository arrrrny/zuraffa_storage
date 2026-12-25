part of '../sqlite_durable_storage.dart';

// The storage engine: the committed SQL write path (`_append`), the
// replay/apply paths (`_replay`/`_apply`), the full rewrite (`_rewrite`), the
// schema creation, and the raw row primitives (`_rowWire`, `_putIfUnchanged`,
// `_decodeWire`). Every function takes the storage and reaches its
// library-private fields; the domain helpers it calls (`_noteTerminal`,
// `_indexOutboxEntry`, `_dropOutboxKey`) live in the domain parts.

Future<void> _append(
  SqliteDurableStorage s,
  String kind,
  String op,
  String id,
  Map<String, Object?> wire,
) async {
  final encoded = jsonEncode(wire);
  switch (kind) {
    case 'task':
      if (op == 'evict') {
        s._db.execute('DELETE FROM tasks WHERE id = ?', <Object?>[id]);
        // The task's checkpoint rows are keyed `$id|<phaseIndex>` and `_apply`
        // drops them too: leaving them in the table would replay them back into
        // _checkpoints on the next open and grow the table without bound.
        // substr, not LIKE: task ids may contain `%` or `_`.
        s._db.execute(
          'DELETE FROM checkpoints WHERE substr(id, 1, ?) = ?',
          <Object?>[id.length + 1, '$id|'],
        );
        return;
      }
      s._db.execute(
        'INSERT OR REPLACE INTO tasks (id, wire) VALUES (?, ?)',
        <Object?>[id, encoded],
      );
    case 'cp':
      s._db.execute(
        'INSERT OR REPLACE INTO checkpoints (id, wire) VALUES (?, ?)',
        <Object?>[id, encoded],
      );
    case 'idem':
      if (op == 'delete') {
        s._db.execute('DELETE FROM idempotency WHERE id = ?', <Object?>[id]);
        return;
      }
      s._db.execute(
        'INSERT OR REPLACE INTO idempotency (id, wire) VALUES (?, ?)',
        <Object?>[id, encoded],
      );
    case 'wal':
      s._db.execute(
        'INSERT OR REPLACE INTO journal (id, wire) VALUES (?, ?)',
        <Object?>[id, encoded],
      );
    case 'out':
      if (op == 'deliver') {
        s._db.execute('UPDATE outbox SET delivered = 1 WHERE id = ?', <Object?>[
          id,
        ]);
        return;
      }
      s._db.execute(
        'INSERT OR REPLACE INTO outbox (id, wire, delivered) VALUES (?, ?, 0)',
        <Object?>[id, encoded],
      );
    case 'cursor':
      // A cleared cursor is a row DELETED, not a row holding `null`: the next
      // open must replay "no committed base", and an empty wire map cannot spell
      // that without a second sentinel this engine would have to decode.
      if (op == 'clear') {
        s._db.execute('DELETE FROM cursor WHERE id = ?', <Object?>[id]);
        return;
      }
      s._db.execute(
        'INSERT OR REPLACE INTO cursor (id, wire) VALUES (?, ?)',
        <Object?>[id, encoded],
      );
  }
}

Future<void> _replay(SqliteDurableStorage s) async {
  final skipped = <String>[];
  for (final row in s._db.select('SELECT id, wire FROM tasks ORDER BY rowid')) {
    try {
      _apply(
        s,
        'task',
        'upsert',
        row['id']! as String,
        _decodeWire(row['wire']! as String),
      );
    } on Object catch (error) {
      skipped.add('tasks ${row['id']}: $error');
    }
  }
  for (final row in s._db.select(
    'SELECT id, wire FROM checkpoints ORDER BY rowid',
  )) {
    try {
      _apply(
        s,
        'cp',
        'upsert',
        row['id']! as String,
        _decodeWire(row['wire']! as String),
      );
    } on Object catch (error) {
      skipped.add('checkpoints ${row['id']}: $error');
    }
  }
  for (final row in s._db.select(
    'SELECT id, wire FROM idempotency ORDER BY rowid',
  )) {
    try {
      _apply(
        s,
        'idem',
        'upsert',
        row['id']! as String,
        _decodeWire(row['wire']! as String),
      );
    } on Object catch (error) {
      skipped.add('idempotency ${row['id']}: $error');
    }
  }
  for (final row in s._db.select(
    'SELECT id, wire FROM journal ORDER BY rowid',
  )) {
    try {
      _apply(
        s,
        'wal',
        'upsert',
        row['id']! as String,
        _decodeWire(row['wire']! as String),
      );
    } on Object catch (error) {
      skipped.add('journal ${row['id']}: $error');
    }
  }
  for (final row in s._db.select(
    'SELECT id, wire, delivered FROM outbox ORDER BY rowid',
  )) {
    final id = row['id']! as String;
    try {
      _apply(s, 'out', 'upsert', id, _decodeWire(row['wire']! as String));
    } on Object catch (error) {
      skipped.add('outbox $id: $error');
      continue;
    }
    if ((row['delivered']! as int) != 0) {
      _apply(s, 'out', 'deliver', id, const <String, Object?>{});
    }
  }
  for (final row in s._db.select(
    'SELECT id, wire FROM cursor ORDER BY rowid',
  )) {
    try {
      _apply(
        s,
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
  s._walMaxSequence = s._journal.values.fold<int>(
    0,
    (max, r) => r.sequence > max ? r.sequence : max,
  );
}

Future<void> _rewrite(SqliteDurableStorage s) async {
  s._db.execute('BEGIN IMMEDIATE');
  try {
    s._db.execute('DELETE FROM tasks');
    s._db.execute('DELETE FROM checkpoints');
    s._db.execute('DELETE FROM idempotency');
    s._db.execute('DELETE FROM journal');
    s._db.execute('DELETE FROM outbox');
    s._db.execute('DELETE FROM cursor');
    for (final e in s._tasks.entries) {
      s._db.execute(
        'INSERT OR REPLACE INTO tasks (id, wire) VALUES (?, ?)',
        <Object?>[e.key, jsonEncode(e.value.toWire())],
      );
    }
    for (final e in s._checkpoints.entries) {
      s._db.execute(
        'INSERT OR REPLACE INTO checkpoints (id, wire) VALUES (?, ?)',
        <Object?>[e.key, jsonEncode(e.value.toWire())],
      );
    }
    for (final e in s._idempotency.entries) {
      s._db.execute(
        'INSERT OR REPLACE INTO idempotency (id, wire) VALUES (?, ?)',
        <Object?>[e.key, jsonEncode(e.value.toWire())],
      );
    }
    for (final e in s._journal.entries) {
      s._db.execute(
        'INSERT OR REPLACE INTO journal (id, wire) VALUES (?, ?)',
        <Object?>[e.key, jsonEncode(e.value.toWire())],
      );
    }
    for (final e in s._outbox.entries) {
      s._db.execute(
        'INSERT OR REPLACE INTO outbox (id, wire, delivered) VALUES (?, ?, ?)',
        <Object?>[
          e.key,
          jsonEncode(e.value.toWire()),
          s._delivered.contains(e.key) ? 1 : 0,
        ],
      );
    }
    final cursor = s._cursor;
    if (cursor != null) {
      s._db.execute(
        'INSERT OR REPLACE INTO cursor (id, wire) VALUES (?, ?)',
        <Object?>[
          SqliteDurableStorage._cursorRecordId,
          jsonEncode(<String, Object?>{'cursor': cursor}),
        ],
      );
    }
    s._db.execute('COMMIT');
  } on Object {
    s._db.execute('ROLLBACK');
    rethrow;
  }
}

void _createTables(SqliteDurableStorage s) {
  s._db.execute(
    'CREATE TABLE IF NOT EXISTS tasks ('
    'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
  );
  s._db.execute(
    'CREATE TABLE IF NOT EXISTS checkpoints ('
    'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
  );
  s._db.execute(
    'CREATE TABLE IF NOT EXISTS idempotency ('
    'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
  );
  s._db.execute(
    'CREATE TABLE IF NOT EXISTS journal ('
    'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
  );
  s._db.execute(
    'CREATE TABLE IF NOT EXISTS outbox ('
    'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL, '
    'delivered INTEGER NOT NULL DEFAULT 0)',
  );
  s._db.execute(
    'CREATE TABLE IF NOT EXISTS cursor ('
    'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
  );
}

/// The exact stored wire text of the row [id] in [table], or `null`.
String? _rowWire(SqliteDurableStorage s, String table, String id) {
  final rows = s._db.select('SELECT wire FROM $table WHERE id = ?', <Object?>[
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
  SqliteDurableStorage s,
  String table,
  String id,
  String? expectedWire,
  Map<String, Object?> wire,
) {
  final encoded = jsonEncode(wire);
  final ResultSet changed;
  if (expectedWire == null) {
    changed = s._db.select(
      'INSERT INTO $table (id, wire) VALUES (?, ?) '
      'ON CONFLICT(id) DO NOTHING '
      'RETURNING id',
      <Object?>[id, encoded],
    );
  } else {
    changed = s._db.select(
      'UPDATE $table SET wire = ? WHERE id = ? AND wire = ? RETURNING id',
      <Object?>[encoded, id, expectedWire],
    );
  }
  return changed.isNotEmpty;
}

Map<String, Object?> _decodeWire(String encoded) {
  final decoded = jsonDecode(encoded);
  return Map<String, Object?>.from(decoded as Map<Object?, Object?>);
}

void _apply(
  SqliteDurableStorage s,
  String kind,
  String op,
  String id,
  Map<String, Object?> wire,
) {
  switch (kind) {
    case 'task':
      if (op == 'evict') {
        s._tasks.remove(id);
        s._terminalOrder.remove(id);
        s._checkpoints.removeWhere((key, _) => key.startsWith('$id|'));
        return;
      }
      if (op == 'status') {
        final existing = s._tasks[id];
        if (existing != null) {
          final status = ZfaTaskStatus.values.byName(wire['status']! as String);
          final updated = existing.copyWith(status: status);
          s._tasks[id] = updated;
          _noteTerminal(s, updated);
        }
        return;
      }
      final task = zfaDecodeTaskRecord(wire).getOrThrow();
      s._tasks[id] = task;
      _noteTerminal(s, task);
    case 'cp':
      s._checkpoints[id] = ZfaTaskCheckpoint.fromWire(wire).getOrThrow();
    case 'idem':
      if (op == 'delete') {
        s._idempotency.remove(id);
        return;
      }
      s._idempotency[id] = ZfaIdempotencyRecord.fromWire(wire).getOrThrow();
    case 'wal':
      s._journal[id] = ZfaWalRecord.fromWire(wire).getOrThrow();
    case 'out':
      if (op == 'deliver') {
        s._delivered.add(id);
        final deliveredEntry = s._outbox[id];
        if (deliveredEntry != null) {
          _dropOutboxKey(s, deliveredEntry);
        }
        return;
      }
      final previousEntry = s._outbox[id];
      if (previousEntry != null) {
        _dropOutboxKey(s, previousEntry);
      }
      final appliedEntry = ZfaOutboxEntry.fromWire(wire).getOrThrow();
      s._outbox[id] = appliedEntry;
      s._delivered.remove(id);
      _indexOutboxEntry(s, appliedEntry);
    case 'cursor':
      s._cursor = op == 'clear' ? null : wire['cursor']! as String;
  }
}
