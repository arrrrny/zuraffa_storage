This page takes you from zero to a working MinIO/S3 upload in a handful of minutes. By the end you will have installed **zuraffa_storage**, enabled the storage capability in a Zuraffa project, created a `MinioClient`, pushed your first object into a bucket, and — optionally — wired an artifact hook so the framework uploads artifacts for you. Every step uses only the real, verifiable API surface of version 7.6.1; no prior object-storage experience is assumed.

Sources: [pubspec.yaml](pubspec.yaml#L1-L16), [README.md](README.md#L14-L55)

## What You Need Before You Start

The package is a thin, forgiving wrapper, but it still needs a reachable S3-compatible server and a matching Zuraffa core version. Confirm the four prerequisites below before writing any code, because each one maps to a common first-run failure.

| Prerequisite | Requirement | Why it matters |
|--------------|-------------|----------------|
| Dart SDK | `^3.11.0` | Declared as the package's SDK constraint; older SDKs cannot resolve the package |
| Zuraffa core | `zuraffa: ^7.6.1` | The hooks extend `ArtifactHook` from core, and the package is mono-versioned with the fleet |
| Storage server | A running MinIO or S3-compatible endpoint with access + secret keys | `MinioClient` talks to it over HTTPS/HTTP using path-style addressing |
| Package access | Network access to pub.dev | Installation is a normal hosted dependency fetch |

Sources: [pubspec.yaml](pubspec.yaml#L8-L15), [minio_client.dart](lib/src/minio_client.dart#L50-L75), [README.md](README.md#L35-L41)

## The Path to Your First Upload

The whole journey is five sequential steps. Each step is verifiable on its own, so if something breaks you always know which stage failed.

```mermaid
flowchart TD
    A["1. Install<br/>dart pub add zuraffa_storage"] --> B["2. Enable capability<br/>zfa plugin enable storage"]
    B --> C["3. Import the barrel<br/>package:zuraffa_storage/zuraffa_storage.dart"]
    C --> D["4. Create MinioClient<br/>endpoint + keys + region"]
    D --> E["5. ensureBucket + putObject<br/>returns true on success"]
    E --> F{"Optional:<br/>auto-publish?"}
    F -->|yes| G["Register MinIOArtifactHook<br/>ArtifactPublisher.instance.register"]
    F -->|no| H["Done — verify with<br/>statObject / listObjects"]
    G --> H
```

Sources: [README.md](README.md#L35-L55), [minio_client.dart](lib/src/minio_client.dart#L160-L182), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L63-L84)

## Step 1 — Install the Package

Add the package to your Zuraffa project with a single command. This pulls in the maintained `zuraffa_minio` fork and `logging`, which are the only runtime dependencies beyond core.

```bash
dart pub add zuraffa_storage
```

If the command reports a version-solving conflict, the usual cause is a `zuraffa` constraint older than `^7.6.1` — the storage package is versioned in lockstep with the core release, currently `7.6.1`.

Sources: [README.md](README.md#L35-L41), [pubspec.yaml](pubspec.yaml#L1-L18), [CHANGELOG.md](CHANGELOG.md#L1-L3)

## Step 2 — Enable the Storage Capability

Zuraffa projects gate optional capabilities behind the `zfa` CLI. Enable storage once per project so the framework recognizes the capability you just installed.

```bash
zfa plugin enable storage
```

This is a project-level switch, not a Dart API call — it is the same workflow covered in depth in [Enabling the Storage Capability in Zuraffa Projects](5-enabling-the-storage-capability-in-zuraffa-projects).

Sources: [README.md](README.md#L43-L55)

## Step 3 — Import the Public Surface

There is exactly one import to remember. The barrel file re-exports all three classes — `MinioClient`, `MinIOArtifactHook`, and the deprecated `MinIOUploadHook` — so you never need to reach into `lib/src/`.

```dart
import 'package:zuraffa_storage/zuraffa_storage.dart';
```

Keeping a single import path is deliberate: internal helpers such as the header sanitizers stay private, and the deprecated alias remains available for old code without polluting your imports.

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L13-L19)

## Step 4 — Create Your First Client and Upload

Construct the client with your endpoint and credentials, ensure the bucket exists, then upload. Note the two conventions that trip up beginners: the **endpoint must include the scheme and port** (for example `http://localhost:9000`), and the bucket must exist before a `putObject` succeeds — `ensureBucket` creates it if missing and is safe to call repeatedly.

| Parameter | Required | Default | Notes |
|-----------|----------|---------|-------|
| `endpoint` | Yes | — | Must include scheme and port; `https` switches on SSL automatically |
| `accessKey` | Yes | — | Your MinIO username / S3 access key |
| `secretKey` | Yes | — | Your MinIO password / S3 secret key |
| `region` | No | `us-east-1` | MinIO's default region |
| `pathStyle` | No | `true` | Required for MinIO; set `false` only for AWS virtual-hosted buckets |

```dart
import 'package:zuraffa_storage/zuraffa_storage.dart';

Future<void> main() async {
  final client = MinioClient(
    endpoint: 'http://localhost:9000',
    accessKey: 'minioadmin',
    secretKey: 'minioadmin',
  );

  await client.ensureBucket('artifacts'); // creates it if missing

  final ok = await client.putObject(
    bucket: 'artifacts',
    key: 'hello/world.txt',
    data: 'Hello from zuraffa_storage',
    contentType: 'text/plain',
  );

  print(ok ? 'uploaded ✔' : 'upload failed — see logs');
}
```

The crucial property for beginners is that **`putObject` returns `bool` and never throws**. Failures are logged through the `logging` package at `SEVERE` level and surface as `false`, so a failed upload cannot crash your app — you branch on the return value instead of wrapping calls in `try`/`catch`. Binary payloads use the sibling method `putObjectBytes` with a `Uint8List` body.

Sources: [minio_client.dart](lib/src/minio_client.dart#L33-L79), [minio_client.dart](lib/src/minio_client.dart#L97-L121), [minio_client.dart](lib/src/minio_client.dart#L153-L208), [example/README.md](example/README.md#L6-L24)

## Step 5 (Optional) — Let the Framework Upload Artifacts for You

If your goal is automatic persistence of build, scan, or failure artifacts rather than manual uploads, register a hook instead of calling the client yourself. The `fromParams` factory builds the client for you, and `pathPrefix` groups everything under an environment folder such as `prod/`.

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

Once registered, the hook publishes every artifact the framework emits, storing text via `putObject` and binary data via `putObjectBytes`, with keys shaped as `{pathPrefix}{reason}/{source}/{label}/{id}.{extension}`. If you are migrating older code, `MinIOUploadHook` still compiles — it is a `@deprecated` alias that forwards every call to `MinIOArtifactHook`, so there is a single real implementation. The full hook lifecycle is covered in [Publishing Build and Failure Artifacts with Upload Hooks](4-publishing-build-and-failure-artifacts-with-upload-hooks).

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L18-L84), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L133-L177), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L179-L232), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L13-L63)

## Confirm It Worked

Three read-back calls are enough to prove the round trip without leaving your Dart program. All of them follow the same no-throw contract: `statObject` returns `null` on failure, and `listObjects` returns an empty list.

```dart
final stat = await client.statObject('artifacts', 'hello/world.txt');
print(stat?.size);                       // byte count, or null

final objects = await client.listObjects('artifacts', prefix: 'hello/');
print(objects.map((o) => o.key));        // [hello/world.txt]

final url = await client.presignedGetObject('artifacts', 'hello/world.txt');
print(url);                              // time-limited, credential-free URL
```

Presigned URLs default to a seven-day expiry (`604800` seconds), which makes them convenient for handing a download link to a browser or a teammate without distributing your secret key.

Sources: [minio_client.dart](lib/src/minio_client.dart#L210-L225), [minio_client.dart](lib/src/minio_client.dart#L311-L327), [minio_client.dart](lib/src/minio_client.dart#L360-L395), [minio_client.dart](lib/src/minio_client.dart#L401-L411)

## Where Your Code Lives

A minimal consuming project stays tiny — the storage package adds no scaffolding of its own, so you only add the dependency and your wiring file.

```text
my_zuraffa_app/
├── pubspec.yaml        # zuraffa ^7.6.1 + zuraffa_storage ^7.6.1
└── bin/
    └── main.dart       # MinioClient creation + hook registration
```

Sources: [pubspec.yaml](pubspec.yaml#L1-L18), [README.md](README.md#L43-L55), [example/README.md](example/README.md#L1-L33)

## When Something Goes Wrong

Because every method logs and returns a sentinel value instead of throwing, the log output is your primary diagnostic. The table below maps the most common first-run symptoms to their verified cause.

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `putObject` returns `false` | Bucket does not exist, or credentials/endpoint are wrong | Call `ensureBucket` first; verify endpoint includes scheme and port |
| Version solving fails on `dart pub add` | `zuraffa` constraint below `^7.6.1` | Raise the core constraint to `^7.6.1` (fleet mono-versioning) |
| `statObject` returns `null` | Key typo or object never uploaded | Confirm the exact key with `listObjects` and its `prefix` filter |
| `zfa plugin enable storage` not recognized | The `zfa` CLI from core is missing or the project is not initialized | Install/enable via the core workflow described in [Enabling the Storage Capability in Zuraffa Projects](5-enabling-the-storage-capability-in-zuraffa-projects) |
| No visible error, only `false` | The `logging` package has no listener attached | Subscribe to `Logger.root.onRecord` to surface `SEVERE` messages |

Sources: [minio_client.dart](lib/src/minio_client.dart#L88-L121), [minio_client.dart](lib/src/minio_client.dart#L178-L182), [minio_client.dart](lib/src/minio_client.dart#L314-L327), [README.md](README.md#L35-L55)

## Where to Go Next

You now have a working upload path. Follow the **Get Started** tier in order to complete your foundation, then branch into the deep dives that match your goal.

1. **[Configuring and Using the S3/MinIO Object Client](3-configuring-and-using-the-s3-minio-object-client)** — the complete `MinioClient` surface: buckets, objects, listing, metadata, and presigned URLs.
2. **[Publishing Build and Failure Artifacts with Upload Hooks](4-publishing-build-and-failure-artifacts-with-upload-hooks)** — hook registration, priority dispatch, and key structuring in practice.
3. **[Enabling the Storage Capability in Zuraffa Projects](5-enabling-the-storage-capability-in-zuraffa-projects)** — the full `zfa plugin enable storage` workflow.
4. **[Companion Package Architecture and Dependency Isolation](6-companion-package-architecture-and-dependency-isolation)** — why this package exists separately from core.

For the *why* behind what you just did, continue with [Reason-First Object Key Structuring and Folder Normalization](9-reason-first-object-key-structuring-and-folder-normalization) and [Environment-Driven MinIO Integration Testing](14-environment-driven-minio-integration-testing), the latter showing how the repository's own integration suite is driven by `MINIO_ENDPOINT`, `MINIO_ACCESS_KEY`, `MINIO_SECRET_KEY`, and `MINIO_BUCKET` environment variables.