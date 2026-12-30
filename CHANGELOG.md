## 8.0.0-dev.72 - 2026-12-30

Release 8.0.0-dev.72: core/codegen 8.0.0-dev.72, zorphy 3.11.8, zuraffa_ci 1.5.13, mutation_test 2.0.11, mutation_gate 0.20.2

## 8.0.0-dev.70 - 2026-12-28

Mono-version alignment to 8.0.0-dev.70 (zuraffa_core ^8.0.0-dev.70, zorphy 3.11.7, zuraffa_ci 1.5.12, mutation_gate 0.20.1, mutation_test 2.0.9).

## 8.0.0-dev.66 - 2026-12-25

8.0.0-dev.66 train line (core/codegen/zuraffa/flutter dev.66), zorphy 3.11.4, mutation_gate 0.19.0, mutation_test 2.0.7, zuraffa_ci 1.5.8.

## 8.0.0-dev.63 - 2026-12-23

dev.63 release: zorphy 3.11.2, zuraffa_ci 1.5.7, mutation_test 2.0.5, mutation_gate 0.18.7

## 8.0.0-dev.61 - 2026-12-23

dev.61 release: zorphy 3.11.1, zuraffa_ci 1.5.5, mutation_test 2.0.4, mutation_gate 0.18.6

## 8.0.0-dev.60 - 2026-12-22

dev.60 release: zorphy 3.11.0, zuraffa_ci 1.5.4, mutation_test 2.0.3, mutation_gate 0.18.5

## 8.0.0-dev.59 - 2026-12-21

### Changed
- Consume `zuraffa_minio` 8.0.0-dev.59: its S3/XML boundary models are now
  `@ZorphyValue` archetypes with generated wire codecs, and the S3 `Object`
  payload type is renamed `S3Object`. The `Error` model exposes only
  `Error.fromTrusted`, so the failure-mapping test builds it that way.
- Mono-version alignment to 8.0.0-dev.59 (workspace member included).
  `zuraffa_core` stays at the published latest, `^8.0.0-dev.58`.

## 8.0.0-dev.58 - 2026-12-21

### Changed
- Mono-version alignment to 8.0.0-dev.58: fleet deps and mutation toolchain floors move together.

## 8.0.0-dev.47 - 2026-12-17

8.0.0-dev.47: zorphy 3.9.6 line alignment

## 8.0.0-dev.46 - 2026-12-17

8.0.0-dev.46: carry the closed-upstream fix #2156 so locked consumers can proceed

## 8.0.0-dev.45 - 2026-12-17

Zuraffa 8.0.0-dev.45: zorphy ^3.9.5, zuraffa_core ^8.0.0-dev.45

## 8.0.0-dev.40 - 2026-12-15

