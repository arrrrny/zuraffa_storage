/// Native SQLite durable adapters for the Zuraffa v8 kernel.
///
/// This is the companion package that carries the `package:sqlite3` (FFI)
/// dependency so `package:zuraffa_core` and the generated `package:zuraffa`
/// facade stay pure Dart.
library;

export 'src/sqlite_durable_storage.dart' show SqliteDurableStorage;
export 'src/sqlite_store_adapter.dart' show SqliteStoreAdapter;
export 'src/sqlite_store_rows.dart' show SqliteStoreRows;
export 'src/zuraffa_sqlite_module.dart' show ZuraffaSqliteModule;
