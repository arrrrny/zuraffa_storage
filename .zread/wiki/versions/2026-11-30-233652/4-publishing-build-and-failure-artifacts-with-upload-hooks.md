This page is a practical, task-oriented guide to wiring the `zuraffa_storage` upload hooks into a Zuraffa project so that generated artifacts — build outputs, failure captures, scan images, and debug snapshots — are persisted to an S3/MinIO bucket. It covers the two publishing paths (awaited and fire-and-forget), the two registration styles, the reason-first object-key layout, metadata enrichment, content-type handling, and the deprecated `MinIOUploadHook` alias. The hook itself is a thin bridge: the `ArtifactPublisher` registry, `ArtifactContext`, and the `Zuraffa` static facade live in the core `zuraffa` package, while this companion package contributes `MinIOArtifactHook` and the `MinioClient` it uploads through.

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L1-L13)

## How the Publish Flow Works
An upload hook is a listener on the core `ArtifactPublisher` singleton. When application code calls `publish(...)`, the publisher wraps the payload in an `ArtifactContext`, iterates registered hooks in priority order, asks each hook `shouldPublish(context)`, and — if the hook accepts — invokes `onPublish(context)`. `MinIOArtifactHook` implements that contract by translating the context into an S3 object key plus `x-amz-meta-*` headers and delegating the actual PUT to `MinioClient`. The flow below traces a single artifact from the call site to the bucket.

```mermaid
flowchart TD
    A["App code calls<br/>ArtifactPublisher.publish(...)"] --> B["Publisher builds<br/>ArtifactContext"]
    B --> C{"Iterate hooks<br/>by priority"}
    C --> D{"hook.shouldPublish(ctx)?"}
    D -- "false" --> C
    D -- "true" --> E["hook.onPublish(ctx)"]
    E --> F["MinIOArtifactHook:<br/>build key + metadata"]
    F --> G{"ensureBucketExists<br/>on first upload?"}
    G -- "yes" --> H["client.ensureBucket(bucket)"]
    G -- "no" --> I["client.putObject / putObjectBytes"]
    H --> I
    I --> J["Object stored under<br/>bucket/key"]
```

The publisher guarantees isolation: a hook that throws does not prevent the remaining hooks from running, and a hook whose `shouldPublish` returns `false` is simply skipped. This means the MinIO hook can coexist with other hooks (logging, local disk, etc.) without coupling their success or failure together.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L85-L232), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L252-L313)

## Registering the Hook
There are two equivalent registration styles. **Option A** injects a pre-built `MinioClient`, which is the recommended approach for dependency injection and unit testing because the client can be a capturing fake. **Option B** uses the `fromParams` convenience factory, which constructs the client from endpoint credentials in one call. Both produce a `MinIOArtifactHook` with `id = 'minio-artifact'` and `priority = 100`, and both register against the same `ArtifactPublisher.instance` singleton.

| Style | Constructor | Best for | Client control |
|-------|-------------|----------|----------------|
| Option A | `MinIOArtifactHook(client: ..., bucket: ...)` | DI, testing, shared client | Full — you own the `MinioClient` |
| Option B | `MinIOArtifactHook.fromParams(endpoint: ..., accessKey: ..., secretKey: ..., bucket: ...)` | Quick setup, scripts | None — factory builds it |

```dart
// Option A — injected client (recommended)
ArtifactPublisher.instance.register(MinIOArtifactHook(
  client: MinioClient(
    endpoint: 'http://localhost:9000',
    accessKey: 'minioadmin',
    secretKey: 'minioadmin',
  ),
  bucket: 'artifacts',
));

// Option B — convenience factory
ArtifactPublisher.instance.register(MinIOArtifactHook.fromParams(
  endpoint: 'http://localhost:9000',
  accessKey: 'minioadmin',
  secretKey: 'minioadmin',
  bucket: 'artifacts',
  pathPrefix: 'prod/',
));
```

