import 'dart:io';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';
import 'package:zuraffa_sqlite/zuraffa_sqlite.dart';

import 'support/product.dart';

/// One contender in a cross-isolate compare-and-set race.
///
/// The isolate opens its OWN connection to [dbPath] (a connection is not
/// sendable), announces itself through [readyPath], waits for the parent's
/// [goPath] barrier, then races [attempts] CAS calls. It answers how many it
/// won and the name of its winning value.
///
/// [replaceId] null runs an insert race (every contender predicates on an
/// absent key); non-null runs a replace race on that stored key, each
/// contender predicate-accepting the same seeded value and building its own
/// replacement.
Future<({int wins, String? won})> _contend({
  required String dbPath,
  required String readyPath,
  required String goPath,
  required int seed,
  required String? replaceId,
  required int attempts,
}) {
  return Isolate.run(() async {
    final db = sqlite3.open(dbPath);
    db.execute('PRAGMA busy_timeout = 30000;');
    final adapter = SqliteStoreAdapter<Product>(
      ZfaStore(
        registry: ZfaTypeRegistry(<ZorphyEntityDescriptor>[Product.descriptor]),
      ),
      Product.descriptor,
      rows: SqliteStoreRows(database: db),
    );
    try {
      File(readyPath).writeAsStringSync('ready');
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (!File(goPath).existsSync()) {
        if (DateTime.now().isAfter(deadline)) {
          throw StateError('barrier timed out');
        }
        sleep(const Duration(milliseconds: 2));
      }

      final id = replaceId ?? 'p-insert';
      final before = replaceId == null
          ? null
          : Product.fromTrusted(id: replaceId, name: 'before', price: 0.5);
      final key = Product.descriptor.zfaPrincipalKeyOf(
        before ?? Product.fromTrusted(id: id, name: 'seed', price: 0.5),
      );
      var wins = 0;
      String? won;
      for (var attempt = 0; attempt < attempts; attempt++) {
        final candidate = Product.fromTrusted(
          id: id,
          name: 'contender-$seed-$attempt',
          price: seed + attempt + 0.25,
        );
        final result = await adapter.compareAndSet(
          key,
          (current) => replaceId == null ? current == null : current == before,
          (current) => candidate,
        );
        switch (result) {
          case Ok(:final value):
            if (value != null) {
              wins++;
              won = value.name;
            }
          case Err(:final failure):
            throw StateError('compareAndSet failed: ${failure.message}');
        }
      }
      return (wins: wins, won: won);
    } finally {
      db.close();
    }
  });
}

void main() {
  late Directory scratch;
  late String dbPath;

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('zuraffa_sqlite_cas_');
    dbPath = '${scratch.path}/cas.db';
    final db = sqlite3.open(dbPath);
    db.execute('PRAGMA journal_mode = WAL;');
    db.close();
  });

  tearDown(() {
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  });

  Future<List<({int wins, String? won})>> race({
    String? replaceId,
    int attempts = 25,
  }) async {
    final ready = <String>[];
    final goPath = '${scratch.path}/go';
    final contenders = <Future<({int wins, String? won})>>[];
    for (var seed = 0; seed < 2; seed++) {
      final readyPath = '${scratch.path}/ready-$seed';
      ready.add(readyPath);
      contenders.add(
        _contend(
          dbPath: dbPath,
          readyPath: readyPath,
          goPath: goPath,
          seed: seed,
          replaceId: replaceId,
          attempts: attempts,
        ),
      );
    }
    // Both isolates are up and hold their own connection before the race
    // starts, so the two contenders really overlap.
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (!ready.every((path) => File(path).existsSync())) {
      if (DateTime.now().isAfter(deadline)) {
        fail('contenders did not become ready');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    File(goPath).writeAsStringSync('go');
    return Future.wait(contenders);
  }

  Future<Product?> stored(String id) async {
    final db = sqlite3.open(dbPath);
    final adapter = SqliteStoreAdapter<Product>(
      ZfaStore(
        registry: ZfaTypeRegistry(<ZorphyEntityDescriptor>[Product.descriptor]),
      ),
      Product.descriptor,
      rows: SqliteStoreRows(database: db),
    );
    try {
      await adapter.load();
      final key = Product.descriptor.zfaPrincipalKeyOf(
        Product.fromTrusted(id: id, name: 'probe', price: 0),
      );
      final result = await adapter.read(key);
      return result.valueOrNull;
    } finally {
      await adapter.dispose();
      db.close();
    }
  }

  test('two isolates racing an insert: exactly one wins', () async {
    final results = await race();
    final winners = results.fold<int>(0, (sum, result) => sum + result.wins);
    expect(winners, 1, reason: 'exactly one isolate may win the insert');
    final won = results.firstWhere((result) => result.won != null).won;
    expect(won, isNotNull);
    expect(
      (await stored('p-insert'))?.name,
      won,
      reason: 'the stored row is the winner value',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('two isolates racing a replace: exactly one wins', () async {
    final seedDb = sqlite3.open(dbPath);
    try {
      final seedAdapter = SqliteStoreAdapter<Product>(
        ZfaStore(
          registry: ZfaTypeRegistry(<ZorphyEntityDescriptor>[
            Product.descriptor,
          ]),
        ),
        Product.descriptor,
        rows: SqliteStoreRows(database: seedDb),
      );
      await seedAdapter.upsert(
        Product.fromTrusted(id: 'p-replace', name: 'before', price: 0.5),
      );
    } finally {
      seedDb.close();
    }

    final results = await race(replaceId: 'p-replace');
    final winners = results.fold<int>(0, (sum, result) => sum + result.wins);
    expect(winners, 1, reason: 'exactly one isolate may win the replace');
    final won = results.firstWhere((result) => result.won != null).won;
    expect(
      (await stored('p-replace'))?.name,
      won,
      reason: 'the stored row is the winner value',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
