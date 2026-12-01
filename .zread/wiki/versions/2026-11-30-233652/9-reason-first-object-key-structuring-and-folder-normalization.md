Every artifact the `MinIOArtifactHook` uploads lands at a deliberately structured object key rather than a flat, random name. This page explains the **reason-first** philosophy behind that layout, dissects the key template segment by segment, and documents how human-written PascalCase or camelCase names are **normalized into clean snake_case folders**. Understanding this pipeline is what lets you browse a MinIO bucket the way you think about your application — by *what happened*, then *where it came from*, then *what kind of thing it is* — and retrieve any object later without a lookup table. The key builder lives entirely inside the hook and consumes the descriptive fields carried on `ArtifactContext`, which is defined in the core `zuraffa` package and passed in when an artifact is published.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L24-L53)

## The Reason-First Principle

The organizing decision is that the **first folder is always the reason** — the *why* an artifact exists. A bucket accumulates failures, scans, debug snapshots, and exports side by side; scattering them under a single namespace forces you to filter client-side to find anything. By leading with the reason, the physical layout of the bucket already partitions artifacts into the exact buckets a human operator reaches for first, so a plain `listObjects(prefix: 'prod/failure/')` returns every failure across the whole application in one call. The ordering then descends from the general to the specific: reason narrows to source, source narrows to label, and the **entity ID becomes the filename** — the single value you already hold when you want to fetch the object directly. This mirrors the mental model of debugging: you start from "something failed," narrow to "the network client failed," narrow to "the request-failed case," and finally name the exact entity.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L26-L39)

## Key Anatomy

The complete template assembled by `_buildKey` is `{pathPrefix}{reason}/{source}/{label}/{pathSegments}/{id}`, and the hook appends `.{extension}` afterward in `onPublish`. The diagram below shows how the descriptive fields of an `ArtifactContext` map onto positional segments of the final key, from the optional environment prefix on the left to the mandatory entity ID on the right.

```mermaid
flowchart LR
    A["pathPrefix<br/>(optional)"] --> B["reason<br/>(why)"]
    B --> C["source<br/>(who)"]
    C --> D["label<br/>(what kind)"]
    D --> E["pathSegments<br/>(domain hierarchy)"]
    E --> F["id<br/>(filename)"]
    F --> G[".extension"]
```

Each segment is conditionally included, which is why the template is best read as a set of rules rather than a fixed string. The reason segment appears unless `includeReasonInKey` is disabled; the source segment appears only when `includeSourceInKey` is enabled *and* a source is present; the label always appears, falling back to the literal `artifact` when no label is supplied; and the entity ID is always the final segment. The table below enumerates every segment, its origin field, whether it is required, and a concrete example value.

| Order | Segment | Source field | Included when | Example |
|-------|---------|--------------|---------------|---------|
| 1 | Prefix | `pathPrefix` | Constructor arg is non-null | `prod/` |
| 2 | Reason | `context.reason` | `includeReasonInKey == true` | `failure/` |
| 3 | Source | `context.source` | `includeSourceInKey` and source present | `network_client/` |
| 4 | Label | `context.label` | Always (defaults to `artifact`) | `request_failed/` |
| 5 | Extra | `context.pathSegments` | One folder per non-empty entry | `tr/gratis/` |
| 6 | Filename | `context.id` | Always | `01923456-7890-abcd` |
| 7 | Extension | content type | Always resolved | `.html` |

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L350-L383), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L194-L196)

## Folder Normalization: PascalCase to snake_case

Application code naturally names sources and labels in PascalCase or camelCase — `NetworkClient`, `RequestFailed`, `product_scan` — but folders that mix case and lack separators are hard to read in a console and inconsistent across a bucket. The static helper `_toFolderName` solves this by walking the input character by character and inserting an underscore **before every uppercase letter that follows the first character**, then lowercasing the whole result. The guard `char.toUpperCase() == char && char.toLowerCase() != char` is a precise test for "this is a cased uppercase letter," so digits and already-lowercase characters pass through untouched and existing underscores are preserved. The effect is a deterministic, idempotent transformation: `NetworkClient` becomes `network_client`, `RequestFailed` becomes `request_failed`, and an already-snake_case value like `product_scan` is returned unchanged. This normalization is applied to both the source and the label, but **not** to the reason (which the framework treats as an app-defined lowercase token) or to the entity ID (which is preserved verbatim as the lookup filename).

