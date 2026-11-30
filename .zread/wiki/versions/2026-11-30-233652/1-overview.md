Welcome to **zuraffa_storage**, the optional S3/MinIO storage capability for the [Zuraffa](https://pub.dev/packages/zuraffa) framework. This page is your starting point: it explains what this package is, why it exists as a separate package, what it gives you, and how the pieces fit together. By the end you will understand the shape of the codebase well enough to follow any of the deeper guides in this wiki. No prior exposure to Zuraffa or object storage is assumed — every concept is introduced from first principles.

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11), [README.md](README.md#L14-L33)

## Why a Separate "Companion" Package?

The single most important idea to understand about this repository is that it is a **companion package**, not a core dependency. Object storage support pulls in a heavyweight dependency stack — the maintained `zuraffa_minio` fork of the abandoned `minio` package — and the Zuraffa maintainers did not want every application to pay that cost. So the storage code was extracted out of the core `package:zuraffa` into its own package (tracked as issue [#1661](https://github.com/arrrrny/zuraffa/issues/1661)). Applications that never touch MinIO simply never install this package, and their dependency graph stays lean. If you are coming from Zuraffa 6.x or earlier, these APIs used to live inside the core package; the core `CHANGELOG.md` carries the full migration map.

Because it is a companion, this package declares a normal hosted dependency on `zuraffa: ^7.6.1` and is versioned in lockstep with the rest of the Zuraffa fleet — every package in the family shares one version number. This is why the version in `pubspec.yaml` always matches the core release.

Sources: [pubspec.yaml](pubspec.yaml#L1-L23), [README.md](README.md#L16-L41), [CHANGELOG.md](CHANGELOG.md#L50-L57)

## What the Package Gives You

The public surface is deliberately small — three classes, all re-exported from a single library file. The table below summarizes each one and the job it does, so you can decide which guide to read next.

| Export | Kind | What it does | Typical use |
|--------|------|--------------|-------------|
| `MinioClient` | Class | A thin, **Result-style** wrapper over `zuraffa_minio` for buckets, objects, listing, and presigned URLs | Talk to any S3/MinIO server directly |
| `MinIOArtifactHook` | Class | An `ArtifactHook` that publishes artifacts (text or binary) to a bucket with reason-first keys | Auto-persist build/scan/debug artifacts |
| `MinIOUploadHook` | Class | A `@deprecated` backward-compatible alias that delegates to `MinIOArtifactHook` | Keep old code compiling |

The `MinioClient` never throws on failure — every method returns a plain value (`bool`, a nullable object, or an empty list) and logs the error, which makes it forgiving for beginners. The two hooks plug into Zuraffa's `ArtifactPublisher` registry, meaning you register them once and the framework calls them whenever an artifact is produced.

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L8-L10), [minio_client.dart](lib/src/minio_client.dart#L9-L75), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L85-L177), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L13-L39)

## Architecture at a Glance

The diagram below shows how the three exports relate to each other and to the outside world. Read it top to bottom: your application code sits at the top, the two hooks and the client sit in the middle, and the external systems (the Zuraffa core registry and the MinIO/S3 server) sit at the bottom. The key insight is that the hooks are **thin orchestrators** — they build a structured object key and metadata, then delegate the actual network work to `MinioClient`, which in turn delegates to the `zuraffa_minio` fork.

```mermaid
graph TD
    App["Your Application Code"] -->|register| Registry["ArtifactPublisher (Zuraffa core)"]
    App -->|direct calls| Client["MinioClient"]
    Registry -->|onPublish| ArtifactHook["MinIOArtifactHook"]
    ArtifactHook -->|putObject / putObjectBytes| Client
    UploadHook["MinIOUploadHook (deprecated)"] -.->|delegates to| ArtifactHook
    Client -->|wraps| Fork["zuraffa_minio (maintained fork)"]
    Fork -->|HTTPS / S3 API| Minio[("MinIO / S3 Server")]
```

The arrows tell the story of **dependency isolation**: the deprecated `MinIOUploadHook` holds a private `MinIOArtifactHook` and forwards every call to it, so there is exactly one real implementation. `MinioClient` holds a private `official.Minio` delegate and exposes a friendlier surface. This layered design is explored fully in [Companion Package Architecture and Dependency Isolation](6-companion-package-architecture-and-dependency-isolation) and [Result-Style Wrapper Design over zuraffa_minio](7-result-style-wrapper-design-over-zuraffa_minio).

Sources: [minio_client.dart](lib/src/minio_client.dart#L33-L79), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L179-L232), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L19-L78)

## How Artifacts Are Organized in the Bucket

One design decision beginners notice immediately is that uploaded objects are **not** stored under flat, random names. The `MinIOArtifactHook` builds keys using a **reason-first** pattern, grouping by *what happened*, then *where it came from*, then *what kind of thing it is*, with the entity ID as the filename:

```
{pathPrefix}{reason}/{source}/{label}/{id}.{extension}
```

For example, a network failure screenshot becomes `prod/failure/network_client/request_failed/01923456-7890-abcd.html`. This makes browsing the bucket in the MinIO console intuitive — you drill down from "failures" to a specific source to a specific label. The hook also enriches each object with `x-amz-meta-*` headers (reason, source, label, trace/span IDs) and auto-detects the file extension from the content type. These behaviors are detailed in [Reason-First Object Key Structuring and Folder Normalization](9-reason-first-object-key-structuring-and-folder-normalization) and [Content-Type Detection and Extension Mapping](11-content-type-detection-and-extension-mapping).

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L24-L61), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L340-L430)

## Project Structure

The repository is intentionally small. Here is the layout you will be working with, annotated with the role each part plays:

```text
zuraffa_storage/
├── lib/
│   ├── zuraffa_storage.dart        # Public barrel — exports the three classes
│   └── src/
│       ├── minio_client.dart        # MinioClient + ObjectStat/ObjectInfo
│       ├── minio_artifact_hook.dart # MinIOArtifactHook (primary hook)
│       └── minio_upload_hook.dart   # MinIOUploadHook (deprecated alias)
├── test/
│   ├── artifact_publisher_test.dart          # Unit tests (no server needed)
│   └── artifact_publisher_integration_test.dart  # Env-driven real-MinIO tests
├── example/README.md               # Minimal usage snippets
├── pubspec.yaml                    # Deps: zuraffa, zuraffa_minio, logging
├── CHANGELOG.md                    # Fleet mono-version release history
├── PUBLISH.md                      # Release steps & mono-version policy
└── .github/workflows/ci.yml        # Format → analyze → test pipeline
```

The `lib/src/` split keeps the public barrel clean while allowing internal helpers (like the file-private `_dataSizeOf` and the sanitizers) to stay private. The two test files reflect a deliberate quality strategy: fast unit tests that run anywhere, plus an integration suite that only runs when MinIO environment variables are present. Both are covered in [Unit Testing with Capturing Fakes and Hook Isolation](13-unit-testing-with-capturing-fakes-and-hook-isolation) and [Environment-Driven MinIO Integration Testing](14-environment-driven-minio-integration-testing).

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L1-L10), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L1-L22), [ci.yml](.github/workflows/ci.yml#L1-L40)

## Suggested Reading Path

This wiki is organized into three progressive tiers. As a beginner, follow the **Get Started** tier in order, then branch into the **Deep Dive** pages that match your goal.

1. **[Quick Start](2-quick-start)** — install the package, enable the capability, and run your first upload in minutes.
2. **[Configuring and Using the S3/MinIO Object Client](3-configuring-and-using-the-s3-minio-object-client)** — learn the full `MinioClient` surface (buckets, objects, listing, presigned URLs).
3. **[Publishing Build and Failure Artifacts with Upload Hooks](4-publishing-build-and-failure-artifacts-with-upload-hooks)** — wire the hooks into the `ArtifactPublisher` registry.
4. **[Enabling the Storage Capability in Zuraffa Projects](5-enabling-the-storage-capability-in-zuraffa-projects)** — the `zfa plugin enable storage` workflow.

Once comfortable, the **Deep Dive** tier explains the *why* behind the design — start with [Companion Package Architecture and Dependency Isolation](6-companion-package-architecture-and-dependency-isolation) for the big picture, then explore key structuring, metadata sanitization, testing, and the release lifecycle as your needs dictate.