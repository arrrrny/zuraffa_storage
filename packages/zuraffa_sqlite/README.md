# zuraffa_sqlite

Native SQLite durable adapters for the Zuraffa v8 kernel.

This is the companion package that carries the `package:sqlite3` (FFI)
dependency, so `package:zuraffa_core` and the generated `package:zuraffa`
facade stay pure Dart.

## What it provides

- `SqliteDurableStorage` — the `ZfaJournalStorage`, `ZfaOutboxStorage`,
  `ZfaIdempotencyStorage` and `ZfaTaskStorage` seams over one WAL-mode SQLite
  database.
- `SqliteStoreAdapter<T>` and `SqliteStoreRows` — a `ZfaStoreAdapter<T>` whose
  rows are committed to SQLite and rehydrated on `load()`.
- `ZuraffaSqliteModule` — a `ZfaModule` that registers the store adapters on
  `ZfaBootstrapBuilder` and closes the database handle idempotently in
  `stop()`.

## Install

```bash
dart pub add zuraffa_sqlite
```

## Development

```bash
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart test -j 2
```