```mermaid
flowchart TD
    IN["Input: 'NetworkClient'"] --> LOOP{"For each char<br/>after index 0"}
    LOOP -->|"uppercase letter"| US["append '_'"]
    LOOP -->|"other char"| RAW["append char lowercased"]
    US --> OUT["'network_client'"]
    RAW --> OUT
```

| Input | Output folder | Notes |
|-------|---------------|-------|
| `NetworkClient` | `network_client` | Two case boundaries, two underscores |
| `RequestFailed` | `request_failed` | Single boundary |
| `product_scan` | `product_scan` | Already normalized; unchanged |
| `BarcodeScanner` | `barcode_scanner` | Confirmed by the scan integration test |
| `artifact` (fallback) | `artifact` | Used when `label` is null |

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L385-L400), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L340-L345)

## Environment Prefixes and Domain Segments

Two optional mechanisms let you inject hierarchy without the framework knowing anything about your domain. The **`pathPrefix`** constructor argument prepends an environment or tenant segment to every key; `_buildKey` defensively appends a trailing slash when one is missing, so both `'prod'` and `'prod/'` yield the same `prod/` prefix and never produce a malformed double slash. The **`pathSegments`** list on the context is more granular: each non-empty entry becomes its own lowercased folder inserted *between* the label and the entity ID, letting a consuming app add a region code, a channel slug, or a tier without the framework hard-coding those concepts. Because `pathSegments` are lowercased but not otherwise rewritten, they are ideal for short, already-canonical tokens like `tr` and `gratis`. The integration suite confirms the combined effect: a `pathPrefix: 'test/'` plus `pathSegments: ['tr', 'gratis']` produces `test/failure/parsing_provider/parsing_failed/tr/gratis/{taskId}.html`.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L353-L356), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L371-L377), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L262-L265)

## Configuration Knobs That Shape the Key

The hook exposes a small set of constructor flags that directly alter key structure, all defaulting to the reason-first, source-included layout. `includeReasonInKey` (default `true`) drops the reason folder for a flatter tree; `includeSourceInKey` (default `true`) omits the source folder; `pathPrefix` (default `null`) adds the leading environment segment; and `extensionOverrides` remaps the trailing extension per content type. The deprecated `MinIOUploadHook` alias forwards only `pathPrefix` and does not expose the include flags or extension overrides, so it always produces the full reason-first key. The table below summarizes each knob, its default, and its structural effect.

| Parameter | Default | Effect on key |
|-----------|---------|---------------|
| `pathPrefix` | `null` | Prepends `{prefix}/` before the reason |
| `includeReasonInKey` | `true` | When `false`, removes the reason folder |
| `includeSourceInKey` | `true` | When `false`, removes the source folder |
| `extensionOverrides` | `{}` | Overrides the `.ext` suffix per content type |
| `context.pathSegments` | `[]` | Inserts `{segment}/` folders before the ID |

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L102-L129), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L140-L148)

## Worked Examples

The following keys are drawn directly from the hook's own documentation and its integration tests, showing how the same template produces distinct layouts for failures, scans, and domain-segmented artifacts. Notice how the reason (`failure`, `scan`) always leads, the normalized source and label follow, and the entity ID closes each key.

| Scenario | Reason | Source → folder | Label → folder | Extra | Resulting key |
|----------|--------|-----------------|----------------|-------|---------------|
| Network failure | `failure` | `NetworkClient` → `network_client` | `RequestFailed` → `request_failed` | — | `prod/failure/network_client/request_failed/{id}.html` |
| Product scan | `scan` | `BarcodeScanner` → `barcode_scanner` | `product_photo` | — | `test/scan/barcode_scanner/product_photo/{barcode}.png` |
| Segmented failure | `failure` | `ParsingProvider` → `parsing_provider` | `ParsingFailed` → `parsing_failed` | `tr/gratis` | `test/failure/parsing_provider/parsing_failed/tr/gratis/{id}.html` |
| Empty results | `failure` | `ParsingProvider` → `parsing_provider` | `EmptyResults` → `empty_results` | — | `test/failure/parsing_provider/empty_results/{id}.json` |

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L34-L39), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L235-L236), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L291-L313)

