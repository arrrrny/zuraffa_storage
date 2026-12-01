This page explains how `zuraffa_storage` preserves compatibility across major transitions — the split out of the core `zuraffa` package, the fleet-wide version alignment, the swap from the abandoned `minio` package to the maintained `zuraffa_minio` fork, and the deprecation of the old upload hook. It is written for developers who are either upgrading an existing Zuraffa project or maintaining code that was written against the older `≤6.x` API. By the end you will understand exactly what changed, what stayed the same, and how to move forward without breaking your build.

## Why This Package Exists: The Great Split
The single most important backward-compatibility event in this package's history is that it *stopped being part of the core package*. In `zuraffa` `≤6.x`, the MinIO client and the artifact-upload hooks lived inside `package:zuraffa` itself. As of the `0.1.0` standalone release, they were extracted into their own repository — `zuraffa_storage` — with the full git history preserved so the code's provenance is intact. This was done to keep the core package lean: the heavyweight `minio` dependency stack now rides only in this optional companion, so core-only consumers never pay for it.

```mermaid
graph LR
    A["zuraffa (≤6.x)<br/>MinioClient + hooks inside core"] -->|"split (issue #1690 §4)"| B["zuraffa (7.x)<br/>lean core"]
    A -->|"extracted, history preserved"| C["zuraffa_storage<br/>optional companion"]
    C -->|"import"| D["package:zuraffa_storage/<br/>zuraffa_storage.dart"]
```

