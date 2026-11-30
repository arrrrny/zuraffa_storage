Installing a package and *enabling* a capability are two different acts, and beginners routinely conflate them. This page isolates the middle step of the storage onboarding journey — the project-level switch that tells the Zuraffa framework "this project uses object storage" — so you can perform it deliberately, verify it, and know exactly where it sits relative to installing the package and registering a hook. By the end you will understand what `zfa plugin enable storage` actually changes, what must be true before you run it, and how to confirm the capability is live in your project.

Sources: [README.md](README.md#L43-L55), [pubspec.yaml](pubspec.yaml#L1-L16)

## What "Enabling" Means — and What It Does Not

The storage capability reaches your project through **three distinct actions**, and keeping them separate is the single most useful mental model on this page. *Installing* fetches the code onto your machine, *enabling* flips a project-level switch the framework reads, and *registering* wires a concrete hook into the runtime registry. Enabling is deliberately not a Dart API call — it is a command you run once per project through the `zfa` command-line tool that ships with Zuraffa core, and it is the step this page covers in full.

| Action | How you do it | Scope | What it changes |
|--------|---------------|-------|-----------------|
| Install | `dart pub add zuraffa_storage` | Your machine's package cache + `pubspec.yaml` | Adds the dependency so the code is resolvable |
| **Enable** | `zfa plugin enable storage` | The project (one-time) | Records that the project uses the storage capability |
| Register | `ArtifactPublisher.instance.register(hook)` | The running process | Attaches a concrete `MinIOArtifactHook` that uploads artifacts |

Sources: [README.md](README.md#L35-L55), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L63-L84)

The reason enabling exists as its own step is architectural: `zuraffa_storage` is an **optional companion package** that carries a heavyweight dependency stack, so the core framework keeps the capability gated behind an explicit opt-in rather than assuming every project wants it. Enabling is how a project declares that opt-in; the code that actually performs the opt-in lives in the core `zuraffa` package and its `zfa` CLI, not in this repository, which is why the switch is a project concern rather than a library call.

Sources: [README.md](README.md#L14-L24), [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L6)

## The Enabling Workflow at a Glance

The diagram below traces the full path from an uninitialized project to a project that recognizes the storage capability. Read it top to bottom: the first two boxes are the enabling concern this page owns, and the shaded tail shows what becomes possible only *after* the switch is on.

```mermaid
flowchart TD
    A["Project with zuraffa ^7.6.1"] --> B["Install companion<br/>dart pub add zuraffa_storage"]
    B --> C["Enable capability<br/>zfa plugin enable storage"]
    C --> D{"Capability<br/>recognized?"}
    D -->|yes| E["Import barrel<br/>package:zuraffa_storage/zuraffa_storage.dart"]
    E --> F["Register MinIOArtifactHook<br/>ArtifactPublisher.instance.register"]
    D -->|no| G["Troubleshoot:<br/>is zfa CLI present?<br/>is project initialized?"]
    G --> C
```

Sources: [README.md](README.md#L35-L55), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L63-L84)

## Prerequisites to Check First

Because enabling is a project-level operation driven by the core CLI, it inherits the core's version and tooling requirements. Confirm the four items below before running the command; each maps to a failure mode that otherwise surfaces as a confusing "command not recognized" or a version-solving error later.

| Prerequisite | Requirement | Why it matters for enabling |
|--------------|-------------|-----------------------------|
| Dart SDK | `^3.11.0` | The package's declared SDK constraint; older SDKs cannot resolve the install step that precedes enabling |
| Zuraffa core | `zuraffa: ^7.6.1` | The `zfa` CLI and the `ArtifactHook` contract come from core, and the fleet is mono-versioned |
| The `zfa` CLI | Available on your PATH | `zfa plugin enable storage` is a core CLI command, not a Dart function |
| Storage server | A reachable MinIO/S3 endpoint with access + secret keys | The capability is only useful once a `MinioClient` can reach a server |

Sources: [pubspec.yaml](pubspec.yaml#L8-L15), [README.md](README.md#L35-L55), [minio_client.dart](lib/src/minio_client.dart#L50-L75)

## Step 1 — Install the Companion Package

Run the install first, because enabling presupposes the capability's code is present. A single command adds `zuraffa_storage` and pulls in its only runtime dependencies beyond core — the maintained `zuraffa_minio` fork and `logging`.

```bash
dart pub add zuraffa_storage
```

If version solving fails here, the usual cause is a `zuraffa` constraint older than `^7.6.1`; the storage package is versioned in lockstep with the core release, currently `7.6.1`, so the two constraints must agree.

Sources: [README.md](README.md#L35-L41), [pubspec.yaml](pubspec.yaml#L1-L18), [CHANGELOG.md](CHANGELOG.md#L1-L3)

## Step 2 — Enable the Capability with the `zfa` CLI

This is the heart of the page. With the package installed, flip the project-level switch so the framework recognizes the storage capability you just added.

```bash
zfa plugin enable storage
```

Treat this as a **one-time, project-scoped** action — you run it once per project, not per build or per run. It is intentionally not a Dart API: there is no `enableStorage()` function to call, because the switch is recorded by the core tooling and read by the framework. If you are following the [Quick Start](2-quick-start), this is Step 2 of that five-step path, and the remainder of that page picks up right after this command succeeds.

Sources: [README.md](README.md#L43-L55)

## Step 3 — Confirm the Capability Is Live

Enabling is only meaningful if the code it unlocks is reachable, so the confirming move is to import the single public barrel and register a hook. There is exactly one import to remember — the barrel re-exports all three classes (`MinioClient`, `MinIOArtifactHook`, and the deprecated `MinIOUploadHook`), so you never reach into `lib/src/`.

```dart
import 'package:zuraffa_storage/zuraffa_storage.dart';

final hook = MinIOArtifactHook.fromParams(
  endpoint: 'http://localhost:9000',
  accessKey: 'minioadmin',
  secretKey: 'minioadmin',
  bucket: 'artifacts',
  pathPrefix: 'prod/',
  ensureBucketExists: true,
);

ArtifactPublisher.instance.register(hook);
```

Once the hook is registered against the `ArtifactPublisher.instance` singleton, the framework routes every emitted artifact through it — storing text via `putObject` and binary data via `putObjectBytes`, with keys shaped as `{pathPrefix}{reason}/{source}/{label}/{id}.{extension}`. The hook does not override `shouldPublish`, so it accepts every context by default; if you need to gate which artifacts upload, that filtering is covered in the hook-publishing guide rather than here.

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L18-L84), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L350-L383)

## What an Enabled Project Looks Like

The storage package adds no scaffolding of its own, so an enabled project stays tiny — you add the dependency, flip the switch, and keep your wiring in one file. The tree below is the whole footprint on the consuming side.

```text
my_zuraffa_app/
├── pubspec.yaml        # zuraffa ^7.6.1 + zuraffa_storage ^7.6.1
└── bin/
    └── main.dart       # import barrel + register MinIOArtifactHook
```

Sources: [pubspec.yaml](pubspec.yaml#L1-L18), [README.md](README.md#L43-L55), [example/README.md](example/README.md#L1-L33)

## When Enabling Does Not Take

Because the switch is a core CLI concern, the failures you will hit are tooling failures, not Dart errors. The table below maps the common symptoms to their verified cause and fix.

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `zfa plugin enable storage` not recognized | The `zfa` CLI from core is missing, or the project is not initialized | Install/enable via the core workflow; confirm `zuraffa: ^7.6.1` is resolved |
| Version solving fails on `dart pub add` | `zuraffa` constraint below `^7.6.1` | Raise the core constraint to `^7.6.1` (fleet mono-versioning) |
| Enabled, but nothing uploads | No hook registered after enabling | Register a `MinIOArtifactHook` via `ArtifactPublisher.instance.register(...)` |
| Uploads run but no visible error | The `logging` package has no listener attached | Subscribe to `Logger.root.onRecord` to surface `SEVERE` messages |
| `putObject` returns `false` after enabling | Bucket missing, or endpoint/credentials wrong | Call `ensureBucket` first; verify the endpoint includes scheme and port |

Sources: [README.md](README.md#L35-L55), [minio_client.dart](lib/src/minio_client.dart#L88-L121), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L63-L84)

## Where to Go Next

You have enabled the capability and confirmed it is live. Continue the **Get Started** tier to round out your foundation, then branch into the deep dives that match your goal.

1. **[Configuring and Using the S3/MinIO Object Client](3-configuring-and-using-the-s3-minio-object-client)** — the complete `MinioClient` surface: buckets, objects, listing, metadata, and presigned URLs.
2. **[Publishing Build and Failure Artifacts with Upload Hooks](4-publishing-build-and-failure-artifacts-with-upload-hooks)** — hook registration, priority dispatch, and key structuring in practice.
3. **[Companion Package Architecture and Dependency Isolation](6-companion-package-architecture-and-dependency-isolation)** — *why* the capability is a separately gated companion package.

For the reasoning behind the switch and the package boundary, continue with [Companion Package Architecture and Dependency Isolation](6-companion-package-architecture-and-dependency-isolation); to see the capability exercised against a real server, read [Environment-Driven MinIO Integration Testing](14-environment-driven-minio-integration-testing).