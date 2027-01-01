---
schema_version: 1
repo: arrrrny/zuraffa_storage
layout: multi-package
primary_package: zuraffa_storage@8.0.0-dev.66
generated_from_commit: 7669a29
existing_example_status: missing
packages:
  - name: zuraffa_storage
    path: .
    kind: dart
    example_dir: example
    entrypoint: example/bin/zuraffa_storage_example.dart
  - name: zuraffa_sqlite
    path: packages/zuraffa_sqlite
    kind: dart
    example_dir: packages/zuraffa_sqlite/example
    entrypoint: packages/zuraffa_sqlite/example/bin/zuraffa_sqlite_example.dart
total_requirements: 9
---

# Example Plan — zuraffa_storage

## 1. Package Mission, Ecosystem Role & Repo Rules

- **Mission**: Optional storage companion workspace for Zuraffa v8 housing two publishable packages: `zuraffa_storage` (S3/MinIO object client, artifact upload hooks, disk-bounded LRU media cache, Zorphy document persistence boundary with migrations/freshness/fault injection) and `zuraffa_sqlite` (native `package:sqlite3` FFI durable adapters for `ZfaStoreAdapter`, WAL journal, sync outbox, idempotency, and durable task store).
- **Ecosystem role**: Companion workspace (`workspace: [packages/zuraffa_sqlite]`) keeping heavy dependencies (`zuraffa_minio`, `sqlite3`) out of `zuraffa_core` (`^8.0.0-dev.58`) and pure-Dart consumers. Both packages declare `zorphy_annotation: ^3.11.4`.
- **Package & barrel inventory**:
  - `zuraffa_storage` (`.`, `8.0.0-dev.66`, Dart SDK `^3.14.0`):
    - `lib/zuraffa_storage.dart` (`package:zuraffa_storage/zuraffa_storage.dart`) — 46 total symbols (34 primary, 2 Zorphy companion parents / 12 companion symbols).
  - `zuraffa_sqlite` (`packages/zuraffa_sqlite`, `8.0.0-dev.66`, Dart SDK `^3.14.0`, `resolution: workspace`):
    - `lib/zuraffa_sqlite.dart` (`package:zuraffa_sqlite/zuraffa_sqlite.dart`) — 4 total symbols (4 primary).
  - CLI executables: none.
- **Mandatory repo rules** (from `AGENTS.md` and `~/.agents/AGENTS.md`):
  - Zorphy/zfa CLI generation rule: never hand-write `$Entity` specs or hand-edit `*.zorphy.dart` files; generate/refresh them via `zorphy` / `build_runner`.
  - Typed failures only: storage and SQLite boundaries convert errors into typed `AppFailure` values (`classifyStorageFailure`, `Result`).
  - Workspace awareness: `packages/zuraffa_sqlite/pubspec.yaml` declares `resolution: workspace`; each package's `example/pubspec.yaml` must stay standalone with `publish_to: none` and local `path:` dependency (`path: ../`).
  - Misfire rule: stop on the first misfire, report it to the owning repo, apply a minimal isolated workaround with a link comment, and log it in Section 6.
  - Test concurrency guard: run `dart test -j 2` when verifying tests; run `scripts/local_ci.sh` or `dart analyze --fatal-infos` + `dart format --output=none --set-exit-if-changed .`.
  - Spelling rule: GitHub owner is `arrrrny` (exactly four `r`s).

## 2. Current Example Audit & Pub.dev Compliance Gap

Both publishable packages currently have **zero Dart example files** and **no `example/pubspec.yaml`**. In addition, `zuraffa_storage/example/README.md` contains a **stale symbol typo**: it references `MinioUploadHook`, whereas the actual exported symbol in `lib/zuraffa_storage.dart` is **`MinIOUploadHook`** (capital `IO`).