The hook exposes several tuning parameters beyond credentials and bucket. `pathPrefix` prepends an environment segment (e.g. `'prod/'`) to every key; `ensureBucketExists` creates the bucket on first upload if it is missing; `includeReasonInKey` and `includeSourceInKey` control whether the reason and source become folder segments; and `extensionOverrides` lets you remap file extensions per content type. All default to the reason-first, source-included layout with built-in extension mapping.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L85-L177), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L133-L148)

## Publishing Artifacts
Once a hook is registered, publishing is a single call. The awaited `publish(...)` resolves after all hooks have run, so the object is retrievable immediately. The fire-and-forget `publishFireAndForget(...)` schedules the work and returns at once — the integration test asserts it returns in under 100 ms — which is ideal for hot paths where upload latency must not block the caller. Both accept the same descriptive fields: `id`, `contentType`, `reason`, `source`, `label`, `metadata`, and `pathSegments`.

| Method | Returns | Blocks caller | Use when |
|--------|---------|---------------|----------|
| `ArtifactPublisher.instance.publish(...)` | `Future<void>` | Yes — upload completes first | You need the object available immediately |
| `ArtifactPublisher.instance.publishFireAndForget(...)` | `void` | No — schedules and returns | Hot path, latency-sensitive |
| `Zuraffa.publishArtifact(...)` | `void` | No — static fire-and-forget | Minimal ceremony via the static facade |
| `Zuraffa.publishArtifactAwaited(...)` | `Future<void>` | Yes — static awaited | Static facade, awaited semantics |

```dart
// Awaited — object is retrievable when this returns
await ArtifactPublisher.instance.publish(
  html,
  id: taskId,
  contentType: 'text/html; charset=utf-8',
  reason: 'failure',
  source: 'ParsingProvider',
  label: 'ParsingFailed',
  metadata: {'url': 'https://example.com/product/123'},
);

// Fire-and-forget — returns immediately
ArtifactPublisher.instance.publishFireAndForget(
  'fire and forget content',
  id: taskId,
  contentType: 'text/plain; charset=utf-8',
  reason: 'custom',
  source: 'SpeedTest',
  label: 'async_test',
);
```

The `reason` field is the primary grouping key and is conventionally one of `failure`, `scan`, `debug`, `success`, or `custom`; it becomes the top-level folder in the bucket. The `source` identifies the producing component (e.g. `ParsingProvider`, `BarcodeScanner`) and the `label` names the artifact kind (e.g. `ParsingFailed`, `product_photo`). Because the key is deterministic from `id` + `label` + `reason` + `source`, republishing the same identifiers overwrites the prior object — an idempotent update rather than a duplicate.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L217-L241), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L378-L434), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L441-L503)

## Understanding the Object Key
`MinIOArtifactHook` builds keys with a **reason-first** structure so that browsing the bucket mirrors how you think about failures: group by *what happened*, then *where it came from*, then *what kind*, with the entity ID as the filename. The full template is `{pathPrefix}{reason}/{source}/{label}/{pathSegments}/{id}.{extension}`, where `pathPrefix`, `source`, and `pathSegments` are optional and `source`/`label` are normalized from PascalCase or camelCase to snake_case folder names.

```
prod/failure/network_client/request_failed/01923456-7890-abcd.html
prod/scan/image_capture/product_photo/01923456-7890-abcd.jpg
staging/debug/checkpoint_tool/workflow_step/01923456-7890-abcd.png
```

| Segment | Source field | Required | Example |
|---------|--------------|----------|---------|
| Environment prefix | `pathPrefix` | No | `prod/` |
| Reason folder | `reason` | Yes (unless `includeReasonInKey=false`) | `failure/` |
| Source folder | `source` | No (unless `includeSourceInKey`) | `network_client/` |
| Label folder | `label` (defaults to `artifact`) | Yes | `request_failed/` |
| Extra segments | `pathSegments` | No | `tr/gratis/` |
| Filename | `id` | Yes | `01923456-...` |
| Extension | derived from `contentType` | Yes | `.html` |

