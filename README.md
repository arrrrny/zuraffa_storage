<!-- ZURAFFA-LAUNCH-PROMO (valid until Dec 1, 2026) -->
## 🦒 [Zuraffa Browser](https://zuraffa.com) — now live

<div align="center">
  <a href="https://zuraffa.com"><img src="https://zuraffa.com/img/zuraffa-browser-home.jpg" alt="Zuraffa Browser — 10 Browsers. One window." width="800"></a>
</div>

**[Zuraffa Browser](https://zuraffa.com)** — the multi-tasking browser for AI agents & humans — is live on the [Mac App Store](https://apps.apple.com/app/id6811352058).

🎁 **Launch offer: 6 months free with code `ZURAFFA`** — no credit card, no subscription, no payment. Redeem in-app until **Dec 1, 2026**.

---

# zuraffa_storage

S3/MinIO storage capability for [Zuraffa](https://pub.dev/packages/zuraffa) —
`MinioClient` and the MinIO artifact-upload hooks.

This is an **optional companion package**: it carries the heavyweight `minio`
dependency stack so that core-only consumers stay lean
(issue [#1661](https://github.com/arrrrny/zuraffa/issues/1661)). In zuraffa
≤6.x these APIs lived in `package:zuraffa` itself — see the
[core CHANGELOG](https://github.com/arrrrny/zuraffa/blob/master/CHANGELOG.md)
for the full migration map.

## Features

- `MinioClient` — S3/MinIO object client (bucket management, object
  up/download, presigned URLs)
- `MinIOArtifactHook` — publish build artifacts to MinIO by registering via
  `Zuraffa.registerArtifactHook`
- `MinioUploadHook` — failure-artifact upload wiring for the same hook
  registry
- `ZfaMediaCacheProvider` — a disk-bounded LRU `ZfaMediaCacheService`
  (max bytes + max entries, TTL, offline prefetch) whose every disk step runs
  through an injected `ZfaComputePool` (issue #16)
- **v8 persistence boundary** (issue #2) — `ZfaPersistenceAdapter` backends
  (`InMemoryZfaPersistenceAdapter`, `LocalFileZfaPersistenceAdapter`) with an
  injected clock, per-document TTL + retention, atomic commits, schema
  migrations and deterministic fault injection; a separate `ArtifactStore`
  port for large raw payloads; and `ZfaCacheReader` for fresh /
  stale-while-revalidate / offline reads.

## Install

```bash
dart pub add zuraffa_storage
```

Requires `zuraffa_core: ^8.0.0-dev.58`.

## Usage

Enable the capability in your Zuraffa project:

```bash
zfa plugin enable storage
```

Then import the surface you need:

```dart
import 'package:zuraffa_storage/zuraffa_storage.dart';
```

## Development

This repository is a standalone split from the core `zuraffa` monorepo
(issue [#1690](https://github.com/arrrrny/zuraffa/issues/1690) §4) with full
git history preserved. Its `pubspec.yaml` declares a hosted
`zuraffa_core: ^8.0.0-dev.58` constraint — the published kernel version
resolves the dependency, with no local `dependency_overrides`.

The v8 documents `Listing` / `PriceSnapshot` are generated `@ZorphyEntity`
types; regenerate their `.zorphy.dart` parts with `dart run build_runner build`
(never edit the generated files by hand).

Run the gate before releasing:

```bash
dart format --set-exit-if-changed .
dart analyze
zfa proof check                                   # root
(cd packages/zuraffa_sqlite && zfa proof check)    # workspace member
bash scripts/check_coverage.sh --min "$(cat coverage-floor.txt)"
```

`coverage-floor.txt` is the committed line-coverage floor (`zci coverage` is
the engine, `scripts/check_coverage.sh` the adapter). The member carries its
own floor at `packages/zuraffa_sqlite/coverage-floor.txt`; set
`ZURAFFA_COVERAGE_PACKAGE=packages/zuraffa_sqlite` to measure it.

### Mutation gate

Two gates, one per package:

- **root** (`mutation-scope.xml`, the `mutation` job in
  `.github/workflows/mutation.yml`) holds the hand-written sources under
  `lib/` to a **100%** floor: every mutant `mutation_test` generates must be
  killed by the suite.
- **member** (`mutation-scope-sqlite.xml`, the `mutation-sqlite` job) sweeps
  `packages/zuraffa_sqlite` with the member's own suite. A PR slice is graded
  at the weakest member file's rate (a diff cannot reach the scope aggregate
  without touching every file), while the weekly `mutation-sqlite-full` run
  holds the **ratchet** on the whole scope: `min-kill-rate` is the measured
  rate and only goes up. Kill survivors, raise the number in the same PR. The
  member needs its own gate because the root suite never imports it, so a
  member mutant graded by the root suite survives by construction (issue #31).

The model lives in the shared `zuraffa_mutation_gate` package; this repository
owns only its configuration:

- `mutation-scope.xml` / `mutation-scope-sqlite.xml` — the swept files (the
  hand-written half of each package's `lib/`; generated `*.zorphy.dart` parts
  are out of scope and covered by the suite) and the per-mutant test command.
- `mutation-weights.txt` — the measured mutant mass per file, used to balance
  shards. Regenerate it when the scope changes:
  `./scripts/mutation_gate.sh --measure-weights mutation-weights.txt --out mutation-out`
- `scripts/mutation_gate.sh` — the adapter over `zuraffa_mutation_gate`
  (`--run`, `--shard`, `--report`, `--emit-shard-config`, `--emit-changed-config`,
  `--measure-weights`, `--aggregate-shards`).

The adapter sweeps with `zuraffa_mutation_test`, the engine
`zuraffa_mutation_gate` 0.18.x drives; the pinned CI caller still runs upstream
`mutation_test` 1.8.1. Both engines are dev dependencies until
`.github/workflows/mutation.yml` moves to a post-0.18.0 pin.

Sweep and grade the whole scope locally:

```bash
./scripts/mutation_gate.sh --run mutation-scope.xml --out mutation-out
```

The member's sweep, with the same engine (CI runs the curated
`mutation-scope.xml` with `auto-scope: false` via
`.github/workflows/mutation.yml`, and the member's own job beside it):

```bash
./scripts/mutation_gate.sh --run mutation-scope-sqlite.xml --out mutation-out/sqlite
```

`test/release/mutation_scope_inventory_test.dart` keeps both scopes honest:
every hand-written source is listed, no generated part is, every entry exists,
each scope declares its package's full suite, and the weights table names
exactly the root scope.

See [PUBLISH.md](PUBLISH.md) before releasing.

## Links

- [Repository](https://github.com/arrrrny/zuraffa_storage)
- [Issue tracker](https://github.com/arrrrny/zuraffa_storage/issues)
- [Zuraffa core](https://github.com/arrrrny/zuraffa) ·
  [zuraffa on pub.dev](https://pub.dev/packages/zuraffa)
