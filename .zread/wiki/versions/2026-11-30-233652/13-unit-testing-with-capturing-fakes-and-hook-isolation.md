The `zuraffa_storage` unit suite verifies the artifact-publishing pipeline without ever touching a network, a bucket, or a real MinIO server. It does this through two complementary techniques: **hand-written capturing fakes** that record every interaction instead of merely stubbing return values, and **hook isolation** that exercises each `ArtifactHook` and the `MinIOArtifactHook` upload logic against those fakes rather than the real storage boundary. The result is a fast, deterministic suite that asserts not just *that* something happened, but *what data* flowed through the system and *in what order*. This page dissects those patterns for developers who need to extend or reason about the test coverage.

Sources: [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L1-L10)

## The Two Fake Families That Anchor the Suite

The suite deliberately avoids a mocking framework. Instead it defines small, purpose-built test doubles whose only job is to **capture** the arguments and side effects of a call so a test can assert against them afterward. There are two families: **hook fakes** that stand in for `ArtifactHook` implementations, and a **client fake** that stands in for the storage boundary. The diagram below shows how each fake relates to the production type it substitutes for.

```mermaid
classDiagram
    class ArtifactHook {
        <<abstract>>
        +String id
        +int priority
        +shouldPublish(ctx) bool
        +onPublish(ctx) Future
    }
    class MinioClient {
        +putObject(...) Future~bool~
        +putObjectBytes(...) Future~bool~
        +ensureBucket(bucket) Future~bool~
    }
    ArtifactHook <|-- CapturingHook
    ArtifactHook <|-- RejectingHook
    ArtifactHook <|-- ThrowingHook
    ArtifactHook <|-- _OrderTrackingHook
    ArtifactHook <|-- MinIOArtifactHook
    MinioClient <|-- CapturingMinioClient
```

The hook fakes each capture a different facet of behavior. `CapturingHook` records the last `ArtifactContext` it received and a `callCount`; `RejectingHook` counts `shouldPublish` invocations and fails loudly if `onPublish` is ever reached; `ThrowingHook` deliberately raises to prove exception isolation; and `_OrderTrackingHook` appends its id to a shared list to reconstruct dispatch order. The table below summarizes the intent encoded in each fake.

| Fake | Extends | Captures | Purpose in tests |
|------|---------|----------|------------------|
| `CapturingHook` | `ArtifactHook` | `lastContext`, `callCount` | Assert the exact context the publisher forwards |
| `RejectingHook` | `ArtifactHook` | `checkCount` | Prove `shouldPublish == false` suppresses `onPublish` |
| `ThrowingHook` | `ArtifactHook` | (throws) | Prove one hook's failure does not block others |
| `_OrderTrackingHook` | `ArtifactHook` | shared `List<String>` | Reconstruct priority dispatch order |
| `CapturingMinioClient` | `MinioClient` | `lastKey`, `lastMetadata`, `lastBytes`, … | Assert upload output without a server |

Sources: [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L16-L56), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L410-L427)

## Isolating the Singleton Publisher

`ArtifactPublisher` is a process-wide singleton, which is precisely the kind of shared state that makes tests order-dependent. The suite neutralizes this with a strict `setUp`/`tearDown` contract: before each test it grabs `ArtifactPublisher.instance`, calls `clear()` to wipe any hooks left by a prior test, then registers a fresh `CapturingHook`; after each test it calls `clear()` again. This guarantees every test starts from a known-empty registry and leaves nothing behind, so the singleton can be shared safely across the whole file.

```mermaid
flowchart TD
    A[setUp] --> B[publisher = ArtifactPublisher.instance]
    B --> C[publisher.clear]
    C --> D[register CapturingHook]
    D --> E[test body runs]
    E --> F[tearDown]
    F --> G[publisher.clear]
    G --> A
```

Because the registry is reset on both ends, individual tests can freely `clear()` and register their own bespoke hooks mid-test — as the priority-order and replacement tests do — without contaminating their neighbors. This is the essence of **hook isolation**: each test owns the registry for its duration.

Sources: [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L201-L215)

## Verifying Dispatch Behavior Through Captured State

The publisher tests never inspect internal fields; they assert purely on what the fakes captured. This keeps the tests coupled to observable behavior rather than implementation. The `publish()` test forwards a fully-populated call and then reads `hook.lastContext!` to confirm every field — id, data, contentType, reason, source, label, metadata, and pathSegments — arrived intact. The remaining tests each target one dispatch guarantee, and the table maps each guarantee to the captured evidence that proves it.