v8 lockstep alignment and resource-integrity hardening (issue #14).

- Versions aligned across the workspace: `zuraffa_storage` and
  `packages/zuraffa_sqlite` are both `8.0.0-dev.40`, on
  `zuraffa_core: ^8.0.0-dev.40` and `zorphy_annotation` / `zorphy: ^3.9.1`.
- Leaks closed: `MinioClient.close()` releases the delegate's HTTP client;
  `StorageModule.stop()` closes the injected object storage and disposes its
  store adapters; `ZuraffaSqliteModule.stop()` disposes its adapters before
  closing the storage; `SqliteDurableStorage.open()` / `close()` release the
  lockfile handle under `try/finally`.
- Integrity: `DurableDocumentAdapter.patch()` / `batch()` roll the mirror and
  the already-persisted rows back when the durable write fails, so memory
  never runs ahead of disk.
- Async hygiene: the local-file persistence and artifact backends use
  non-blocking `dart:io` in their async methods; `ArtifactPublisher.publish()`
  answers a pre-aborted `ZfaContext` without running hooks.
- Tooling: `analysis_options.yaml` includes `package:lints/recommended.yaml`;
  CI is least-privilege, pins its actions, drops the dead `zuraffa` checkout,
  runs `--fatal-infos` and `-j 2`, and verifies the new `api.txt` public-API
  golden.
- Mutation gate: `mutation-scope.xml` covers the hand-written half of `lib/`,
  `mutation-weights.txt` is its measured shard partition, and
  `scripts/mutation_gate.sh` adapts the shared `zuraffa_mutation_gate` engine;
  `.github/workflows/mutation.yml` runs the sweep in shards and aggregates the
  evidence. `test/release/mutation_scope_inventory_test.dart` keeps the scope
  exactly the hand-written sources.
- Media cache (issue #16, `zuraffa_core#349`): `ZfaMediaCacheProvider` is the
  disk-bounded LRU `ZfaMediaCacheService` provider over one local directory.
  `maxBytes` and `maxEntries` are enforced together, a `ttl` expires entries
  (an exact-boundary entry is fresh), a fresh hit never fetches, `prefetch`
  warms the cache offline and `evictExpired` reclaims. The index is durable,
  atomic and self-healing (orphans reaped, drifted rows dropped, a corrupt
  index rebuilt), and every disk step runs through an injected
  `ZfaComputePool` (`InlineComputePool` keeps proofs deterministic).
- v8 dev.41 lockstep (issue #16): `zuraffa_core: ^8.0.0-dev.41`, and both
  `DurableDocumentAdapter` and `SqliteStoreAdapter` implement the new
  `decode(computePool:)` (compute-pool-backed decode), `compareAndSet`
  (atomic in the SQLite adapter) and `watchQuery` members.

## 8.0.0-dev.33 - 2026-12-13

v8 kernel migration (issue #6): `zuraffa_storage` moves off `package:zuraffa`
and `get_it` onto `zuraffa_core` and `zorphy` 3.7.0, and exposes its capability
as a `ZfaModule`.

- `StorageModule implements ZfaModule` (`id`, `dependsOn`,
  `registerDescriptors`, `configure`, `start`, `stop`) composes the package's
  capability ports by constructor injection: `ArtifactStore`,
  `ArtifactPublisher`, `ObjectStoragePort` and the durable store adapters.
  There is no service locator and no `GetIt` registration.
- `DurableDocumentAdapter<T> implements ZfaStoreAdapter<T>` bridges the
  in-memory / local-file backends into the v8 durable store, keeping the
  injected clock, per-type TTL and retention, schema migrations and
  deterministic fault injection; `ZfaCacheReader` sits on its retained-read
  seam for fresh / stale-while-revalidate / offline reads.
- `MinioClient implements ObjectStoragePort`: every operation takes a
  `ZfaContext` and answers `Result<T, AppFailure>` with S3-aware mapping
  (`NetworkFailure.reason` / `vendorCode`, `PolicyDeniedFailure`,
  `UnauthenticatedFailure`, `NotFoundFailure`, `TimeoutFailure`).
- `ArtifactStore` and its backends answer `Result` with a trailing
  `ZfaContext`; the artifact hook / publisher capability now lives in this
  package because v8 removed it from the framework.
- Zorphy documents regenerated with zorphy 3.7.0; they use
  `part '*.zorphy.dart'` only, never `*.g.dart`.
- Dependencies: `zuraffa_core: ^8.0.0-dev.33` and `zorphy_annotation:
  ^3.7.0`; `zuraffa`, `get_it`, `provider` and `flutter_test` are gone from
  the production graph.

## 8.0.0-dev.2 - 2026-12-04

Fleet mono-version alignment to `8.0.0-dev.2`; first published v8 release of
`zuraffa_storage`, carrying the v8 persistence boundary (issue #2, STO-V8-000)
documented under `8.0.0-dev.1` below (`8.0.0-dev.1` was cut in-repo but never
published to pub.dev).

- `zuraffa` constraint stays at `^8.0.0-dev.1` — the latest published core
  version, which already permits `8.0.0-dev.2` transitively. It moves to
  `^8.0.0-dev.2` in the same change that publishes core `8.0.0-dev.2`.

## 8.0.0-dev.1 - 2026-11-30

v8 persistence boundary (issue #2, STO-V8-000): `ZfaPersistenceAdapter`
backends for versioned documents and `ZorphyPatch` commits, plus a separate
`ArtifactStore` port for large raw payloads.

- `InMemoryZfaPersistenceAdapter` / `LocalFileZfaPersistenceAdapter` implement
  the v8 `ZfaPersistenceAdapter` contract with an injected clock, per-document
  freshness (TTL) and independent per-document retention, atomic file commits
  (temp file + rename), schema migrations, and deterministic fault injection
  (`WriteFaultInjector`, `CommitPhase`, `SimulatedCrash`).
- `ZfaFreshnessAdapter` adds retained-but-stale reads (`readRaw` /
  `readAllRaw`); `classifyFreshness` / `Freshness` and `ZfaCacheReader` provide
  fresh, stale-while-revalidate and offline reads.
- `ArtifactStore` port with `InMemoryArtifactStore` and `LocalFileArtifactStore`
  (atomic, fault-injectable) for large binary payloads.
- Seller-scoped reference documents `Listing` / `PriceSnapshot` (generated
  `@ZorphyEntity` types) and the `sellerKey` composite-identity helper.
- Fleet mono-version bump to `8.0.0-dev.1`; `zuraffa` constraint moves to
  `^8.0.0-dev.1`.

## 7.6.1 - 2026-11-20

7.6.1: pub.dev score improvements across the fleet — added a pana-recognized example/README.md to 12 packages (zuraffa_observability, session, storage, graphql, minio, tui, ffi, vendure, flutter, inappwebview, ocr, purchase); cleared all analyzer infos in zuraffa and zuraffa_flutter (deprecated flutter/material.dart -> material_ui, withOpacity -> withValues) for 50/50 static analysis.

## 7.6.0 - 2026-11-19

Fleet release 7.6.0: zuraffa_observability moves its OTel base to dartastic_opentelemetry with a sealed test-capture seam + facade re-exports (issue #4); zuraffa_vendure + zuraffa_graphql adopt graphql_plus ^5.3.0; fleet-wide zorphy/zorphy_annotation raised to ^2.5.1 with all entities regenerated from scratch.

## 7.5.0 - 2026-11-15

Release 7.5.0: Signal-backed view-state migration template with SignalScope ownership (#2076); signal listener/subscription cleanup on eager-delivery throw (#2081, #2083); UseCase/StreamUseCase catch-all SEVERE logs now carry the cause (#2077, #2079); dependencies upgraded and pinned to latest resolvable.

## 7.4.2 - 2026-11-13

- Mono-version fleet alignment to 7.4.2; internal dependencies refreshed; xml override 7.1.0.

## 7.4.1 - 2026-11-11

Fleet release 7.4.1: core adds zfa tunnel (Cloudflare-hosted MCP servers), MCP streamable-HTTP transport with usecase tools, blocking lifecycle hooks (#2032), typed tool param coercion (#2061); whole fleet mono-aligned to 7.4.1.

## 7.3.6 - 2026-11-02

- Mono-version fleet alignment to 7.3.6; internal dependencies refreshed; xml override 7.1.0.

## 7.3.2 - 2026-10-31

Mono-version fleet alignment to 7.3.2: outbound send port lands in zuraffa_intents (shareText/shareFiles behind ShareIntentService); the whole family ships at one version.

## 7.3.0 - 2026-10-28

- Mono-version fleet alignment: the whole zuraffa family ships at 7.3.0 together with the core.
- `zuraffa` dependency constraints unified to ^7.3.0; cross-family constraints move with the release.
- Fleet-wide `dependency_overrides: xml: 7.1.0`; README install guides refreshed to 7.3.0.

## 7.2.0 - 2026-10-28

- Mono-version fleet alignment: the whole zuraffa family now ships at the same version as the core.
- `zuraffa` dependency constraint unified to ^7.2.0 across the fleet.
- zuraffa_storage now wraps the maintained `zuraffa_minio` fork instead of the abandoned `minio` package (xml 7 compatible).
- Fleet-wide `dependency_overrides: xml: 7.1.0` policy; README install guides refreshed to the release version.

# Changelog

## 0.1.1

- Drop the local-sibling `dependency_overrides` entry: the hosted
  `zuraffa: ^7.0.0` constraint resolves on its own now that zuraffa 7.x is
  published, so development no longer needs the path pin.

## 0.1.0

- Initial standalone release: split from the zuraffa monorepo
  (`packages/zuraffa_storage`) into its own repository with full
  git history preserved (issue #1690 §4).
- Publish shape for independent releases: hosted `zuraffa: ^7.0.0`
  constraint with a local-sibling `dependency_overrides` entry for
  development.

