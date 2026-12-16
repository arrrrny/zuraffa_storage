import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';
import 'package:zuraffa_sqlite/zuraffa_sqlite.dart';

import 'support/product.dart';

/// The error paths the shared conformance suites do not reach: a closed
/// storage, a stale/corrupt/hheld owner lock, and a store adapter whose row
/// write fails after the hot store already changed.
void main() {
  late Directory scratch;

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('zuraffa_sqlite_guard_');
  });

  tearDown(() {
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  });

  group('SqliteDurableStorage after close', () {
    test('an attached storage refuses mutations once closed', () async {
      final db = sqlite3.openInMemory();
      addTearDown(db.close);
      final storage = await SqliteDurableStorage.attach(db);
      await storage.close();

      await expectLater(storage.saveCursor('cursor'), throwsStateError);
      await expectLater(
        storage.upsertTask(
          ZfaTaskRecord.fromTrusted(
            taskId: 't-1',
            taskName: 'task',
            taskVersion: 1,
            status: ZfaTaskStatus.running,
            initialWireInput: const <String, Object?>{},
            ownerId: 'owner',
            leaseExpiresAtMillis: 0,
          ),
        ),
        throwsStateError,
      );
    });
  });

  group('SqliteDurableStorage lock', () {
    test('a corrupt lock file does not wedge open', () async {
      final path = '${scratch.path}/corrupt.db';
      await File('$path.lock').writeAsString('not-a-pid');

      final storage = await SqliteDurableStorage.open(File(path));
      await storage.close();
    });

    test('a live holder refuses a second open', () async {
      final path = '${scratch.path}/held.db';
      await File('$path.lock').writeAsString('$pid');

      await expectLater(
        SqliteDurableStorage.open(File(path)),
        throwsA(
          isA<AppFailure>().having((f) => f.code, 'code', 'storage.lock_held'),
        ),
      );
    });

    test('a stale holder is taken over', () async {
      final path = '${scratch.path}/stale.db';
      // A pid no process can own: the lock is stale, not held.
      await File('$path.lock').writeAsString('-1');

      final storage = await SqliteDurableStorage.open(File(path));
      await storage.close();
    });
  });

  group('SqliteStoreAdapter persistence failure', () {
    late Database db;
    late SqliteStoreAdapter<Product> adapter;

    setUp(() {
      db = sqlite3.openInMemory();
      adapter = SqliteStoreAdapter<Product>(
        ZfaStore(
          registry: ZfaTypeRegistry(<ZorphyEntityDescriptor>[
            Product.descriptor,
          ]),
        ),
        Product.descriptor,
        rows: SqliteStoreRows(database: db),
      );
      db.execute(
        'CREATE TRIGGER refuse_p1 BEFORE INSERT ON store_rows '
        "WHEN NEW.key = '\"p-1\"' BEGIN SELECT RAISE(ABORT, 'disk on fire'); "
        'END;',
      );
    });

    tearDown(() => db.close());

    Product product(String id, double price) =>
        Product.fromTrusted(id: id, name: 'product-$id', price: price);

    test('a failed upsert leaves the hot store untouched', () async {
      final result = await adapter.upsert(product('p-1', 1.5));

      expect(result.isErr, isTrue);
      expect(adapter.query().all(), isEmpty);
    });

    test('a failed batch flush rolls the hot store back', () async {
      final kept = product('p-0', 0.5);
      expect((await adapter.upsert(kept)).isOk, isTrue);

      final result = await adapter.batch((batch) {
        batch.upsert(Product.descriptor, product('p-1', 1.5));
      });

      expect(result.isErr, isTrue);
      expect(adapter.query().all().map((e) => e.id), <String>['p-0']);
    });
  });

  group('SqliteDurableStorage conditional acquire', () {
    test('two handles on one database: only one tryAcquire wins', () async {
      final db = sqlite3.openInMemory();
      addTearDown(db.close);
      final first = await SqliteDurableStorage.attach(db);
      final second = await SqliteDurableStorage.attach(db);
      addTearDown(first.close);
      addTearDown(second.close);

      ZfaTaskRecord candidate(String owner) => ZfaTaskRecord.fromTrusted(
        taskId: 't-race',
        taskName: 'task',
        taskVersion: 1,
        status: ZfaTaskStatus.running,
        initialWireInput: const <String, Object?>{},
        ownerId: owner,
        leaseExpiresAtMillis: 60000,
      );

      final firstWon = await first.tryAcquire(
        candidate('owner-a'),
        nowMillis: 0,
      );
      final secondWon = await second.tryAcquire(
        candidate('owner-b'),
        nowMillis: 0,
      );

      expect(firstWon, isTrue);
      expect(
        secondWon,
        isFalse,
        reason: 'a second handle must not win the same live lease',
      );
      expect((await first.loadTask('t-race'))!.ownerId, 'owner-a');
    });
  });
}
