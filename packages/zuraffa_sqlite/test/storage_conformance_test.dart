import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/testing.dart';
import 'package:zuraffa_sqlite/zuraffa_sqlite.dart';

import 'support/harness.dart';
import 'support/product.dart';

/// The five shared `zuraffa_core/testing.dart` storage conformance suites,
/// wired against [SqliteDurableStorage] and [SqliteStoreAdapter] over both an
/// in-memory database and a WAL file-backed one.
void main() {
  late Directory scratch;
  var fileSeq = 0;

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('zuraffa_sqlite_');
    fileSeq = 0;
  });

  tearDown(() {
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  });

  String nextPath(String prefix) => '${scratch.path}/$prefix-${fileSeq++}.db';

  // ---------------------------------------------------------------------
  // Durable storages: in-memory (a caller-owned Database) and WAL file-backed.
  // ---------------------------------------------------------------------
  group('SqliteDurableStorage (in-memory)', () {
    Future<Database> createBackingStore() async {
      final db = sqlite3.openInMemory();
      addTearDown(db.dispose);
      return db;
    }

    Future<SqliteDurableStorage> openHandle(Database db) async {
      final storage = await SqliteDurableStorage.attach(db);
      addTearDown(storage.close);
      return storage;
    }

    Future<void> closeHandle(Object handle) async {
      if (handle is SqliteDurableStorage) await handle.close();
    }

    group('ZfaTaskStorage', () {
      runTaskStorageConformanceSuite<Database>(
        harness: harness,
        createBackingStore: createBackingStore,
        openHandle: openHandle,
        closeHandle: closeHandle,
      );
    });

    group('ZfaIdempotencyStorage', () {
      runIdempotencyStorageConformanceSuite<Database>(
        harness: harness,
        createBackingStore: createBackingStore,
        openHandle: openHandle,
        closeHandle: closeHandle,
      );
    });

    group('ZfaJournalStorage', () {
      runJournalStorageConformanceSuite<Database>(
        harness: harness,
        createBackingStore: createBackingStore,
        openHandle: openHandle,
        closeHandle: closeHandle,
      );
    });

    group('ZfaOutboxStorage', () {
      runOutboxStorageConformanceSuite<Database>(
        harness: harness,
        createBackingStore: createBackingStore,
        openHandle: openHandle,
        closeHandle: closeHandle,
      );
    });
  });

  group('SqliteDurableStorage (WAL file-backed)', () {
    Future<String> createBackingStore() async {
      final path = nextPath('durable');
      addTearDown(() {
        for (final suffix in <String>['', '-wal', '-shm', '.lock']) {
          final file = File('$path$suffix');
          if (file.existsSync()) file.deleteSync();
        }
      });
      return path;
    }

    Future<SqliteDurableStorage> openHandle(String path) async {
      final storage = await SqliteDurableStorage.open(File(path));
      addTearDown(storage.close);
      return storage;
    }

    Future<void> closeHandle(Object handle) async {
      if (handle is SqliteDurableStorage) await handle.close();
    }

    group('ZfaTaskStorage', () {
      runTaskStorageConformanceSuite<String>(
        harness: harness,
        createBackingStore: createBackingStore,
        openHandle: openHandle,
        closeHandle: closeHandle,
      );
    });

    group('ZfaIdempotencyStorage', () {
      runIdempotencyStorageConformanceSuite<String>(
        harness: harness,
        createBackingStore: createBackingStore,
        openHandle: openHandle,
        closeHandle: closeHandle,
      );
    });

    group('ZfaJournalStorage', () {
      runJournalStorageConformanceSuite<String>(
        harness: harness,
        createBackingStore: createBackingStore,
        openHandle: openHandle,
        closeHandle: closeHandle,
      );
    });

    group('ZfaOutboxStorage', () {
      runOutboxStorageConformanceSuite<String>(
        harness: harness,
        createBackingStore: createBackingStore,
        openHandle: openHandle,
        closeHandle: closeHandle,
      );
    });
  });

  // ---------------------------------------------------------------------
  // Store adapter: in-memory and WAL file-backed.
  // ---------------------------------------------------------------------
  Product product(int seed) => Product.fromTrusted(
    id: 'p-$seed',
    name: 'product-$seed',
    price: seed + 0.5,
  );
  ZorphyPatch<Product> patch(Product entity) =>
      ProductPatch(name: PatchValue.set('${entity.name}-patched'));
  ZorphyFilter<Product> filter(Product entity) =>
      ProductFields.name.equals(entity.name);

  ZfaStore newStore() => ZfaStore(
    registry: ZfaTypeRegistry(<ZorphyEntityDescriptor>[Product.descriptor]),
  );

  group('SqliteStoreAdapter (in-memory)', () {
    SqliteStoreAdapter<Product> createAdapter() {
      final db = sqlite3.openInMemory();
      addTearDown(db.dispose);
      return SqliteStoreAdapter<Product>(
        newStore(),
        Product.descriptor,
        rows: SqliteStoreRows(database: db),
      );
    }

    runStoreAdapterConformanceSuite<Product>(
      harness: harness,
      createAdapter: createAdapter,
      buildEntity: product,
      buildPatch: patch,
      buildFilter: filter,
    );
  });

  group('SqliteStoreAdapter (WAL file-backed)', () {
    SqliteStoreAdapter<Product> createAdapter() {
      final db = sqlite3.open(nextPath('store'));
      db.execute('PRAGMA journal_mode = WAL;');
      addTearDown(db.dispose);
      return SqliteStoreAdapter<Product>(
        newStore(),
        Product.descriptor,
        rows: SqliteStoreRows(database: db),
      );
    }

    runStoreAdapterConformanceSuite<Product>(
      harness: harness,
      createAdapter: createAdapter,
      buildEntity: product,
      buildPatch: patch,
      buildFilter: filter,
    );
  });
}
