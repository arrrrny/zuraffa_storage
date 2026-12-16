import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

/// The SQLite-backed row driver a [SqliteStoreAdapter] persists its wire maps
/// through.
///
/// One table holds every collection: `(collection, key, wire)` keyed by the
/// JSON encoding of the principal key, so `1` and `'1'` stay distinct rows.
/// Writes are upserts in place, which keeps first-write order stable for
/// [rows].
final class SqliteStoreRows {
  SqliteStoreRows({required this.database}) {
    database.execute(
      'CREATE TABLE IF NOT EXISTS store_rows ('
      'collection TEXT NOT NULL, '
      'key TEXT NOT NULL, '
      'wire TEXT NOT NULL, '
      'seq INTEGER PRIMARY KEY AUTOINCREMENT, '
      'UNIQUE(collection, key))',
    );
  }

  /// The handle every row of every collection lives in.
  final Database database;

  /// Every row persisted for [collection], in first-write order.
  Future<List<Map<String, Object?>>> rows(String collection) async {
    final rows = database.select(
      'SELECT wire FROM store_rows WHERE collection = ? ORDER BY seq',
      <Object?>[collection],
    );
    return List<Map<String, Object?>>.unmodifiable(<Map<String, Object?>>[
      for (final row in rows) _decodeWire(row['wire']! as String),
    ]);
  }

  /// Persists [row] under [key] in [collection], replacing any row previously
  /// stored under that key.
  Future<void> put(
    String collection,
    Object key,
    Map<String, Object?> row,
  ) async {
    database.execute(
      'INSERT INTO store_rows (collection, key, wire) VALUES (?, ?, ?) '
      'ON CONFLICT(collection, key) DO UPDATE SET wire = excluded.wire',
      <Object?>[collection, jsonEncode(key), jsonEncode(row)],
    );
  }

  /// The exact stored wire text and its decoded row under [key] in
  /// [collection], or `null` when no row is stored there.
  ///
  /// The wire text is returned verbatim so a conditional write can guard on
  /// the very bytes it observed.
  Future<({String wire, Map<String, Object?> row})?> observe(
    String collection,
    Object key,
  ) async {
    final rows = database.select(
      'SELECT wire FROM store_rows WHERE collection = ? AND key = ?',
      <Object?>[collection, jsonEncode(key)],
    );
    if (rows.isEmpty) return null;
    final wire = rows.first['wire']! as String;
    return (wire: wire, row: _decodeWire(wire));
  }

  /// Writes [row] under [key] in [collection] only while the stored wire text
  /// still equals [expectedWire] (an `null` [expectedWire] requires the row to
  /// still be absent), answering whether the write landed.
  ///
  /// The observation check and the write are ONE SQL statement, so two
  /// connections racing on the same key can never both win: the loser's
  /// statement matches no row and writes nothing.
  Future<bool> putIfUnchanged(
    String collection,
    Object key,
    String? expectedWire,
    Map<String, Object?> row,
  ) async {
    final encodedKey = jsonEncode(key);
    final encoded = jsonEncode(row);
    final ResultSet changed;
    if (expectedWire == null) {
      changed = database.select(
        'INSERT INTO store_rows (collection, key, wire) VALUES (?, ?, ?) '
        'ON CONFLICT(collection, key) DO NOTHING '
        'RETURNING seq',
        <Object?>[collection, encodedKey, encoded],
      );
    } else {
      changed = database.select(
        'UPDATE store_rows SET wire = ? '
        'WHERE collection = ? AND key = ? AND wire = ? '
        'RETURNING seq',
        <Object?>[encoded, collection, encodedKey, expectedWire],
      );
    }
    return changed.isNotEmpty;
  }

  /// Persists [row] under [key] in [collection] only while the stored wire
  /// equals [expected] (a `null` [expected] requires the row to be absent),
  /// answering whether the write landed. Run it inside [transaction]: the
  /// check and the write must share one `BEGIN IMMEDIATE` to exclude another
  /// process or isolate racing on the same key.
  Future<bool> compareAndPut(
    String collection,
    Object key,
    Map<String, Object?>? expected,
    Map<String, Object?> row,
  ) async {
    final encodedKey = jsonEncode(key);
    if (expected == null) {
      database.execute(
        'INSERT INTO store_rows (collection, key, wire) VALUES (?, ?, ?) '
        'ON CONFLICT(collection, key) DO NOTHING',
        <Object?>[collection, encodedKey, jsonEncode(row)],
      );
    } else {
      database.execute(
        'UPDATE store_rows SET wire = ? '
        'WHERE collection = ? AND key = ? AND wire = ?',
        <Object?>[
          jsonEncode(row),
          collection,
          encodedKey,
          jsonEncode(expected),
        ],
      );
    }
    return database.updatedRows > 0;
  }

  /// Erases the row stored under [key] in [collection], reporting whether one
  /// was present.
  Future<bool> erase(String collection, Object key) async {
    database.execute(
      'DELETE FROM store_rows WHERE collection = ? AND key = ?',
      <Object?>[collection, jsonEncode(key)],
    );
    return database.updatedRows > 0;
  }

  /// Runs [action] as one SQL transaction: every write it makes commits
  /// together, or none of them does when it throws.
  Future<void> transaction(Future<void> Function() action) async {
    database.execute('BEGIN IMMEDIATE');
    try {
      await action();
      database.execute('COMMIT');
    } on Object {
      database.execute('ROLLBACK');
      rethrow;
    }
  }

  Map<String, Object?> _decodeWire(String encoded) {
    return Map<String, Object?>.from(
      jsonDecode(encoded) as Map<Object?, Object?>,
    );
  }
}
