# zuraffa_storage Example

Complete, offline, self-verifying example covering 100% of the public API surface in `package:zuraffa_storage/zuraffa_storage.dart` (`REQ-01..REQ-07`).

## Setup & Run

```bash
cd example
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart run --enable-asserts
```

The runner starts an in-process loopback S3-compatible `HttpServer` and uses a temporary directory (deleted in `finally`), requiring no external MinIO server, credentials, or internet access.

## Feature × Public Surface × Assertion

| REQ | Feature Area | Public Surface | Key Assertions |
| --- | ------------ | -------------- | -------------- |
| REQ-01 | Module & Failure Classification | `StorageModule`, `classifyStorageFailure` | `registerDescriptors` / `configure` / `start` / idempotent `stop` / `start`-after-`stop` guard; maps `TimeoutException`, `FileSystemException`, `SocketException`, `HttpException` to typed `AppFailure` and returns `null` for unknown errors |
| REQ-02 | MinIO Client, Port & Upload Hooks | `MinioClient`, `ObjectStoragePort`, `ObjectStat`, `ObjectInfo`, `MinIOArtifactHook`, `MinIOUploadHook` | Loopback S3 bucket create/exists, text & binary put/get/stat/list/presigned URL/delete, missing-object `Ok(null)`, 500 `StorageFailure`, and both `MinIOArtifactHook` and `MinIOUploadHook` (capital `IO`) |
| REQ-03 | Artifact Hooks & Stores | `ArtifactContext`, `ArtifactHook`, `ArtifactPublisher`, `ArtifactStore`, `InMemoryArtifactStore`, `LocalFileArtifactStore` | In-memory vs local-file byte & content-type parity, prefix listing, path-traversal containment, ascending-priority dispatch, `shouldPublish` filtering, and failure isolation |
| REQ-04 | Disk-Bounded LRU Media Cache | `ZfaMediaCacheProvider` | `maxEntries` & `maxBytes` LRU eviction, hit-refresh ordering, TTL expiry with virtual clock, offline `prefetch`, oversized-asset safety, and routing disk steps through injected `ZfaComputePool` |
| REQ-05 | Zorphy Document Archetypes | `Listing`, `PriceSnapshot`, `sellerKey` | Wire/JSON round-trips, corrupt-wire rejection, `copyWith`, patch diff/apply/wire, lens resolution, and `sellerKey` isolation across sellers |
| REQ-06 | Persistence Adapters & Migrations | `InMemoryZfaPersistenceAdapter`, `LocalFileZfaPersistenceAdapter`, `DurableDocumentAdapter`, `StoredDocument`, `ZfaPersistencePolicy`, `SchemaMigration`, `DocumentMigration` | In-memory vs local-file parity, seller-scoped queries, `patch` / `compareAndSet`, TTL vs retention purge, durability across restart, `v1 -> v2 -> v3` migration chain, and missing-step `StateError` |
| REQ-07 | Freshness Reader & Fault Injection | `Freshness`, `classifyFreshness`, `ServedRead`, `RetainedReader`, `ZfaCacheReader`, `ZfaFreshnessAdapter`, `CommitPhase`, `SimulatedCrash`, `WriteFaultInjector` | Boundary checks on `classifyFreshness`, missing/fresh/stale/offline/SWR reads via `ZfaCacheReader`, atomic crash safety at `beforeCommit` & `afterCommit`, and retry write after fault |

## Known Gaps & Workarounds

- **[arrrrny/zuraffa_storage#56](https://github.com/arrrrny/zuraffa_storage/issues/56)** (`REQ-02`): `MinioClient` rejects endpoints containing a port (e.g. `http://127.0.0.1:<port>`) despite its documented contract because `_stripScheme` passes `host:port` to `Minio.create(endPoint:)` without splitting `port:`. Workaround: omit the port in `endpoint` and redirect sockets via `HttpOverrides.runZoned` (tracked in [`.workarounds/minio-client-endpoint-port/workaround.md`](../.workarounds/minio-client-endpoint-port/workaround.md)).
- Note: The previous version of this README referenced stale API names (`MinioUploadHook`, `client.uploadObject`, `hook.onArtifact`). The actual exported symbols are `MinIOUploadHook` (capital `IO`, deprecated in favor of `MinIOArtifactHook`), `MinioClient.putObject` / `putObjectBytes`, and `onPublish(artifact, context: context)`.
