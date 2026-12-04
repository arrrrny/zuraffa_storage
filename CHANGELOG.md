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

