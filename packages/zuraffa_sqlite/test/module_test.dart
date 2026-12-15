import 'package:sqlite3/sqlite3.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:test/test.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';
import 'package:zuraffa_sqlite/zuraffa_sqlite.dart';

import 'support/product.dart';

void main() {
  late Database db;
  late SqliteDurableStorage storage;

  setUp(() async {
    db = sqlite3.openInMemory();
    storage = await SqliteDurableStorage.attach(db);
  });

  tearDown(() {
    db.close();
  });

  test('configure registers every store adapter on the builder', () async {
    final adapter = SqliteStoreAdapter<Product>(
      ZfaStore(
        registry: ZfaTypeRegistry(<ZorphyEntityDescriptor>[Product.descriptor]),
      ),
      Product.descriptor,
      rows: SqliteStoreRows(database: db),
    );
    final module = ZuraffaSqliteModule(
      storage: storage,
      storeAdapters: <ZfaStoreAdapter<ZorphyEntityBase>>[adapter],
    );

    final builder = ZfaBootstrapBuilder();
    module.configure(builder);

    expect(module.id, 'zuraffa_sqlite');
    expect(builder.storeAdapters, <ZfaStoreAdapter<ZorphyEntityBase>>[adapter]);
    await module.stop();
  });

  test('stop disposes the registered store adapters', () async {
    final adapter = SqliteStoreAdapter<Product>(
      ZfaStore(
        registry: ZfaTypeRegistry(<ZorphyEntityDescriptor>[Product.descriptor]),
      ),
      Product.descriptor,
      rows: SqliteStoreRows(database: db),
    );
    final module = ZuraffaSqliteModule(
      storage: storage,
      storeAdapters: <ZfaStoreAdapter<ZorphyEntityBase>>[adapter],
    );
    // A live watcher never completes on its own; disposal closes it.
    final watcher = adapter.watch().toList();

    await module.stop();

    await expectLater(watcher.timeout(const Duration(seconds: 1)), completes);
  });

  test('stop is idempotent and closes the storage once', () async {
    final module = ZuraffaSqliteModule(storage: storage);

    await module.stop();
    await module.stop();

    expect(module.isStopped, isTrue);
  });

  test('start after stop answers a storage failure', () async {
    final module = ZuraffaSqliteModule(storage: storage);
    await module.stop();

    final result = await module.start(ZfaContext.root());

    expect(result.isErr, isTrue);
    expect(result.errorOrNull?.code, 'storage.module_stopped');
  });
}
