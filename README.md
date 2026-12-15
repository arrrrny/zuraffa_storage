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

Requires `zuraffa_core: ^8.0.0-dev.40`.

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
`zuraffa_core: ^8.0.0-dev.40` constraint — the published kernel version
resolves the dependency, with no local `dependency_overrides`.

The v8 documents `Listing` / `PriceSnapshot` are generated `@ZorphyEntity`
types; regenerate their `.zorphy.dart` parts with `dart run build_runner build`
(never edit the generated files by hand).

Run the gate before releasing:

```bash
dart format --set-exit-if-changed .
dart analyze
dart test -j 2
```

See [PUBLISH.md](PUBLISH.md) before releasing.

## Links

- [Repository](https://github.com/arrrrny/zuraffa_storage)
- [Issue tracker](https://github.com/arrrrny/zuraffa_storage/issues)
- [Zuraffa core](https://github.com/arrrrny/zuraffa) ·
  [zuraffa on pub.dev](https://pub.dev/packages/zuraffa)
