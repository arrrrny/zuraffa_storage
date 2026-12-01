`zuraffa_storage` is not a monolith — it is a **deliberately isolated companion package** carved out of the Zuraffa core so that the heavyweight S3/MinIO dependency stack never burdens consumers who only want the core framework. This page explains the architectural forces behind that split, how the dependency graph is shaped and pinned, and the release contract that keeps the whole fleet coherent. It is an explanation-oriented page: expect concept diagrams and comparison tables rather than step-by-step instructions.

Sources: [pubspec.yaml](pubspec.yaml#L1-L15), [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11)

## The Companion Split: Why Storage Left the Core

The package exists because of a single architectural decision recorded as **Spec 1653-trim-heavy-deps (issue #1661)**: the `MinioClient` and the MinIO artifact hooks were moved *out* of the core package and into this standalone companion. In Zuraffa ≤6.x these APIs lived inside `package:zuraffa` itself; the split relocated them so that a core-only consumer resolves a lean graph while a storage consumer opts into the heavy one. The library's own doc comment states this contract explicitly, and the migration map lives in the core CHANGELOG rather than here.

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L6), [README.md](README.md#L16-L24), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L1-L4)

The repository is a **standalone split from the core `zuraffa` monorepo** (issue #1690 §4) with full git history preserved, published independently to pub.dev under the zuraffa.com publisher. This is the defining trait of the companion pattern: a separate repository, a separate publish lifecycle, but a shared version line and a hard dependency back onto the core.

Sources: [README.md](README.md#L57-L74), [CHANGELOG.md](CHANGELOG.md#L50-L57), [PUBLISH.md](PUBLISH.md#L1-L3)

## Dependency Topology

The companion carries exactly three runtime dependencies, and each one has a distinct isolation role. `zuraffa_minio` is the maintained fork of the abandoned `minio` package (xml 7 compatible) — it is the *reason* the package is heavy. `zuraffa` is the core framework the hooks plug into. `logging` provides the diagnostic seam. The `test` package is the sole dev dependency.

Sources: [pubspec.yaml](pubspec.yaml#L11-L18)

```mermaid
graph TD
    Core["zuraffa (core package)"] -->|"trim-heavy-deps · issue #1661"| Spec["Spec 1653"]
    Spec --> Storage["zuraffa_storage (companion)"]
    Storage --> ZMinio["zuraffa_minio ^7.6.1 (maintained fork)"]
    Storage --> Zuraffa["zuraffa ^7.6.1 (core)"]
    Storage --> Logging["logging ^1.3.0"]
    ZMinio -.->|"replaces"| Abandoned["abandoned minio (xml 6.x)"]
    Override["dependency_overrides: xml 7.1.0"] -.->|"forces xml 7 across the whole graph"| Storage
```

The table below isolates what each dependency contributes and why it belongs in the companion rather than the core.

| Dependency | Constraint | Role | Isolation rationale |
|---|---|---|---|
| `zuraffa_minio` | `^7.6.1` | S3/MinIO protocol client (fork) | Carries the heavy stack; the payload the companion exists to isolate |
| `zuraffa` | `^7.6.1` | Core framework (`ArtifactHook`, `ArtifactContext`) | The plug-in surface the hooks extend |
| `logging` | `^1.3.0` | Structured diagnostics | Lightweight cross-cutting concern |
| `test` (dev) | `^1.25.0` | Unit + integration testing | Dev-only, never shipped |

Sources: [pubspec.yaml](pubspec.yaml#L11-L18)

The lockfile confirms the isolation is real at resolution time: both `zuraffa` and `zuraffa_minio` resolve from **hosted pub.dev** (not a local path), and there is no entry for the abandoned `minio` package anywhere in the resolved graph — only the fork. This is the verifiable proof that the heavy dependency is contained inside the companion and expressed through the maintained fork.

Sources: [pubspec.lock](pubspec.lock#L604-L619)

## The `xml` Override: Fleet-Wide Resolution Policy

A single `dependency_overrides` entry pins `xml` to `7.1.0`. The comment in the manifest states the policy plainly: it is a **fleet-wide xml policy** that forces the latest xml so any graph still transitively pulling the abandoned `minio` (which wants xml 6.x) still resolves cleanly. This is a resolution-level isolation mechanism — it prevents a transitive version conflict from leaking across the fleet boundary.

Sources: [pubspec.yaml](pubspec.yaml#L20-L23)

The override is not a one-off; the CHANGELOG records it as a recurring fleet policy applied at every mono-version alignment (7.4.2, 7.3.6, 7.3.0, 7.2.0), which tells you it is a standing architectural constraint rather than a local patch.

Sources: [CHANGELOG.md](CHANGELOG.md#L13-L40)

## Mono-Versioning and the Release Contract

Every package in the Zuraffa fleet shares **one version number**. This package is at `7.6.1`, and the whole fleet is bumped together via `../zuraffa/scripts/update_fleet.sh <version>`. The release contract adds a hard coupling rule: whenever the version is updated, the install guide in this repo's README **must** be updated to that release version in the same change. This keeps the companion's declared constraint (`zuraffa: ^7.6.1`) and its documentation in lockstep with the core.

Sources: [pubspec.yaml](pubspec.yaml#L3-L3), [PUBLISH.md](PUBLISH.md#L22-L25), [CHANGELOG.md](CHANGELOG.md#L1-L3)

| Concern | Mechanism | Where enforced |
|---|---|---|
| Shared version line | `update_fleet.sh <version>` bumps the whole fleet | Fleet script + PUBLISH.md |
| Constraint coherence | README install guide updated in the same change | PUBLISH.md mono-version policy |
| Transitive xml conflict | `dependency_overrides: xml: 7.1.0` | pubspec.yaml |
| Heavy-dependency containment | Companion split (issue #1661) | Repo boundary |

Sources: [PUBLISH.md](PUBLISH.md#L22-L25), [pubspec.yaml](pubspec.yaml#L20-L23)

## Development vs. Published Resolution

The dependency-resolution story has **evolved**, and understanding that evolution is key to reading the repo correctly. The original split (0.1.0) shipped with a local-sibling `dependency_overrides` entry pointing `zuraffa` at `../zuraffa` for development. That entry was then **dropped for good** in 0.1.1 once zuraffa 7.x was published, because the hosted `zuraffa: ^7.6.1` constraint resolves on its own. `PUBLISH.md` codifies the end state: there is nothing to remove before publishing and nothing to restore afterwards.

Sources: [CHANGELOG.md](CHANGELOG.md#L44-L57), [PUBLISH.md](PUBLISH.md#L5-L10)

```mermaid
graph LR
    subgraph "Historical (0.1.0)"
    A1["hosted zuraffa ^7.0.0"] --> A2["+ local path override ../zuraffa"]
    end
    subgraph "Current (0.1.1+ / 7.6.1)"
    B1["hosted zuraffa ^7.6.1"] --> B2["resolves on its own · no path pin"]
    end
    A2 -->|"override dropped for good"| B2
```

Note that the current `pubspec.yaml` carries **no** `zuraffa` path override — only the `xml` override remains. The README's development section and the CI workflow still describe checking out a sibling core (`zuraffa-core`) and `sed`-ing a `path: ../zuraffa` override into place; the manifest itself carries none of this — only the README and the workflow still reference it — and that narrative reflects the older resolution model, not the manifest as it stands today. Document this as an observed drift, not as current behavior.

Sources: [pubspec.yaml](pubspec.yaml#L11-L23), [README.md](README.md#L59-L74), [ci.yml](.github/workflows/ci.yml#L15-L22)

## Module Interaction Inside the Companion

Internally the companion is a small, layered surface. `MinioClient` is a thin Result-style wrapper over the `zuraffa_minio` delegate. `MinIOArtifactHook` extends the core `ArtifactHook` and drives uploads through `MinioClient`. `MinIOUploadHook` is a deprecated backward-compatible alias that simply **delegates** to `MinIOArtifactHook`, preserving the old constructor shape while forwarding `id`, `priority`, `shouldPublish`, and `onPublish`. The public library file re-exports all three as the package's single import surface.

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L8-L10), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L13-L78), [minio_client.dart](lib/src/minio_client.dart#L33-L75)

```mermaid
classDiagram
    class ArtifactHook {
      <<core zuraffa>>
      +String id
      +int priority
      +shouldPublish(ctx)
      +onPublish(ctx)
    }
    class MinioClient {
      +endpoint
      +putObject()
      +getObject()
    }
    class MinIOArtifactHook {
      +MinioClient client
      +String bucket
      +onPublish(ctx)
    }
    class MinIOUploadHook {
      <<deprecated>>
      +MinIOArtifactHook _delegate
    }
    ArtifactHook <|-- MinIOArtifactHook
    ArtifactHook <|-- MinIOUploadHook
    MinIOArtifactHook --> MinioClient : uses
    MinIOUploadHook --> MinIOArtifactHook : delegates to
    MinioClient --> zuraffa_minio : wraps
```

The architectural payoff of this layering is that the companion depends *inward* on the core abstraction (`ArtifactHook`) and *outward* on the heavy fork (`zuraffa_minio`) only through one wrapper class — so the isolation boundary is a single seam, not scattered across the codebase.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L85-L137), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L19-L39)

## Where to Go Next

Having established *why* the companion exists and *how* its dependencies are isolated, continue into the design of the wrapper itself and the hook dispatch mechanism, then follow the release and compatibility lifecycle:

- [Result-Style Wrapper Design over zuraffa_minio](7-result-style-wrapper-design-over-zuraffa_minio) — how `MinioClient` reshapes the fork's API.
- [Artifact Publisher Hook Registry and Priority Dispatch](8-artifact-publisher-hook-registry-and-priority-dispatch) — how the core registry selects and orders hooks.
- [Fleet Mono-Versioning and pub.dev Publishing Workflow](16-fleet-mono-versioning-and-pub-dev-publishing-workflow) — the release mechanics behind the version contract.
- [Backward Compatibility and API Migration](17-backward-compatibility-and-api-migration) — the migration map for consumers moving off the core.