| Dispatch guarantee | Test setup | Captured assertion |
|--------------------|-----------|--------------------|
| All fields forwarded | one `CapturingHook` | `lastContext` matches every input field |
| Priority ordering | three `_OrderTrackingHook`s (0/50/100) | shared list equals `['low','mid','high']` |
| `shouldPublish` filtering | add a `RejectingHook` | `checkCount >= 1` while `CapturingHook.callCount == 1` |
| Exception isolation | add a `ThrowingHook` | `CapturingHook.callCount == 1` despite the throw |
| Register replaces by id | register a second `CapturingHook` | first hook `callCount == 0`, second `== 1` |

The exception-isolation test is especially instructive: because both the throwing hook and the capturing hook share priority `0`, the test proves the publisher attempts every eligible hook and swallows failures rather than aborting the dispatch loop. This behavior is verified entirely through the surviving hook's `callCount`, with no try/catch in the test itself.

Sources: [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L217-L313)

## Faking the Storage Boundary

The upload logic in `MinIOArtifactHook.onPublish` ultimately calls `client.putObject` or `client.putObjectBytes`, and optionally `client.ensureBucket`. To test key construction and metadata sanitization without a server, `CapturingMinioClient` **extends the real `MinioClient`** and overrides those three methods. It passes a dummy endpoint plus test credentials to the parent constructor purely to satisfy validation, then records the bucket, key, contentType, metadata, and payload of each call while returning `true`. This is a capturing fake at the storage seam: the production hook runs unmodified, and only the leaf I/O is intercepted.

```mermaid
sequenceDiagram
    participant Test
    participant Hook as MinIOArtifactHook
    participant Fake as CapturingMinioClient
    Test->>Hook: onPublish(ArtifactContext)
    Hook->>Hook: _buildKey / _extensionFor / _buildS3Metadata
    Hook->>Fake: putObject(bucket, key, data, metadata)
    Fake->>Fake: record lastKey, lastMetadata, lastData
    Fake-->>Hook: true
    Hook-->>Test: (returns)
    Test->>Fake: assert lastKey / lastMetadata
```

The sanitization test drives this seam with deliberately hostile metadata — a URL containing a non-ASCII apostrophe, an embedded newline, and an emoji — then asserts on `client.lastMetadata` and `client.lastKey`. It confirms keys are lowercased and dash-normalized (`ctx-url-value`, not `ctx-URL Value`), that every value is printable ASCII with no `\n`/`\r`, that oversized or non-ASCII values are wrapped with a `[sanitized len=…]` preview, and that the object key resolves to `success/scrape_provider/scrape_success/artifact-123.html`. All of this is verified with zero network I/O because the fake short-circuits the actual upload.

Sources: [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L58-L108), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L316-L378), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L179-L232)

## The Unit / Integration Boundary

Keeping these tests fast and hermetic is a deliberate architectural choice, marked by a clear boundary. The unit file runs with the ordinary `test` dependency and no external services, while the integration file is tagged `@Tags(['integration'])` and skips itself via `markTestSkipped` unless MinIO environment variables are present. This lets the default `dart test` run stay fully offline while still allowing a real end-to-end pass when infrastructure is available. The capturing-fake strategy is what makes the unit side of that boundary possible — the same hook and client code is exercised, but the I/O leaf is swapped for a recorder.

Sources: [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L1-L10), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L21-L60), [pubspec.yaml](pubspec.yaml#L17-L18)

## Where to Go Next

Having seen how the unit suite isolates hooks and captures interactions, continue with the end-to-end counterpart in [Environment-Driven MinIO Integration Testing](14-environment-driven-minio-integration-testing), which covers the tagged, env-gated suite that runs against a live server. To understand *why* the dispatch behaves as the tests assert — priority ordering, filtering, and failure isolation — read [Artifact Publisher Hook Registry and Priority Dispatch](8-artifact-publisher-hook-registry-and-priority-dispatch). For the exact key and metadata rules the sanitization test pins down, see [Reason-First Object Key Structuring and Folder Normalization](9-reason-first-object-key-structuring-and-folder-normalization) and [HTTP Header and S3 Metadata Sanitization](10-http-header-and-s3-metadata-sanitization).