The `pathSegments` field lets consuming applications inject arbitrary hierarchy — a region code, a channel slug, a tier — between the label and the ID. The integration test confirms a key like `test/failure/parsing_provider/parsing_failed/tr/gratis/{taskId}.html` when `pathSegments: ['tr', 'gratis']` is supplied. To retrieve artifacts later you can list by prefix (`prod/failure/`) or GET directly when you know the full key.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L24-L53), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L340-L399), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L243-L270)

## Enriching Uploads with Metadata
Every upload carries custom `x-amz-meta-*` headers derived from the context, so artifacts are self-describing even outside the original process. The hook emits `artifact-reason`, `artifact-source`, and `artifact-label` (when present), plus `trace-id` and `span-id` when distributed-tracing identifiers are set, and then folds every entry of `context.metadata` into `ctx-<key>` headers. Because S3 metadata must be HTTP-header-safe, keys are normalized to lowercase dash-separated form and values are compacted to printable ASCII summaries when they contain newlines, non-ASCII characters, or exceed the length cap — the raw value length is preserved in a `[sanitized len=N]` prefix so nothing is silently lost.

| Header | Origin | Notes |
|--------|--------|-------|
| `artifact-reason` | `context.reason` | Always present |
| `artifact-source` | `context.source` | When set |
| `artifact-label` | `context.label` | When set |
| `trace-id` / `span-id` | tracing fields | When set |
| `ctx-<key>` | `context.metadata` entries | Key sanitized, value compacted |

```dart
await ArtifactPublisher.instance.publish(
  '<html>hello</html>',
  id: 'artifact-123',
  contentType: 'text/html; charset=utf-8',
  reason: 'success',
  source: 'ScrapeProvider',
  label: 'ScrapeSuccess',
  metadata: {
    'URL Value': 'https://example.com/...',
    'emoji': 'finish 😅 kapsül',
    'statusCode': 200,
  },
);
// Resulting metadata keys include: artifact-reason, artifact-source,
// artifact-label, ctx-url-value, ctx-emoji, ctx-statuscode
```

The unit test `sanitizes unsafe metadata keys and values before upload` verifies that a key like `'URL Value'` becomes `ctx-url-value`, that emoji and newline-laden values are wrapped as `[sanitized len=...]`, and that every resulting value is printable ASCII with no `\n` or `\r`. The deeper mechanics of this sanitization are covered in [HTTP Header and S3 Metadata Sanitization](10-http-header-and-s3-metadata-sanitization).

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L55-L62), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L237-L338), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L316-L377)

## Handling Content Types and Binary Data
The hook inspects `context.isBinary` to choose the upload path: `Uint8List` payloads (images, PDFs) go through `MinioClient.putObjectBytes`, while strings (HTML, JSON, text) go through `MinioClient.putObject`. The file extension is derived from the content type — `text/html` → `html`, `application/json` → `json`, `image/png` → `png`, and so on — with a fallback chain that maps any `image/*` to `img`, any `text/*` to `txt`, and everything else to `bin`. You can override any mapping per content type (exact match first, then prefix match) via `extensionOverrides`.

| Content type | Default extension | Data path |
|--------------|-------------------|-----------|
| `text/html` | `html` | `putObject` (string) |
| `application/json` | `json` | `putObject` (string) |
| `text/plain` | `txt` | `putObject` (string) |
| `image/png` | `png` | `putObjectBytes` (binary) |
| `image/jpeg` | `jpg` | `putObjectBytes` (binary) |
| `application/pdf` | `pdf` | `putObjectBytes` (binary) |
| `application/octet-stream` | `bin` | `putObjectBytes` (binary) |

