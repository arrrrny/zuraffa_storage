This page documents how `zuraffa_storage` verifies real object-storage behavior against a live MinIO server without ever breaking a developer's local `dart test` run or the CI pipeline. The entire strategy rests on a single principle: **the integration suite is gated by environment variables, and self-skips when they are absent**. This lets the same test file serve three audiences — a developer with a real MinIO endpoint, an automated CI runner with no secrets, and a new contributor who simply hasn't configured anything yet — all from one codebase. We will examine the gating mechanism, the test lifecycle, the four test groups, and how this dovetails with the CI and local-CI gates.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L1-L22)

## The Environment Gate: Skip, Don't Fail
The defining architectural decision of this suite is that a missing configuration is treated as a **skip condition, not a failure**. The file declares itself as an integration-tagged library with `@Tags(['integration'])`, signaling intent, but the actual enforcement comes from a runtime environment probe rather than a build-time tag filter. A helper `_hasMinioConfig` checks that all four required variables — `MINIO_ENDPOINT`, `MINIO_ACCESS_KEY`, `MINIO_SECRET_KEY`, and `MINIO_BUCKET` — are present via `Platform.environment.containsKey`. When any is missing, `main()` registers a `setUpAll` that calls `markTestSkipped` with copy-paste-ready instructions and returns early, so the whole group tree is registered but never executed. This means the suite is **safe to run unconditionally**: on a machine without MinIO credentials it produces a clean "skipped" report, and in CI (which sets none of these variables) it never turns the build red.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L32-L68)

The following diagram illustrates the decision flow that every test run passes through before any network call is attempted:

```mermaid
flowchart TD
    A([dart test]) --> B{All four MINIO_*<br/>env vars present?}
    B -- No --> C[setUpAll: markTestSkipped<br/>print setup instructions]
    C --> D([Suite reported as skipped<br/>exit code 0])
    B -- Yes --> E[setUpAll: read env via _env]
    E --> F[Construct MinioClient<br/>+ ArtifactPublisher.instance]
    F --> G[Run MinioClient / Hook /<br/>Zuraffa API / cleanup groups]
    G --> H[tearDownAll: publisher.clear<br/>+ client.close]
    H --> I([Suite reported as passed])
```

The `_env` helper is the strict counterpart to the lenient gate: once the suite has committed to running, `_env` throws a descriptive `StateError` if a variable is empty, converting a silent misconfiguration into an immediate, actionable failure with the exact shell command needed to fix it.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L32-L51)

## Test Lifecycle and Resource Management
Because the suite talks to a **real** MinIO instance, lifecycle management is deliberately centralized. A single `setUpAll` reads the four environment variables once, constructs one shared `MinioClient`, and grabs the singleton `ArtifactPublisher.instance`. Sharing one client across all groups avoids repeated connection setup and mirrors how the library is used in production. The matching `tearDownAll` calls `publisher.clear()` to unregister every hook and `client.close()` to release the underlying delegate — guaranteeing no state leaks between the integration run and any subsequent test file.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L70-L92)

| Lifecycle Hook | Responsibility | Cleanup Concern Addressed |
| --- | --- | --- |
| `setUpAll` (gate) | Detect missing env vars and skip entire suite | Prevents false failures on unconfigured hosts |
| `setUpAll` (init) | Read env, build `MinioClient`, acquire `ArtifactPublisher.instance` | Single shared client, production-like usage |
| `setUp` (per group) | Register a fresh `MinIOArtifactHook` with a group-specific `pathPrefix` | Isolates key namespaces per group |
| `tearDown` (per group) | `publisher.clear()` / `Zuraffa.disposeFailureHooks()` | Prevents hook bleed across groups |
| `tearDownAll` | `publisher.clear()` + `client.close()` | Releases network resources |

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L74-L92)

## The Four Test Groups
The suite is organized into four `group` blocks, each targeting a distinct layer of the storage stack. This separation means a failure points unambiguously at either the raw client, the hook integration, the static Zuraffa facade, or the environment itself.

The first group, **`MinioClient`**, exercises the low-level Result-style wrapper directly: verifying `bucketExists` returns false for a nonexistent bucket, `ensureBucket` creates and confirms a bucket, string/JSON/binary round-trips through `putObject`/`putObjectBytes` + `getObject`, and `deleteObject` removes an object so a subsequent fetch returns null. Every key is suffixed with `DateTime.now().millisecondsSinceEpoch` to guarantee uniqueness across repeated runs against a persistent server.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L94-L192)

