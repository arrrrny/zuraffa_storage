The `zuraffa_storage` package does not talk to MinIO directly. Instead it interposes a hand-written class, `MinioClient`, between the caller and the maintained `zuraffa_minio` fork (itself a fork of the abandoned `minio` package). This page dissects that wrapper: how it **delegates** every operation to an internal `official.Minio` instance, and how it **converts exception-driven upstream behavior into a Result-style contract** where no exception ever escapes and every method returns either a success flag, a nullable value, or an empty collection. Understanding this seam is the key to reasoning about failure handling throughout the storage capability, because the artifact hooks and integration tests are all written against the wrapper's guarantees rather than the upstream library's behavior.

Sources: [minio_client.dart](lib/src/minio_client.dart#L9-L36), [pubspec.yaml](pubspec.yaml#L11-L15)

## The Delegation Spine

At the structural core, `MinioClient` holds exactly one piece of state that reaches the network: a private `final official.Minio _delegate`. Every public method is a thin shell that forwards to this delegate, so the wrapper never reimplements S3 protocol logic — it only reshapes the surface around it. The class also re-exposes the construction parameters (`endpoint`, `accessKey`, `secretKey`, `region`, `pathStyle`) as public final fields, giving callers a stable, typed view of the configuration without reaching into the upstream object.

Construction is where the wrapper performs its first translation. The caller supplies a single `endpoint` string that includes a scheme (for example `http://localhost:9000`), but the upstream `official.Minio` constructor expects a bare host plus a separate `useSSL` flag. The initializer list bridges the two by stripping the scheme with `_stripScheme` and deriving `useSSL` from `endpoint.startsWith('https')`, so a single human-friendly URL fans out into the two parameters the delegate actually needs.

Sources: [minio_client.dart](lib/src/minio_client.dart#L36-L79)

```mermaid
flowchart LR
    Caller["Caller / Artifact Hook"] -->|typed params| MC["MinioClient (wrapper)"]
    MC -->|"_stripScheme + useSSL"| Ctor["official.Minio constructor"]
    Ctor --> Delegate["_delegate : official.Minio"]
    Delegate -->|"S3 / HTTP"| S3[("MinIO / S3 server")]
    MC -.->|"try/catch → Result"| Caller
```

## The Result-Style Contract: No Exception Escapes

The defining characteristic of the wrapper is that **failure is data, not control flow**. The upstream `zuraffa_minio` client signals errors by throwing; `MinioClient` wraps each call in `try/catch`, logs the caught error and stack trace through the `logging` package, and returns a deterministic sentinel value instead of rethrowing. This means a caller can never be surprised by an S3 exception mid-artifact-publish — the worst outcome is a `false`, a `null`, or an empty list. The pattern is applied uniformly across bucket, object, file, metadata, copy, and listing operations, which is what makes the artifact hooks safe to run inside a publisher dispatch loop.

Sources: [minio_client.dart](lib/src/minio_client.dart#L88-L121), [minio_client.dart](lib/src/minio_client.dart#L160-L182)

The following table maps each family of operations to the Result shape it returns and the exact value produced on failure. Note that the "failure value" is always a benign, inspectable value rather than an exception.

| Operation family | Representative method | Success return | Failure sentinel |
|---|---|---|---|
| Bucket existence | `bucketExists` | `true` | `false` |
| Bucket lifecycle | `ensureBucket`, `removeBucket` | `true` | `false` |
| Region lookup | `getBucketRegion` | `String` region | `null` |
| String / bytes upload | `putObject`, `putObjectBytes` | `true` | `false` |
| String download | `getObject` | decoded `String` | `null` |
| Object delete | `deleteObject`, `deleteObjects` | `true` | `false` |
| File transfer | `fPutObject`, `fGetObject` | `true` | `false` |
| Stat / metadata | `statObject` | `ObjectStat` | `null` |
| Copy | `copyObject` | `true` | `false` |
| Listing | `listObjects` | `List<ObjectInfo>` | `[]` (empty list) |

Sources: [minio_client.dart](lib/src/minio_client.dart#L88-L147), [minio_client.dart](lib/src/minio_client.dart#L210-L253), [minio_client.dart](lib/src/minio_client.dart#L314-L395)

A subtle but important refinement lives in `ensureBucket`. Rather than treating a `makeBucket` throw as an immediate failure, the wrapper catches it, then re-checks `bucketExists` to distinguish "bucket already there" from a genuine error. This turns a common idempotent-retry scenario into a `true` result, so callers get "the bucket is usable" semantics rather than a misleading failure on the second run.

Sources: [minio_client.dart](lib/src/minio_client.dart#L100-L121)

## Type Remapping and Upstream Decoupling

The Result-style contract is only half the isolation story; the wrapper also **owns its return types**. Instead of leaking upstream model objects, `statObject` and `listObjects` map the delegate's records into locally defined `ObjectStat` and `ObjectInfo` data classes. `statObject` normalizes nullable upstream fields into non-null defaults (`etag ?? ''`, `size ?? 0`) and flattens the metadata map into a plain `Map<String, String>`; `listObjects` drains the delegate's chunked stream and repackages each entry as an `ObjectInfo`. The effect is that a future change to the `zuraffa_minio` type surface cannot ripple into calling code — the wrapper absorbs it at the mapping boundary.

Sources: [minio_client.dart](lib/src/minio_client.dart#L314-L327), [minio_client.dart](lib/src/minio_client.dart#L367-L395), [minio_client.dart](lib/src/minio_client.dart#L509-L544)

```mermaid
classDiagram
    class MinioClient {
        -official.Minio _delegate
        +putObject(...) Future~bool~
        +getObject(...) Future~String?~
        +statObject(...) Future~ObjectStat?~
        +listObjects(...) Future~List~ObjectInfo~~
    }
    class ObjectStat {
        +String etag
        +int size
        +DateTime? lastModified
        +Map~String,String~ metadata
    }
    class ObjectInfo {
        +String key
        +int size
        +String etag
        +DateTime? lastModified
    }
    MinioClient ..> ObjectStat : maps upstream stat
    MinioClient ..> ObjectInfo : maps upstream listing
    MinioClient --> official.Minio : delegates to
```

## Boundaries and Deliberate Exceptions to the Pattern

The wrapper is not dogmatically uniform, and knowing where it deviates is essential for correct use. Two methods stand out. First, the presigned-URL generators (`presignedGetObject`, `presignedPutObject`) **do not** wrap their delegate call in `try/catch` — they return the `Future<String>` directly, so a signing failure will propagate as an exception. This is a conscious carve-out: presigning is a local computation that callers typically perform once during setup, where an exception is more appropriate than a silent sentinel.

Sources: [minio_client.dart](lib/src/minio_client.dart#L401-L423)

Second, `close()` is an intentional no-op retained purely for API compatibility, because the `zuraffa_minio` fork manages its own HTTP client lifecycle. Callers may invoke it defensively (as the integration test's `tearDownAll` does) without worrying about resource ownership.

Sources: [minio_client.dart](lib/src/minio_client.dart#L429-L433), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L89-L92)

| Method | Follows Result contract? | Rationale |
|---|---|---|
| `putObject` / `getObject` / `statObject` / `listObjects` | Yes — sentinel on failure | Safe artifact publishing inside dispatch loops |
| `ensureBucket` | Yes — with existence re-check | Idempotent "bucket usable" semantics |
| `presignedGetObject` / `presignedPutObject` | No — exceptions propagate | One-time setup computation, fail loud |
| `close` | No-op | Upstream owns HTTP lifecycle |

## Consuming the Result: the Artifact Hook

The payoff of the Result-style design is visible in `MinIOArtifactHook.onPublish`, which branches on the boolean returned by `putObject` / `putObjectBytes` and simply logs success or failure — there is no `try/catch` around the upload because the wrapper has already guaranteed none is needed. The hook chooses the string or bytes variant based on `context.isBinary`, awaits the `bool`, and records the outcome. This keeps the publisher's responsibility clean: it decides *what* to upload and *whether* to publish, while the wrapper owns *how failures surface*.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L208-L232)

```mermaid
flowchart TD
    Start["onPublish(context)"] --> Ensure{"ensureBucketExists?"}
    Ensure -->|yes| EB["client.ensureBucket → bool"]
    Ensure -->|no| Branch
    EB --> Branch{"context.isBinary?"}
    Branch -->|true| Bytes["client.putObjectBytes → bool"]
    Branch -->|false| Str["client.putObject → bool"]
    Bytes --> Log{"success?"}
    Str --> Log
    Log -->|true| OK["log INFO uploaded"]
    Log -->|false| Fail["log WARNING failed"]
```

The test suite reinforces this contract from both directions. A `CapturingMinioClient` subclass overrides `putObject` / `putObjectBytes` to return `true` while recording arguments, proving the hook is written against the boolean-returning surface rather than any upstream type; the environment-driven integration test asserts the real wrapper returns `true`/`false`/`null` exactly as the sentinel table predicts.

Sources: [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L58-L108), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L98-L191)

## Where to Go Next

Having established how the wrapper isolates and reshapes the upstream client, continue into the surrounding architecture and lifecycle: [Companion Package Architecture and Dependency Isolation](6-companion-package-architecture-and-dependency-isolation) explains why this wrapper lives in a separate package at all; [Artifact Publisher Hook Registry and Priority Dispatch](8-artifact-publisher-hook-registry-and-priority-dispatch) shows how the boolean-returning hook is scheduled; and [HTTP Header and S3 Metadata Sanitization](10-http-header-and-s3-metadata-sanitization) details the `_sanitizeHeaderValue` and metadata helpers that run before the delegate is ever called. For hands-on setup, see [Configuring and Using the S3/MinIO Object Client](3-configuring-and-using-the-s3-minio-object-client).