| Check | Current State | Required Target | Gap? |
| ----- | ------------- | --------------- | ---- |
| Example directory location (`zuraffa_storage`) | `example/` exists at root | Pub.dev-discoverable `example/` inside `zuraffa_storage` | No |
| Example directory location (`zuraffa_sqlite`) | `packages/zuraffa_sqlite/example/` exists | Pub.dev-discoverable `example/` inside `packages/zuraffa_sqlite` | No |
| `example/pubspec.yaml` (both packages) | Missing in both | `publish_to: none` + local `path: ../` dependency | Yes |
| `example/README.md` (both packages) | Stale typo (`MinioUploadHook`) in root; stub in sqlite | Full feature × surface × assertion table + run commands | Yes |
| Entrypoints (both packages) | Missing (0 Dart files, 0 lines each) | Self-verifying runnable demos exiting non-zero on failure | Yes |
| Primary API coverage | `0 / 34` (`zuraffa_storage`), `0 / 4` (`zuraffa_sqlite`) | 100% of primary symbols across both packages | Yes |

### Sibling Package Example Coverage

| Package | Path | `example_dir` | Entrypoint | Exercised By |
| ------- | ---- | ------------- | ---------- | ------------ |
| `zuraffa_storage` | `.` | `example` | `example/bin/zuraffa_storage_example.dart` | `REQ-01..REQ-07` |
| `zuraffa_sqlite` | `packages/zuraffa_sqlite` | `packages/zuraffa_sqlite/example` | `packages/zuraffa_sqlite/example/bin/zuraffa_sqlite_example.dart` | `REQ-08..REQ-09` |

## 3. Execution & Verification Harness

Exact commands `package-example-build` must run offline and deterministically for **both** packages:

```bash
# Package 1: zuraffa_storage
cd example
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart run

# Package 2: zuraffa_sqlite
cd ../packages/zuraffa_sqlite/example
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart run
```

*(Note: if `dart pub get` inside `packages/zuraffa_sqlite/example` requires `resolution: none` or workspace isolation because the parent declares `resolution: workspace`, verify `dart pub get` cleanly without editing the parent `pubspec.yaml`.)*

- **Exit-code & output contract**: Each entrypoint prints `[PASS] REQ-XX: <title>` for each requirement it owns, `[WORKAROUND arrrrny/<repo>#N]` or `[BLOCKED arrrrny/<repo>#N]` if an issue was filed, and ends with `ALL CHECKS PASSED` (exit 0). Any unexpected assertion failure exits non-zero.
- **Offline determinism strategy**: Spin up an in-process loopback S3-compatible `HttpServer.bind(InternetAddress.loopbackIPv4, 0)` for `MinioClient` / `MinIOArtifactHook` / `MinIOUploadHook`, use `Directory.systemTemp.createTempSync()` (deleted in `finally`) for `LocalFileArtifactStore`, `LocalFileZfaPersistenceAdapter`, `ZfaMediaCacheProvider`, and `SqliteDurableStorage` / `SqliteStoreAdapter`, plus `:memory:` SQLite and `ZfaVirtualClock` for TTL/freshness/migration checks. Zero external MinIO/S3 servers or network access required.

## 4. Exhaustive Requirements Matrix