```dart
// Binary scan artifact — routed through putObjectBytes, key ends in .png
await ArtifactPublisher.instance.publish(
  pngBytes,
  id: barcode,
  contentType: 'image/png',
  reason: 'scan',
  source: 'BarcodeScanner',
  label: 'product_photo',
);
// Key: test/scan/barcode_scanner/product_photo/{barcode}.png
```

The extension-resolution logic and the full default map are examined in [Content-Type Detection and Extension Mapping](11-content-type-detection-and-extension-mapping); the client-level upload methods are detailed in [Configuring and Using the S3/MinIO Object Client](3-configuring-and-using-the-s3-minio-object-client).

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L208-L225), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L402-L430), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L320-L350)

## Migrating from the Deprecated `MinIOUploadHook`
`MinIOUploadHook` is a deprecated, backward-compatible alias that accepts the old-style constructor parameters and delegates every override — `id`, `priority`, `shouldPublish`, and `onPublish` — to an internal `MinIOArtifactHook`. It exists so that pre-split code (when these APIs lived in `package:zuraffa` itself) keeps compiling after the move to the storage companion. New code should prefer `MinIOArtifactHook` directly; the alias simply forwards, so behavior is identical.

| Aspect | `MinIOUploadHook` (deprecated) | `MinIOArtifactHook` (preferred) |
|--------|-------------------------------|--------------------------------|
| Status | `@deprecated` alias | Current API |
| Construction | Old-style params, builds delegate | Direct or `fromParams` |
| Behavior | Forwards to `MinIOArtifactHook` | Native implementation |
| Extra params | Accepts `htmlContentType` (ignored) | `includeReasonInKey`, `extensionOverrides`, etc. |

```dart
// Before — deprecated alias
final hook = MinIOUploadHook(client: client, bucket: 'artifacts');

// After — preferred
final hook = MinIOArtifactHook(client: client, bucket: 'artifacts');
```

The full backward-compatibility and migration story, including the `FailureContext.toArtifactContext()` bridge that preserves `pathSegments`, is covered in [Backward Compatibility and API Migration](17-backward-compatibility-and-api-migration).

Sources: [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L13-L78), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L380-L428)

## Troubleshooting
| Symptom | Likely cause | Resolution |
|---------|--------------|------------|
| Upload silently skipped | `ensureBucketExists` failed or bucket missing | Set `ensureBucketExists: true` or pre-create the bucket; check `MinIOArtifactHook` logs for `Could not create/access bucket` |
| `Upload failed` warning, no object | Network/credential error in `MinioClient` | Verify endpoint, access key, secret key; the client logs `PUT failed for bucket/key` |
| Object not found after `publishFireAndForget` | Upload still in flight | Wait or switch to awaited `publish(...)` / `Zuraffa.publishArtifactAwaited(...)` |
| Metadata value looks truncated | Value exceeded length cap or had non-ASCII | Expected — value is compacted to `[sanitized len=N] preview`; see sanitization page |
| Wrong file extension | Content type unmapped | Add an `extensionOverrides` entry for that content type |
| Hook never runs | `shouldPublish` returned `false` or hook not registered | Confirm `ArtifactPublisher.instance.register(...)` was called and `shouldPublish` accepts the context |

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L180-L232), [minio_client.dart](lib/src/minio_client.dart#L160-L208), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L378-L405)

## Next Steps
Having wired the MinIO upload hook, continue with [Enabling the Storage Capability in Zuraffa Projects](5-enabling-the-storage-capability-in-zuraffa-projects) to see how the `storage` capability is activated at the project level. To understand why the hook sits in a companion package rather than the core, read [Companion Package Architecture and Dependency Isolation](6-companion-package-architecture-and-dependency-isolation) and [Artifact Publisher Hook Registry and Priority Dispatch](8-artifact-publisher-hook-registry-and-priority-dispatch). For the key-construction rules in depth, see [Reason-First Object Key Structuring and Folder Normalization](9-reason-first-object-key-structuring-and-folder-normalization).