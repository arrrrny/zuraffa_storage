`MinioClient` exposes two presigning primitives and a compact set of lifecycle verbs — stat, copy, list, delete — that together cover the "after the upload" half of object storage: handing temporary access to a browser or CI runner, inspecting what landed, relocating it, and reclaiming it. This page examines the exact contract of those methods: their parameters, their expiry semantics, their failure behaviour (which deliberately differs from the rest of the client), and the composition patterns that make prefix-scoped cleanup possible. Bucket creation and the basic put/get round-trip are covered in [Configuring and Using the S3/MinIO Object Client](3-configuring-and-using-the-s3-minio-object-client); the rationale for the client's sentinel-returning style is in [Result-Style Wrapper Design over zuraffa_minio](7-result-style-wrapper-design-over-zuraffa_minio).

Sources: [minio_client.dart](lib/src/minio_client.dart#L397-L433)

## The Two Presigning Primitives

Presigning produces a URL that carries the signature in its query string, so the holder can read or write one specific object until the signature expires without ever possessing the `accessKey` or `secretKey`. `MinioClient` implements exactly two of these — a read path and a write path — and both are pure pass-throughs to the `zuraffa_minio` delegate with a single knob exposed.

| Method | Positional args | Named arg | Default expiry | Returns |
| --- | --- | --- | --- | --- |
| `presignedGetObject` | `bucket`, `key` | `expires` (seconds) | `604800` (7 days) | `Future<String>` — credential-free GET URL |
| `presignedPutObject` | `bucket`, `key` | `expires` (seconds) | `604800` (7 days) | `Future<String>` — credential-free PUT URL |

Neither method accepts response-header overrides, a custom request date, or a virtual-host override, even though the underlying delegate supports all three. The wrapper surface is intentionally narrow: one bucket, one key, one lifetime. There is no presigned POST (browser form upload) and no presigned DELETE, so any multi-object or form-based upload flow must be built from repeated `presignedPutObject` calls or moved server-side.

Sources: [minio_client.dart](lib/src/minio_client.dart#L401-L423)

The critical contract difference is error handling. Every other method in the client wraps its delegate call in `try/catch` and converts failure into a sentinel — `false`, `null`, or an empty list. The presigning methods do not; they `return await` the delegate future directly, so a signing failure surfaces as a thrown exception rather than an empty string. This is a deliberate carve-out rather than an oversight: presigning is a one-shot setup computation where a silent empty URL would be far more dangerous than a loud failure, because an empty string propagates into HTML `href` attributes and CI job configs without any type-level complaint.

Sources: [minio_client.dart](lib/src/minio_client.dart#L405-L423), [7-result-style-wrapper-design-over-zuraffa_minio](7-result-style-wrapper-design-over-zuraffa_minio)

```mermaid
sequenceDiagram
    participant App as Your code
    participant MC as MinioClient
    participant D as zuraffa_minio delegate
    App->>MC: presignedGetObject(bucket, key, expires)
    Note over MC: No try/catch — no sentinel
    MC->>D: presignedGetObject(bucket, key, expires)
    D->>D: check bucket + object name validity
    D->>D: resolveCredentials() (static creds)
    D->>D: getBucketRegion(bucket)
    D-->>MC: signed URL string
    MC-->>App: String
    Note over App,D: Invalid name or negative expires throws through
```

Two validation behaviours are worth internalising before you wire a presigned URL into user-facing output. A negative `expires` is rejected by the delegate with an argument error, and malformed bucket or object names are rejected before any signature is computed — both surface as exceptions at the call site, not as `null`. Conversely, expiry is bounded only by the credential and server policy, not by the wrapper: the 7-day default is a default, not a ceiling, so a caller passing a very large `expires` gets a URL that the server may still refuse. Treat the value as a security decision, not a tuning parameter.

Sources: [minio_client.dart](lib/src/minio_client.dart#L405-L423), [package_config.json](.dart_tool/package_config.json#L461-L462)

One performance nuance follows from how the delegate resolves the signing region. The wrapper's constructor always supplies a region (defaulting to `us-east-1`), and the delegate short-circuits region lookup when a region is configured, so presigning on a `MinioClient` does not trigger a `GetBucketLocation` round-trip. Because the client is built with static credentials rather than a credential provider, credential resolution is likewise a local read. In practice, generating a presigned URL is an offline computation — which is precisely why letting its exceptions propagate costs nothing in latency terms.

Sources: [minio_client.dart](lib/src/minio_client.dart#L62-L79), [package_config.json](.dart_tool/package_config.json#L461-L462)

## Presigned GET as the Binary Egress Path

The presigned GET URL exists in this codebase to solve a concrete asymmetry in the read APIs. `getObject` collects the response stream into a `BytesBuilder` and then calls `utf8.decode`, returning `String?` — a binary object fetched that way is corrupted or replaced by U+FFFD. `fGetObject` is byte-faithful but writes to the local filesystem, which is useless when the consumer is a remote browser. Presigning is the only path that delivers arbitrary bytes to an arbitrary client without a server-side hop, which makes it the correct choice for the image and PDF artifacts that `MinIOArtifactHook` publishes.

Sources: [minio_client.dart](lib/src/minio_client.dart#L210-L225), [minio_client.dart](lib/src/minio_client.dart#L287-L305), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L18-L23)

```dart
// Server-side: publish, then mint a short-lived read link.
final client = MinioClient(
  endpoint: 'https://storage.zuzu.dev',
  accessKey: env.accessKey,
  secretKey: env.secretKey,
);
await client.putObjectBytes(
  bucket: 'artifacts',
  key: 'prod/scan/image_capture/product_photo/01923456-7890-abcd.jpg',
  bytes: imageBytes,
  contentType: 'image/jpeg',
);

// 15 minutes is ample for a single review session.
final url = await client.presignedGetObject(
  'artifacts',
  'prod/scan/image_capture/product_photo/01923456-7890-abcd.jpg',
  expires: 900,
);
// `url` is safe to embed in an <img src> or hand to a CI job.
```

The write-side counterpart inverts the trust model: `presignedPutObject` lets an untrusted client push bytes into your bucket at a key you chose. Because the key is fixed at signing time, the holder cannot redirect the write elsewhere, but they can overwrite that key repeatedly until expiry and they control the body entirely. Sign the narrowest key you can, keep `expires` short, and never presign a PUT against a key that a later process will read as authoritative without validation.

Sources: [minio_client.dart](lib/src/minio_client.dart#L413-L423)

## Lifecycle Verbs and Their Failure Contracts

Beyond presigning, four methods cover inspection, relocation, enumeration, and reclamation. All four obey the client's uniform rule: log at `severe` and return a sentinel, never throw. The sentinel choice matters because it is not always falsy in the way you expect — `listObjects` returns an empty list on failure, which is indistinguishable from a genuinely empty prefix, so a failed listing silently looks like "nothing to clean up."

| Verb | Signature | Success | Failure sentinel |
| --- | --- | --- | --- |
| `statObject` | `(bucket, key)` | `ObjectStat` (etag, size, lastModified, metadata) | `null` |
| `copyObject` | `({srcBucket, srcKey, destBucket, destKey})` | `true` | `false` |
| `listObjects` | `(bucket, {prefix, recursive = false})` | `List<ObjectInfo>` | `[]` (empty list) |
| `deleteObject` | `(bucket, key)` | `true` | `false` |
| `deleteObjects` | `(bucket, keys)` | `true` if all succeeded | `false` |

`statObject` is the only lifecycle verb that reshapes its result: the delegate's stat is projected into the local `ObjectStat` value class, coercing a missing ETag to `''` and a missing size to `0`, and flattening nullable `x-amz-meta-*` values to empty strings. That normalisation is what makes metadata safe to log and compare, but it also means a stat result of `size: 0, etag: ''` is ambiguous between a real empty object and an upstream field that never arrived.

Sources: [minio_client.dart](lib/src/minio_client.dart#L311-L327), [minio_client.dart](lib/src/minio_client.dart#L509-L526)

`copyObject` takes four named arguments and internally composes the source as a `'bucket/key'` string for the delegate, which means **cross-bucket copies are supported** but cross-region or cross-endpoint copies are not — there is a single delegate and therefore a single endpoint per client. `deleteObject` documents itself as succeeding "or if the object did not exist", so it is idempotent from the caller's perspective and needs no existence pre-check.

Sources: [minio_client.dart](lib/src/minio_client.dart#L329-L354), [minio_client.dart](lib/src/minio_client.dart#L227-L239)

```mermaid
stateDiagram-v2
    [*] --> Uploaded: putObject / putObjectBytes / fPutObject
    Uploaded --> Inspected: statObject -> ObjectStat
    Uploaded --> Listed: listObjects(prefix)
    Uploaded --> Copied: copyObject(destBucket, destKey)
    Copied --> Inspected: statObject on destination
    Uploaded --> Deleted: deleteObject (idempotent)
    Listed --> Deleted: deleteObjects(keys)
    Uploaded --> Expired: presigned URL TTL elapses
    Expired --> Deleted: deleteObject
    Deleted --> [*]
```

Note the last transition: expiry applies to the **URL**, not the object. A presigned link lapsing does not remove or archive the underlying data — reclamation is always an explicit `deleteObject` or `deleteObjects`. There is no lifecycle-policy API on this client (no bucket lifecycle configuration, no object tagging, no restore), so retention must be enforced either by the MinIO server's own configuration or by your code calling the delete verbs.

Sources: [minio_client.dart](lib/src/minio_client.dart#L405-L423), [minio_client.dart](lib/src/minio_client.dart#L227-L253)

## Prefix-Scoped Cleanup Composition

The reason-first key layout (`{pathPrefix}{reason}/{source}/{label}/{id}.{ext}`) is what makes lifecycle management tractable: every artifact of a given class shares a prefix, so listing and deletion compose into a single sweep. `listObjects` accepts a `prefix` and a `recursive` flag (default `false`, meaning "directory-style" grouping), and its output feeds `deleteObjects` directly.

```dart
// Reclaim every failure artifact from one source in one environment.
final stale = await client.listObjects(
  'artifacts',
  prefix: 'prod/failure/network_client/',
  recursive: true,
);
if (stale.isNotEmpty) {
  final ok = await client.deleteObjects(
    'artifacts',
    stale.map((o) => o.key).toList(),
  );
  // `ok == false` means at least one key failed; the log holds the detail.
}
```

Two cautions apply to this pattern. First, the `stale.isNotEmpty` guard is load-bearing precisely because a failed listing returns `[]`: without a separate `statObject` or `bucketExists` health check you cannot distinguish "prefix is clean" from "listing was denied". Second, the integration suite still carries a comment asserting that `MinioClient` has no `listObjects` and that cleanup therefore cannot enumerate keys — that comment is stale relative to the implemented surface and should not be taken as a statement of current capability.

Sources: [minio_client.dart](lib/src/minio_client.dart#L360-L395), [minio_client.dart](lib/src/minio_client.dart#L241-L253), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L509-L527)

## Verification Coverage and Gaps

Understanding what is actually tested is part of using these APIs correctly. The env-gated integration suite exercises exactly one lifecycle verb end-to-end — `deleteObject`, verified by a follow-up `getObject` returning `null` — and its teardown only asserts the bucket still exists rather than deleting the `test/` prefix it created. No test anywhere calls `presignedGetObject` or `presignedPutObject`, `statObject`, `copyObject`, or `deleteObjects`.

Sources: [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L176-L191), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L89-L92)

The unit-test fake explains why: `CapturingMinioClient` overrides only `putObject` and `putObjectBytes`, so any test that exercised a lifecycle verb would hit the real delegate and attempt a network call against the dummy endpoint. Extending that fake with capturing overrides for the stat/copy/list/delete family is the prerequisite for testing cleanup logic without a live server, and is the natural bridge into [Unit Testing with Capturing Fakes and Hook Isolation](13-unit-testing-with-capturing-fakes-and-hook-isolation). For running the lifecycle checks that do exist against real infrastructure, follow [Environment-Driven MinIO Integration Testing](14-environment-driven-minio-integration-testing).

Sources: [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L58-L108)

## Where to Go Next

With presigning and the lifecycle verbs in hand, the remaining storage topics split cleanly by concern. [Reason-First Object Key Structuring and Folder Normalization](9-reason-first-object-key-structuring-and-folder-normalization) explains why the prefixes you pass to `listObjects` are shaped the way they are, and [HTTP Header and S3 Metadata Sanitization](10-http-header-and-s3-metadata-sanitization) covers the `x-amz-meta-*` values you will read back out of `ObjectStat.metadata`. To see how artifacts arrive in the first place, continue to [Publishing Build and Failure Artifacts with Upload Hooks](4-publishing-build-and-failure-artifacts-with-upload-hooks).