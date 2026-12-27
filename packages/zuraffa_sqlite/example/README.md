# zuraffa_sqlite Example

Complete, offline, self-verifying example covering 100% of the public API surface in `package:zuraffa_sqlite/zuraffa_sqlite.dart` (`REQ-08..REQ-09`).

## Setup, Codegen & Run

```bash
cd packages/zuraffa_sqlite/example
dart pub get
# Generated Zorphy entity (already committed in lib/example_item/):
# dart run zorphy:zorphy_cli create -n ExampleItem -o lib --archetype entity --principal-key id --field id:String --field title:String --field count:int
# dart run build_runner build
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart run --enable-asserts
```

Uses a temporary directory (deleted in `finally`) plus `sqlite3.openInMemory()` for the attach-mode check — zero external services or network access required.

## Feature × Public Surface × Assertion

| REQ | Feature Area | Public Surface | Key Assertions |
| --- | ------------ | -------------- | -------------- |
| REQ-08 | SQLite Durable Storage | `SqliteDurableStorage` | `:memory:` `attach()` mode, single-owner lock (`storage.lock_held`), WAL journal append/commit/compact + cursor, sync outbox enqueue/findByKey/due/retry/ack/compact, idempotency acquire/dedupe/renew/commit/compact, durable tasks + checkpoints, restart durability, idempotent `close()`, and post-close `StateError` |
| REQ-09 | SQLite Store Adapter & Module | `SqliteStoreAdapter`, `SqliteStoreRows`, `ZuraffaSqliteModule` | Registration on `ZfaBootstrapBuilder`, empty `load()`, upsert/repeat-upsert/patch/`compareAndSet`/batch, `SqliteStoreRows` `rows()`/`observe()`/`putIfUnchanged()`, idempotent `stop()` closing live watchers, `start`-after-`stop` guard, and `load()` rehydration across restart |

## Known Gaps & Workarounds

None for `zuraffa_sqlite`.