The second group, **`MinIOArtifactHook via ArtifactPublisher`**, is the heart of the suite. It registers a real `MinIOArtifactHook` (with `ensureBucketExists: false` since the bucket was already created) and then asserts the **exact object key** produced by the reason-first key structuring logic. For example, publishing an HTML failure with `reason: 'failure'`, `source: 'ParsingProvider'`, and `label: 'ParsingFailed'` must land at `test/failure/parsing_provider/parsing_failed/{taskId}.html`. It further validates `pathSegments` insertion (`.../parsing_failed/tr/gratis/{taskId}.html`), content-type-driven extensions (`.json`, `.txt`, `.png`), fire-and-forget non-blocking behavior (returns in under 100 ms), and idempotent overwrite when the same id + label is published twice.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L198-L270)

| Group | Layer Under Test | Representative Assertion |
| --- | --- | --- |
| `MinioClient` | Raw S3/MinIO wrapper | `putObject` + `getObject` round-trip equals original |
| `MinIOArtifactHook via ArtifactPublisher` | Hook + key structuring | Object retrievable at exact reason-first key |
| `Zuraffa static API` | Static facade | `publishArtifactAwaited` available immediately |
| `cleanup` | Environment health | Bucket still exists after run |

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L272-L350)

The third group, **`Zuraffa static API`**, validates the top-level facade that most consumers actually call. It registers a hook through `Zuraffa.registerArtifactHook` under a `test/zuraffa_api/` prefix, then confirms that fire-and-forget `Zuraffa.publishArtifact` eventually lands its object (after a two-second delay) and that `Zuraffa.publishArtifactAwaited` is retrievable **immediately** with no delay — proving the awaited variant truly blocks until upload completes.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L437-L503)

The final group, **`cleanup`**, is intentionally lightweight: because `MinioClient` has no `listObjects` yet, it does not attempt bulk deletion. Instead it asserts the bucket is still healthy and prints where the test artifacts live (under the `test/` prefix), documenting the current limitation rather than hiding it.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L505-L527)

## Interaction with the CI and Local-CI Gates
The environment gate is what makes the integration file coexist peacefully with the automated quality gates. The GitHub Actions workflow runs a bare `dart test` step with no MinIO secrets configured, so the integration suite self-skips and only the unit tests execute — the build stays green without any special tag-exclusion configuration. The local CI runner (`scripts/local_ci.sh`) does not duplicate the workflow; it parses `.github/workflows/*` at runtime and executes the same steps in order, so the identical skip-on-missing-env behavior applies locally. This is the crucial synergy: **the same test file is a no-op in CI, a full integration run for a developer who exports the four variables, and never a source of false red builds**.

Sources: [ci.yml](.github/workflows/ci.yml#L38-L39), [local_ci.sh](scripts/local_ci.sh#L8-L12)

## Running the Suite
To actually exercise the integration path, a developer supplies the four variables inline or exports them beforehand. The suite's own skip message and the file header both provide the exact invocation, reproduced here:

```bash
MINIO_ENDPOINT=https://storage.zuzu.dev \
MINIO_ACCESS_KEY=your-key \
MINIO_SECRET_KEY=your-secret \
MINIO_BUCKET=test-artifacts \
dart test test/artifact_publisher_integration_test.dart
```

Because keys are timestamp-suffixed and grouped under the `test/` prefix, repeated runs against the same bucket remain isolated and idempotent, making the suite safe to run as often as needed against a shared testing endpoint.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L11-L19), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L55-L66)

## Where to Go Next
The integration suite is the empirical counterpart to the isolated, fake-driven approach described in [Unit Testing with Capturing Fakes and Hook Isolation](13-unit-testing-with-capturing-fakes-and-hook-isolation) — read that page to see how the same hook logic is verified without any network. To understand how the environment gate keeps the automated pipeline green, continue to [Local CI Execution and Workflow Synchronization](15-local-ci-execution-and-workflow-synchronization). For the key-structure and content-type rules that the hook group asserts against, see [Reason-First Object Key Structuring and Folder Normalization](9-reason-first-object-key-structuring-and-folder-normalization) and [Content-Type Detection and Extension Mapping](11-content-type-detection-and-extension-mapping).