The practical consequence for you is an **import change**. Code that once imported these types from `package:zuraffa` must now import `package:zuraffa_storage/zuraffa_storage.dart`, and your project must depend on the companion package. The package's own documentation points to the core CHANGELOG as the authoritative migration map for this move.
Sources: [README.md](README.md#L19-L24), [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11), [CHANGELOG.md](CHANGELOG.md#L50-L58)

## One Version for the Whole Fleet
`zuraffa_storage` does not version independently in practice — it participates in **mono-versioning**, meaning the entire Zuraffa family ships at the same version number as the core. When the core moves to `7.6.1`, this package moves to `7.6.1` too, and its internal dependency constraints move in lockstep. The `pubspec.yaml` declares `zuraffa: ^7.6.1` and `zuraffa_minio: ^7.6.1`, so a single version bump keeps every constraint aligned and avoids the "works on my machine" resolution conflicts that plague independently-versioned packages.

| Version | What Changed for Compatibility |
|---------|-------------------------------|
| `0.1.0` | Initial standalone split from the monorepo; hosted `zuraffa: ^7.0.0` constraint. |
| `0.1.1` | Dropped the local-sibling `dependency_overrides` pin — the hosted constraint resolves on its own. |
| `7.2.0` | Switched from the abandoned `minio` to the maintained `zuraffa_minio` fork; unified `zuraffa` constraint. |
| `7.3.0`+ | Fleet-wide mono-version alignment; the whole family ships at one version. |
| `7.6.1` | Current version; `zuraffa` and `zuraffa_minio` both pinned to `^7.6.1`. |

Sources: [CHANGELOG.md](CHANGELOG.md#L1-L40), [pubspec.yaml](pubspec.yaml#L1-L23)

## Migrating from the Old Upload Hook
The clearest example of a *deliberate, non-breaking deprecation* is the `MinIOUploadHook` class. It is marked `@deprecated` in favor of `MinIOArtifactHook`, but it is not removed — it survives as a **backward-compatible alias**. Its constructor accepts the old-style parameters (`client`, `bucket`, `ensureBucketExists`, `pathPrefix`, and the legacy `htmlContentType`), then internally constructs a `MinIOArtifactHook` and forwards every overridden member — `id`, `priority`, `shouldPublish`, and `onPublish` — to that delegate. This means existing code that instantiates `MinIOUploadHook` keeps compiling and behaving identically while you migrate at your own pace.

```mermaid
graph TD
    OLD["MinIOUploadHook<br/>(@deprecated alias)"] -->|"constructs & delegates"| NEW["MinIOArtifactHook<br/>(current API)"]
    OLD -.->|"id / priority /<br/>shouldPublish / onPublish"| NEW
```

The migration itself is a straightforward rename plus, optionally, adopting the newer configuration knobs. The `MinIOArtifactHook` adds `includeReasonInKey`, `includeSourceInKey`, and `extensionOverrides` — none of which the old alias exposes — so moving to the new class unlocks richer control over key structure and content-type mapping.

| Aspect | `MinIOUploadHook` (old) | `MinIOArtifactHook` (current) |
|--------|-------------------------|-------------------------------|
| Status | `@deprecated` alias | Active, recommended |
| Constructor params | `client`, `bucket`, `ensureBucketExists`, `pathPrefix`, `htmlContentType` | Adds `includeReasonInKey`, `includeSourceInKey`, `extensionOverrides` |
| Behavior | Delegates entirely to `MinIOArtifactHook` | Native implementation |
| Migration step | Replace with `MinIOArtifactHook` | — |

Sources: [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L13-L78), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L85-L177)

## Compatibility Shims That Never Break
Beyond the deprecated alias, the codebase uses small **no-op shims** to keep older call sites valid even when the underlying behavior has moved elsewhere. Two examples make this concrete. First, `MinioClient.close()` is intentionally an empty method: the underlying `zuraffa_minio` fork manages its own HTTP client lifecycle, so `close()` is retained purely so that code written against the original `minio` package — which *did* require closing — still compiles and runs. Second, the deprecated `MinIOUploadHook` constructor still accepts an `htmlContentType` parameter even though it is no longer forwarded to the delegate, so old call sites that pass it do not fail to compile.

These shims reflect a deliberate philosophy: **preserve the shape of the public API even when the implementation has changed**, and let deprecation warnings — not compile errors — signal the migration path.
Sources: [minio_client.dart](lib/src/minio_client.dart#L429-L433), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L28-L39)

## Swapping the Dependency: `minio` → `zuraffa_minio`
A subtle but critical migration happened at `7.2.0`: the package stopped wrapping the abandoned `minio` package and began wrapping the maintained `zuraffa_minio` fork, which is `xml 7` compatible. To keep the whole dependency graph resolvable — including graphs that still transitively pull the old `minio` (which wants `xml 6.x`) — the fleet applies a `dependency_overrides: xml: 7.1.0` policy. This override is a compatibility bridge: it forces a single `xml` version across the graph so that mixed consumers resolve cleanly. For you, this means the `MinioClient` you import behaves the same, but the engine underneath is now maintained and forward-compatible with modern `xml`.
Sources: [CHANGELOG.md](CHANGELOG.md#L35-L40), [pubspec.yaml](pubspec.yaml#L11-L23)

## What Compatibility Is Actually Guaranteed
Backward compatibility here is not just a claim — it is exercised by tests. The unit suite includes a dedicated **"FailureContext backward compatibility"** group that verifies `FailureContext.toArtifactContext()` preserves `pathSegments` (and defaults them to an empty list when absent). This guards the boundary between the older failure-reporting API and the newer artifact API, ensuring that data crossing that boundary is not silently dropped. The presence of these tests is your assurance that the migration seams are covered.
Sources: [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L380-L407)

## Your Migration Checklist
Use this flowchart to move an existing project onto the current API without surprises.

```mermaid
flowchart TD
    START["Existing project on zuraffa ≤6.x"] --> Q1{"Importing from<br/>package:zuraffa?"}
    Q1 -->|"Yes"| FIX1["Add zuraffa_storage dep<br/>+ change import to<br/>package:zuraffa_storage/..."]
    Q1 -->|"No"| Q2
    FIX1 --> Q2{"Using MinIOUploadHook?"}
    Q2 -->|"Yes"| FIX2["Rename to MinIOArtifactHook<br/>(optional: adopt new knobs)"]
    Q2 -->|"No"| Q3
    FIX2 --> Q3{"Calling client.close()?"}
    Q3 -->|"Yes"| KEEP["Keep it — safe no-op shim"]
    Q3 -->|"No"| DONE
    KEEP --> DONE["Run dart pub get<br/>& dart analyze"]
    DONE --> VERIFY["Run tests:<br/>dart test"]
```

| Step | Action | Why |
|------|--------|-----|
| 1 | Add `zuraffa_storage` and update imports | The API moved out of core in `0.1.0`. |
| 2 | Rename `MinIOUploadHook` → `MinIOArtifactHook` | The old name is a deprecated alias. |
| 3 | Leave `client.close()` calls in place | It is a compatibility no-op. |
| 4 | Run `dart pub get`, `dart analyze`, `dart test` | Confirms resolution and behavior. |

Sources: [README.md](README.md#L19-L55), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L13-L19), [minio_client.dart](lib/src/minio_client.dart#L429-L433)

## Where to Go Next
Now that you understand how the package stays backward-compatible, continue with the pages that build on this foundation. To understand *why* the package is structured as a removable companion in the first place, read [Companion Package Architecture and Dependency Isolation](6-companion-package-architecture-and-dependency-isolation). To see the design of the wrapper that made the `minio` → `zuraffa_minio` swap seamless, read [Result-Style Wrapper Design over zuraffa_minio](7-result-style-wrapper-design-over-zuraffa_minio). For the release mechanics that keep every version aligned across the fleet, read [Fleet Mono-Versioning and pub.dev Publishing Workflow](16-fleet-mono-versioning-and-pub-dev-publishing-workflow). Finally, to confirm your migration with the test harness, read [Unit Testing with Capturing Fakes and Hook Isolation](13-unit-testing-with-capturing-fakes-and-hook-isolation).