| ID | Package / Barrel | Feature Area | Public Surface | Core Assertions | Status |
| -- | ---------------- | ------------ | -------------- | --------------- | ------ |
| REQ-01 | `zuraffa_storage` / `zuraffa_storage.dart` | Module & Failure Classification | `StorageModule`, `classifyStorageFailure` | Module lifecycle start/stop, storage exception classification to typed `AppFailure` | PASS |
| REQ-02 | `zuraffa_storage` / `zuraffa_storage.dart` | `MinioClient`, Port & Upload Hooks | `MinioClient`, `ObjectStoragePort`, `ObjectStat`, `ObjectInfo`, `MinIOArtifactHook`, `MinIOUploadHook` | Loopback S3 bucket/object/stat/list/presigned URL/delete + both hooks publishing bytes; verifies `MinIOUploadHook` casing | WORKAROUND(#56) |
| REQ-03 | `zuraffa_storage` / `zuraffa_storage.dart` | Artifact Hooks & Stores | `ArtifactContext`, `ArtifactHook`, `ArtifactPublisher`, `ArtifactStore`, `InMemoryArtifactStore`, `LocalFileArtifactStore` | Publisher fan-out to hooks, in-memory & temp-dir store put/get/delete/exists parity | PASS |
| REQ-04 | `zuraffa_storage` / `zuraffa_storage.dart` | Disk-Bounded LRU Media Cache | `ZfaMediaCacheProvider` | Max-bytes & max-entries eviction, TTL expiry with clock, offline prefetch through injected `ZfaComputePool` | PASS |
| REQ-05 | `zuraffa_storage` / `zuraffa_storage.dart` | Zorphy Document Archetypes | `Listing`, `PriceSnapshot`, `sellerKey` | Zorphy companion round-trips (`copyWith` null-clearing, wire codecs, equality) and `sellerKey` scoping | PASS |
| REQ-06 | `zuraffa_storage` / `zuraffa_storage.dart` | Persistence Adapters & Migrations | `InMemoryZfaPersistenceAdapter`, `LocalFileZfaPersistenceAdapter`, `DurableDocumentAdapter`, `StoredDocument`, `ZfaPersistencePolicy`, `SchemaMigration`, `DocumentMigration` | Atomic commit, TTL/retention policy, schema migration chain across versions, temp-dir reload parity | PASS |
| REQ-07 | `zuraffa_storage` / `zuraffa_storage.dart` | Freshness Reader & Fault Injection | `Freshness`, `classifyFreshness`, `ServedRead`, `RetainedReader`, `ZfaCacheReader`, `ZfaFreshnessAdapter`, `CommitPhase`, `SimulatedCrash`, `WriteFaultInjector` | Fresh / stale-while-revalidate / offline reads, injected crash at each `CommitPhase` preserves prior committed document | PASS |
| REQ-08 | `zuraffa_sqlite` / `zuraffa_sqlite.dart` | SQLite Durable Storage | `SqliteDurableStorage` | WAL journal append/replay, sync outbox enqueue/ack, idempotency keys, durable task store persist/reload | PASS |
| REQ-09 | `zuraffa_sqlite` / `zuraffa_sqlite.dart` | SQLite Store Adapter & Module | `SqliteStoreAdapter`, `SqliteStoreRows`, `ZuraffaSqliteModule` | Row commit/rehydrate on `load()`, `ZuraffaSqliteModule` registration on `ZfaBootstrapBuilder` & idempotent `stop()` | PASS |

### REQ-01: `StorageModule` Lifecycle & Failure Classification

- **Package & Barrel(s)**: `zuraffa_storage` — `package:zuraffa_storage/zuraffa_storage.dart`
- **Target Example File(s)**: `example/bin/zuraffa_storage_example.dart`
- **Public Surface Covered**: `StorageModule`, `classifyStorageFailure`
- **Scenario to Implement**: Configure, start, and idempotently stop `StorageModule` with `ZfaContext.root()`. Feed representative storage/IO/network/S3 errors into `classifyStorageFailure` and inspect resulting `AppFailure` types.
- **Assertions Required**:
  - `StorageModule.start()` returns `Ok` and `stop()` closes resources cleanly (calling `stop()` twice does not throw).
  - `classifyStorageFailure` maps distinct error shapes into appropriate typed `AppFailure` variants without rethrowing.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Probe `classifyStorageFailure` with unknown `Object` errors to confirm safe fallback `AppFailure`.

### REQ-02: `MinioClient`, `ObjectStoragePort` & MinIO Upload Hooks

- **Package & Barrel(s)**: `zuraffa_storage` — `package:zuraffa_storage/zuraffa_storage.dart`
- **Target Example File(s)**: `example/bin/zuraffa_storage_example.dart`
- **Public Surface Covered**: `MinioClient`, `ObjectStoragePort`, `ObjectStat`, `ObjectInfo`, `MinIOArtifactHook`, `MinIOUploadHook`
- **Scenario to Implement**: Point `MinioClient` (conforming to `ObjectStoragePort`) at an ephemeral loopback S3-compatible `HttpServer`. Perform bucket creation/existence, upload, download, `stat` (`ObjectStat`), list (`ObjectInfo`), presigned URL generation, and deletion. Wire both `MinIOArtifactHook` and `MinIOUploadHook` to publish artifacts on simulated run completion/failure.
- **Assertions Required**:
  - Uploaded bytes match downloaded bytes; `ObjectStat` and `ObjectInfo` reflect key, size, and ETag accurately.
  - Both `MinIOArtifactHook` and `MinIOUploadHook` invoke the loopback server with expected bucket/object keys and bytes.
  - **README drift check**: confirms actual exported symbol is `MinIOUploadHook` (capital `IO`), not `MinioUploadHook` as written in the old `example/README.md`.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Probe `MinioClient` error paths (404 missing object, 500 server error) to verify typed failure handling instead of raw exceptions.

### REQ-03: Artifact Hooks, Publisher & Local/Memory Stores

- **Package & Barrel(s)**: `zuraffa_storage` — `package:zuraffa_storage/zuraffa_storage.dart`
- **Target Example File(s)**: `example/bin/zuraffa_storage_example.dart`
- **Public Surface Covered**: `ArtifactContext`, `ArtifactHook`, `ArtifactPublisher`, `ArtifactStore`, `InMemoryArtifactStore`, `LocalFileArtifactStore`
- **Scenario to Implement**: Exercise both `InMemoryArtifactStore` and `LocalFileArtifactStore` (inside a temp directory) via the `ArtifactStore` interface (put, get, exists, delete, missing-key lookup). Compose `ArtifactPublisher` with custom `ArtifactHook` listeners carrying `ArtifactContext` metadata and verify hook ordering and failure isolation.
- **Assertions Required**:
  - Both stores maintain identical byte parity across put/get/delete/missing-key semantics.
  - `ArtifactPublisher` delivers `ArtifactContext` and payload to registered `ArtifactHook`s in deterministic order.
  - Temp directory cleans up cleanly in `finally`.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Probe path traversal keys (`../escape`) in `LocalFileArtifactStore` to confirm safe containment or rejection.

### REQ-04: Disk-Bounded LRU `ZfaMediaCacheProvider`

- **Package & Barrel(s)**: `zuraffa_storage` — `package:zuraffa_storage/zuraffa_storage.dart`
- **Target Example File(s)**: `example/bin/zuraffa_storage_example.dart`
- **Public Surface Covered**: `ZfaMediaCacheProvider`
- **Scenario to Implement**: Initialize `ZfaMediaCacheProvider` in a temp directory with strict `maxBytes`, `maxEntries`, TTL, an injected `ZfaComputePool`, and a deterministic clock/fetcher (serving local bytes offline). Insert entries exceeding `maxEntries` and `maxBytes`, touch an older entry to verify LRU refresh, advance clock past TTL, and run offline prefetch.
- **Assertions Required**:
  - Eviction enforces both `maxBytes` and `maxEntries` bounds while preserving most-recently-used items.
  - Expired entries miss/re-fetch after TTL; prefetch populates entries for subsequent offline reads.
  - Every disk step runs cleanly through the injected `ZfaComputePool`.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Probe inserting a single entry larger than `maxBytes` to confirm it does not loop or corrupt cache index.

### REQ-05: Zorphy Document Archetypes & Seller Scoping

- **Package & Barrel(s)**: `zuraffa_storage` — `package:zuraffa_storage/zuraffa_storage.dart`
- **Target Example File(s)**: `example/bin/zuraffa_storage_example.dart`
- **Public Surface Covered**: `Listing`, `PriceSnapshot`, `sellerKey`
- **Scenario to Implement**: Construct `Listing` and `PriceSnapshot` instances, exercise Zorphy-generated companions (wire `toWire()`/`fromWire()`, value equality, nullable `copyWith` clearing, patch/fields helpers), and compose scoped keys using `sellerKey`.
- **Assertions Required**:
  - Both Zorphy document archetypes round-trip losslessly via wire codecs and fail cleanly on malformed wire input.
  - Nullable fields clear explicitly via `copyWith`.
  - `sellerKey` isolates identical IDs belonging to different sellers deterministically.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Probe empty/delimiter-containing seller IDs in `sellerKey` for collision resistance.

### REQ-06: Persistence Adapters, Stored Documents & Schema Migrations

- **Package & Barrel(s)**: `zuraffa_storage` — `package:zuraffa_storage/zuraffa_storage.dart`
- **Target Example File(s)**: `example/bin/zuraffa_storage_example.dart`
- **Public Surface Covered**: `InMemoryZfaPersistenceAdapter`, `LocalFileZfaPersistenceAdapter`, `DurableDocumentAdapter`, `StoredDocument`, `ZfaPersistencePolicy`, `SchemaMigration`, `DocumentMigration`
- **Scenario to Implement**: Run identical CRUD, batch, TTL/retention (`ZfaPersistencePolicy`), and schema-version upgrade flows (`SchemaMigration` / `DocumentMigration`) against both `InMemoryZfaPersistenceAdapter` and `LocalFileZfaPersistenceAdapter` (via `DurableDocumentAdapter` wrapping `StoredDocument`). Reopen `LocalFileZfaPersistenceAdapter` from the same temp directory to verify durability across restarts.
- **Assertions Required**:
  - In-memory and file-backed adapters exhibit matching behavior for put, get, query, delete, and retention expiry.
  - Outdated `StoredDocument` versions migrate step-by-step through `DocumentMigration` / `SchemaMigration` and persist upgraded state.
  - Re-opening `LocalFileZfaPersistenceAdapter` reloads previously committed documents intact.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Probe missing migration step (version jump with gap) to confirm typed failure rather than silent data loss.

### REQ-07: Freshness Cache Reader & Deterministic Fault Injection

- **Package & Barrel(s)**: `zuraffa_storage` — `package:zuraffa_storage/zuraffa_storage.dart`
- **Target Example File(s)**: `example/bin/zuraffa_storage_example.dart`
- **Public Surface Covered**: `Freshness`, `classifyFreshness`, `ServedRead`, `RetainedReader`, `ZfaCacheReader`, `ZfaFreshnessAdapter`, `CommitPhase`, `SimulatedCrash`, `WriteFaultInjector`
- **Scenario to Implement**: Drive `ZfaCacheReader`, `ZfaFreshnessAdapter`, and `RetainedReader` across fresh, stale-while-revalidate, stale-offline, and expired reads using `classifyFreshness` and inspecting `ServedRead` metadata. Inject `SimulatedCrash` via `WriteFaultInjector` at every `CommitPhase` during a `LocalFileZfaPersistenceAdapter` write and verify atomicity.
- **Assertions Required**:
  - `classifyFreshness` returns exact `Freshness` values at boundary timestamps.
  - `ServedRead` accurately reports freshness state and retained fallback reads when offline.
  - After every injected `SimulatedCrash` phase, reopening the store reads either the complete previous document or the complete new document — never a torn/corrupted file.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Verify `WriteFaultInjector` resets cleanly after firing so subsequent retry commits succeed.

### REQ-08: `zuraffa_sqlite` — `SqliteDurableStorage` (WAL Journal, Outbox, Idempotency & Tasks)

- **Package & Barrel(s)**: `zuraffa_sqlite` — `package:zuraffa_sqlite/zuraffa_sqlite.dart`
- **Target Example File(s)**: `packages/zuraffa_sqlite/example/bin/zuraffa_sqlite_example.dart`
- **Public Surface Covered**: `SqliteDurableStorage`
- **Scenario to Implement**: Open `SqliteDurableStorage` against a temp file path (and close + reopen to verify durability across restarts) exercising all 4 kernel durable seams: `ZfaJournalStorage` (append/replay/truncate), `ZfaOutboxStorage` (enqueue/claim/ack/retry), `ZfaIdempotencyStorage` (record/lookup/expiry), and `ZfaTaskStorage` (schedule/claim/complete/fail). Also verify `:memory:` mode.
- **Assertions Required**:
  - Journal entries, outbox items, idempotency records, and durable tasks survive close + reopen on disk.
  - Duplicate idempotency keys are rejected/deduplicated consistently.
  - Closing `SqliteDurableStorage` releases the SQLite handle cleanly (temp file removable in `finally`).
- **Battle-Test Probes (Likely Real Gaps)**:
  - Probe calling `close()` twice (idempotency) and writing after close (typed failure vs crash).

### REQ-09: `zuraffa_sqlite` — `SqliteStoreAdapter`, `SqliteStoreRows` & `ZuraffaSqliteModule`

- **Package & Barrel(s)**: `zuraffa_sqlite` — `package:zuraffa_sqlite/zuraffa_sqlite.dart`
- **Target Example File(s)**: `packages/zuraffa_sqlite/example/bin/zuraffa_sqlite_example.dart`
- **Public Surface Covered**: `SqliteStoreAdapter`, `SqliteStoreRows`, `ZuraffaSqliteModule`
- **Scenario to Implement**: Register a Zorphy entity adapter via `ZuraffaSqliteModule` on `ZfaBootstrapBuilder`, start the module backed by a temp SQLite file, insert/update/delete rows through `SqliteStoreAdapter` / `SqliteStoreRows`, stop the module, restart a fresh instance over the same file, and verify `load()` rehydrates all committed rows.
- **Assertions Required**:
  - `SqliteStoreAdapter.load()` rehydrates exact rows committed before restart.
  - `SqliteStoreRows` reflects inserts, updates, and deletes accurately.
  - `ZuraffaSqliteModule.stop()` closes the database handle idempotently.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Probe `SqliteStoreAdapter` with empty table `load()` and repeated upsert of the same primary key.

## 5. Public API Coverage Accounting

| Package | Barrel | Total Symbols | Primary Symbols | Zorphy Companions (Parents) | Covered by REQs | Unaccounted |
| ------- | ------ | ------------- | --------------- | --------------------------- | --------------- | ----------- |
| `zuraffa_storage` | `zuraffa_storage.dart` | `46` | `34` | `12 (2)` | `REQ-01..REQ-07` | `0` |
| `zuraffa_sqlite` | `zuraffa_sqlite.dart` | `4` | `4` | `0 (0)` | `REQ-08..REQ-09` | `0` |

*Zorphy companion parents in `zuraffa_storage.dart` (2 parents, 12 companion symbols): `Listing`, `PriceSnapshot`.*

## 6. Gap & Workaround Log

Appended in real time by `package-example-build` whenever a real package or ecosystem misfire is discovered and filed via `/oracle-create-issue`.

| Req ID | Owning Repo | Misfire Summary | Issue (`/oracle-create-issue`) | Workaround / Status |
| ------ | ----------- | --------------- | ------------------------------ | ------------------- |
| REQ-02 | `arrrrny/zuraffa_storage` | `MinioClient` rejects endpoints containing a port (`http://127.0.0.1:<port>`) despite documented contract; `_stripScheme` passes `host:port` to `Minio.create(endPoint:)` without `port:` | [arrrrny/zuraffa_storage#56](https://github.com/arrrrny/zuraffa_storage/issues/56) | `HttpOverrides.runZoned` socket redirect in `example/bin/zuraffa_storage_example.dart` (`.workarounds/minio-client-endpoint-port/workaround.md`) |