## How the Key Flows Through the Hook

The key is not built in isolation — it is the product of an interaction between the artifact context supplied by the publisher and the hook's own configuration. The sequence diagram below traces a single publish from the moment `onPublish` fires: the hook first ensures the bucket exists, then calls `_buildKey` to assemble the folder path, resolves the extension, concatenates them into `fullKey`, and finally hands that key to the `MinioClient` for upload.

```mermaid
sequenceDiagram
    participant Pub as ArtifactPublisher
    participant Hook as MinIOArtifactHook
    participant Ctx as ArtifactContext
    participant Client as MinioClient
    Pub->>Hook: onPublish(context)
    Hook->>Client: ensureBucket(bucket)
    Hook->>Hook: _buildKey(context)
    Hook->>Ctx: read reason/source/label/pathSegments/id
    Ctx-->>Hook: field values
    Hook->>Hook: _toFolderName(source, label)
    Hook->>Hook: resolve .extension
    Hook->>Hook: fullKey = key + .ext
    Hook->>Client: putObject(bucket, fullKey, ...)
```

The critical property is that `_buildKey` is a **pure function** of the context and the hook's flags — it performs no I/O and has no side effects — which is precisely why the unit suite can assert an exact key string like `success/scrape_provider/scrape_success/artifact-123.html` from a capturing fake client without any server. This separation keeps the structuring logic deterministic and independently testable, a topic expanded in [Unit Testing with Capturing Fakes and Hook Isolation](13-unit-testing-with-capturing-fakes-and-hook-isolation).

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L179-L196), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L350-L383), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L373-L376)

## Retrieving Artifacts by Prefix

The reason-first layout pays off most at retrieval time, because the key *is* the index. When you know only the category, you list by a reason prefix (`prod/failure/`) to sweep every failure; when you know the origin, you narrow the prefix to a source (`prod/failure/network_client/`); and when you hold the entity ID you skip listing entirely and issue a direct `getObject` against the fully reconstructed key. Because the entity ID is the filename and the folders are normalized deterministically, any component that knows the reason, source, label, and ID can rebuild the exact key without a database lookup — the structure is self-describing. The hook's own class documentation demonstrates all three retrieval strategies against a single example key.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L41-L53)

## Where the Fields Come From

The reason, source, label, `pathSegments`, and `id` that feed the key are all carried on `ArtifactContext` from the core `zuraffa` package. When an artifact originates from a failure, the `FailureContext.toArtifactContext()` bridge maps `useCaseName` to `source`, the failure's runtime type to `label`, a task ID or timestamp to `id`, and forwards `pathSegments` unchanged — so the same reason-first builder serves both the generic publish API and the failure-capture path. This bridge is the reason `pathSegments` survive the trip from a failure context into the storage key, a compatibility guarantee detailed further in [Backward Compatibility and API Migration](17-backward-compatibility-and-api-migration).

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L350-L369)

## Next Steps

Having mastered how keys are structured and folders normalized, continue to [Content-Type Detection and Extension Mapping](11-content-type-detection-and-extension-mapping) to see exactly how the trailing `.{extension}` is chosen from the content type, and to [HTTP Header and S3 Metadata Sanitization](10-http-header-and-s3-metadata-sanitization) for how the same context fields are made safe as `x-amz-meta-*` headers. For the practical task of wiring the hook and choosing these options in a real project, return to [Publishing Build and Failure Artifacts with Upload Hooks](4-publishing-build-and-failure-artifacts-with-upload-hooks); for the registry that dispatches to this hook, see [Artifact Publisher Hook Registry and Priority Dispatch](8-artifact-publisher-hook-registry-and-priority-dispatch).