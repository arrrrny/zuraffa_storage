Welcome to the hands-on guide for **`MinioClient`**, the core S3/MinIO object client in `zuraffa_storage`. Whether you need to persist raw application files, query object metadata, generate temporary download links, or inspect bucket contents directly, `MinioClient` gives you a clean, beginner-friendly API that wraps the underlying `zuraffa_minio` driver without throwing unhandled exceptions. By the end of this page, you will know how to configure your client, prepare buckets, transfer text and binary objects, manage file uploads and downloads, list and copy objects, and generate presigned URLs with confidence.

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11), [minio_client.dart](lib/src/minio_client.dart#L9-L79), [README.md](README.md#L14-L33)

## How MinioClient Fits into Your Project
In `zuraffa_storage`, object storage logic is isolated inside a single companion package so your application only pulls in the S3/MinIO dependency stack when needed. The public barrel file exports `MinioClient` alongside the artifact hooks, while all low-level HTTP and S3 protocol details remain encapsulated behind a private `official.Minio` delegate from `zuraffa_minio`. When you call any method on `MinioClient`, the client automatically parses your endpoint URL, configures SSL and path-style addressing, sanitizes headers and metadata, and returns a predictable Dart value (`bool`, `String?`, `ObjectStat?`, or `List<ObjectInfo>`) instead of throwing network or S3 exceptions.

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11), [minio_client.dart](lib/src/minio_client.dart#L33-L79), [minio_client.dart](lib/src/minio_client.dart#L438-L503)

```mermaid
graph TD
    App["Your Dart Application"] -->|import| Barrel["package:zuraffa_storage/zuraffa_storage.dart"]
    Barrel -->|exports| Client["MinioClient"]
    Client -->|parses endpoint & sets useSSL/pathStyle| Config["Constructor Configuration"]
    Config -->|delegates calls to| Delegate["official.Minio (zuraffa_minio)"]
    Delegate -->|S3 / HTTPS API| Server[("MinIO / S3 Server")]
    Client -->|sanitizes metadata & catches errors| Result["Result-Style Return Values<br/>(bool, String?, ObjectStat?, List<ObjectInfo>)"]
```

The diagram above illustrates the **Result-style wrapper architecture**: your application code interacts exclusively with `MinioClient`, which handles URL normalization, header sanitization, and exception logging before returning simple, non-throwing return values.

Sources: [minio_client.dart](lib/src/minio_client.dart#L33-L79), [minio_client.dart](lib/src/minio_client.dart#L88-L147), [minio_client.dart](lib/src/minio_client.dart#L160-L208)

### Visual Project Structure
The `zuraffa_storage` repository is intentionally compact. `MinioClient` and its two companion data classes (`ObjectStat` and `ObjectInfo`) live in `lib/src/minio_client.dart` and are re-exported through `lib/zuraffa_storage.dart`:

```text
zuraffa_storage/
├── lib/
│   ├── zuraffa_storage.dart        # Public barrel exporting MinioClient and hooks
│   └── src/
│       ├── minio_client.dart       # MinioClient, ObjectStat, and ObjectInfo classes
│       ├── minio_artifact_hook.dart # Automated artifact upload hook
│       └── minio_upload_hook.dart   # Deprecated backward-compatible hook alias
├── test/
│   ├── artifact_publisher_test.dart          # Unit tests with CapturingMinioClient
│   └── artifact_publisher_integration_test.dart  # Live MinIO round-trip tests
├── example/README.md               # Minimal MinioClient setup snippets
└── pubspec.yaml                    # Dependencies: zuraffa ^7.6.1, zuraffa_minio ^7.6.1
```

Sources: [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11), [minio_client.dart](lib/src/minio_client.dart#L505-L545), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L58-L108)

## Step-by-Step Client Configuration and First Upload
Configuring and using `MinioClient` follows a predictable four-step sequence. Each stage is independent, meaning you can verify bucket connectivity before uploading your first object.

```mermaid
flowchart TD
    A["Step 1: Import Barrel<br/>package:zuraffa_storage/zuraffa_storage.dart"] --> B["Step 2: Instantiate MinioClient<br/>endpoint, accessKey, secretKey, region, pathStyle"]
    B --> C["Step 3: Ensure Bucket Exists<br/>await client.ensureBucket('my-bucket')"]
    C --> D["Step 4: Upload or Fetch Object<br/>putObject / putObjectBytes / getObject"]
    D --> E{"Need File Transfer<br/>or Presigned URL?"}
    E -->|Yes| F["Use fPutObject / fGetObject<br/>or presignedGetObject"]
    E -->|No| G["Inspect Result & Close<br/>client.close()"]
    F --> G
```

Sources: [minio_client.dart](lib/src/minio_client.dart#L14-L32), [minio_client.dart](lib/src/minio_client.dart#L62-L121), [minio_client.dart](lib/src/minio_client.dart#L160-L182), [example/README.md](example/README.md#L6-L24)

### Step 1: Import the Library
Add `zuraffa_storage` to your `pubspec.yaml` (which requires `zuraffa: ^7.6.1` and Dart SDK `^3.11.0`) and import the single public barrel file at the top of your Dart file. This exposes `MinioClient`, `ObjectStat`, and `ObjectInfo` without exposing internal implementation files.

```dart
import 'package:zuraffa_storage/zuraffa_storage.dart';
```

Sources: [pubspec.yaml](pubspec.yaml#L1-L16), [zuraffa_storage.dart](lib/zuraffa_storage.dart#L1-L11), [README.md](README.md#L35-L55)

### Step 2: Configure Constructor Parameters
The `MinioClient` constructor accepts five parameters. Three are required (`endpoint`, `accessKey`, `secretKey`), and two have sensible defaults tailored for MinIO (`region: 'us-east-1'` and `pathStyle: true`). Internally, the constructor strips the `http://` or `https://` scheme prefix from `endpoint` before passing the host and port to `zuraffa_minio`, while setting `useSSL` based on whether your `endpoint` starts with `'https'`.

| Parameter | Type | Required | Default | Description |
| :--- | :--- | :--- | :--- | :--- |
| `endpoint` | `String` | **Yes** | — | Base URL including scheme and port (e.g., `'http://localhost:9000'` or `'https://minio.myapp.com'`). An `https` prefix automatically enables SSL. |
| `accessKey` | `String` | **Yes** | — | S3 access key (or MinIO username, such as `'minioadmin'`). |
| `secretKey` | `String` | **Yes** | — | S3 secret key (or MinIO password, such as `'minioadmin'`). |
| `region` | `String` | No | `'us-east-1'` | AWS region string. MinIO uses `'us-east-1'` by default. |
| `pathStyle` | `bool` | No | `true` | Uses path-style addressing (`host/bucket/key`). Keep `true` for MinIO; set to `false` only for AWS S3 virtual-hosted style buckets. |

Sources: [minio_client.dart](lib/src/minio_client.dart#L38-L79), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L74-L87)

### Step 3: Prepare Your Bucket
Before putting objects into storage, verify that your target bucket exists or create it automatically using `ensureBucket(bucket)`. Calling `ensureBucket` attempts to create the bucket via `makeBucket` and gracefully falls back to `bucketExists` if the bucket was already provisioned, returning `true` in either case.

```dart
final client = MinioClient(
  endpoint: 'http://localhost:9000',
  accessKey: 'minioadmin',
  secretKey: 'minioadmin',
);

final ready = await client.ensureBucket('artifacts');
if (!ready) {
  print('Unable to create or access bucket — check logs and credentials.');
}
```

Sources: [minio_client.dart](lib/src/minio_client.dart#L62-L121), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L99-L112)

### Step 4: Perform Your First Object Operation
Once your client is configured and your bucket is ready, you can upload strings, upload binary byte arrays, or download existing objects using straightforward method calls:

```dart
final uploaded = await client.putObject(
  bucket: 'artifacts',
  key: 'reports/hello.txt',
  data: 'Hello from zuraffa_storage',
  contentType: 'text/plain',
  metadata: {'author': 'zuraffa-agent'},
);

if (uploaded) {
  final content = await client.getObject('artifacts', 'reports/hello.txt');
  print('Downloaded: $content');
}
```

Sources: [minio_client.dart](lib/src/minio_client.dart#L153-L225), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L114-L154)

## Complete MinioClient API Reference by Category
`MinioClient` organizes its 15 public methods into five logical groups: **Bucket Management**, **In-Memory Object Operations**, **File-Based Transfers**, **Metadata, Copy & Listing**, and **Presigned URLs**. The summary table below maps each method to its return type and primary purpose before we examine practical examples for each group.

| Category | Method | Return Type | Success Return | Failure Return |
| :--- | :--- | :--- | :--- | :--- |
| **Bucket Management** | `bucketExists(bucket)` | `Future<bool>` | `true` | `false` |
| | `ensureBucket(bucket)` | `Future<bool>` | `true` (created or exists) | `false` |
| | `removeBucket(bucket)` | `Future<bool>` | `true` | `false` |
| | `getBucketRegion(bucket)` | `Future<String?>` | Region string (e.g. `'us-east-1'`) | `null` |
| **In-Memory Objects** | `putObject(...)` | `Future<bool>` | `true` | `false` |
| | `putObjectBytes(...)` | `Future<bool>` | `true` | `false` |
| | `getObject(bucket, key)` | `Future<String?>` | UTF-8 decoded `String` | `null` |
| | `deleteObject(bucket, key)` | `Future<bool>` | `true` | `false` |
| | `deleteObjects(bucket, keys)` | `Future<bool>` | `true` | `false` |
| **File-Based Transfers** | `fPutObject(...)` | `Future<bool>` | `true` | `false` |
| | `fGetObject(...)` | `Future<bool>` | `true` | `false` |
| **Metadata, Copy & List** | `statObject(bucket, key)` | `Future<ObjectStat?>` | `ObjectStat` instance | `null` |
| | `copyObject(...)` | `Future<bool>` | `true` | `false` |
| | `listObjects(bucket, ...)` | `Future<List<ObjectInfo>>` | Populated `List<ObjectInfo>` | `[]` (empty list) |
| **Presigned URLs** | `presignedGetObject(...)` | `Future<String>` | Presigned GET URL string | Throws if delegate fails |
| | `presignedPutObject(...)` | `Future<String>` | Presigned PUT URL string | Throws if delegate fails |

Sources: [minio_client.dart](lib/src/minio_client.dart#L81-L423), [minio_client.dart](lib/src/minio_client.dart#L509-L545)

### 1. Bucket Management Operations
Bucket methods let you check availability, provision storage containers on demand, inspect region metadata, and clean up empty buckets when tearing down test environments.

| Method | Parameters | Description |
| :--- | :--- | :--- |
| `bucketExists` | `String bucket` | Checks whether a bucket exists and is accessible. Logs `SEVERE` and returns `false` on error. |
| `ensureBucket` | `String bucket` | Attempts `makeBucket(bucket, region)`. If creation fails, checks `bucketExists(bucket)` and returns `true` if it already exists. |
| `removeBucket` | `String bucket` | Removes an empty bucket via `removeBucket`. Returns `true` on success, `false` on failure. |
| `getBucketRegion` | `String bucket` | Retrieves the region string for a bucket, or `null` on failure. |

Sources: [minio_client.dart](lib/src/minio_client.dart#L85-L147), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L99-L112)

### 2. Uploading and Retrieving In-Memory Objects
When working with payloads already held in memory—such as an HTML response body, a JSON string, or compressed image bytes—use `putObject` for UTF-8 strings or `putObjectBytes` for raw `Uint8List` binary arrays. Both methods automatically merge `Content-Type` into your optional `metadata` map (`x-amz-meta-*`) and sanitize all header values before dispatching the request.

| Method | Required Parameters | Optional Parameters | Behavior |
| :--- | :--- | :--- | :--- |
| `putObject` | `bucket`, `key`, `data` (`String`) | `contentType` (`'application/octet-stream'`), `metadata` (`Map<String, String>?`) | Encodes `data` as UTF-8 bytes and uploads via `Stream.value`. |
| `putObjectBytes` | `bucket`, `key`, `bytes` (`Uint8List`) | `contentType` (`'application/octet-stream'`), `metadata` (`Map<String, String>?`) | Uploads raw binary `bytes` directly via `Stream.value`. |
| `getObject` | `bucket`, `key` (`String`) | — | Buffers the response stream with `BytesBuilder` and decodes the result as a UTF-8 `String`, or returns `null` if missing. |
| `deleteObject` | `bucket`, `key` (`String`) | — | Removes a single object; returns `true` on success. |
| `deleteObjects` | `bucket`, `keys` (`List<String>`) | — | Batch-removes multiple keys in a single S3 request. |

Sources: [minio_client.dart](lib/src/minio_client.dart#L153-L253), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L114-L191)

```dart
// Upload a binary PNG payload
final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]);
await client.putObjectBytes(
  bucket: 'artifacts',
  key: 'images/pixel.png',
  bytes: pngBytes,
  contentType: 'image/png',
);

// Retrieve text content and delete the object
final text = await client.getObject('artifacts', 'reports/hello.txt');
await client.deleteObject('artifacts', 'reports/hello.txt');
```

Sources: [minio_client.dart](lib/src/minio_client.dart#L160-L239), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L156-L191)

### 3. File-Based Uploads and Downloads
For local files on disk, `fPutObject` and `fGetObject` stream data directly between the filesystem and your S3/MinIO bucket without loading entire files into memory. Note that `fPutObject` delegates Content-Type detection to `zuraffa_minio` based on the file extension and sanitizes any custom `metadata` map you supply.

| Method | Required Parameters | Optional Parameters | Key Detail |
| :--- | :--- | :--- | :--- |
| `fPutObject` | `bucket`, `key`, `filePath` (`String`) | `metadata` (`Map<String, String>?`) | Uploads a local file; Content-Type is auto-detected from `filePath` extension. |
| `fGetObject` | `bucket`, `key`, `filePath` (`String`) | — | Downloads an object to `filePath` on the local filesystem. |

Sources: [minio_client.dart](lib/src/minio_client.dart#L259-L305)

### 4. Inspecting Metadata, Copying, and Listing Objects
To inspect stored objects without downloading their full payload, list directory hierarchies, or duplicate objects server-side, use `statObject`, `listObjects`, and `copyObject`. Both `statObject` and `listObjects` return lightweight data classes (`ObjectStat` and `ObjectInfo`) defined at the bottom of `minio_client.dart`.

| Method / Class | Parameters / Fields | Return / Structure Details |
| :--- | :--- | :--- |
| `statObject` | `String bucket`, `String key` | Returns `ObjectStat?` containing `etag` (`String`), `size` (`int`), `lastModified` (`DateTime?`), and `metadata` (`Map<String, String>`). |
| `copyObject` | `srcBucket`, `srcKey`, `destBucket`, `destKey` | Server-side copies an object from source to destination and returns `true` on success. |
| `listObjects` | `String bucket`, `{String? prefix, bool recursive = false}` | Returns `List<ObjectInfo>` containing `key`, `size`, `etag`, and `lastModified`. Returns `[]` on error. |
| `ObjectInfo` | `key`, `size`, `etag`, `lastModified` | Immutable data class representing a single item returned by `listObjects`. |

Sources: [minio_client.dart](lib/src/minio_client.dart#L311-L395), [minio_client.dart](lib/src/minio_client.dart#L528-L545)

```dart
final stat = await client.statObject('artifacts', 'reports/hello.txt');
print('Size: ${stat?.size} bytes, ETag: ${stat?.etag}');

final objects = await client.listObjects(
  'artifacts',
  prefix: 'reports/',
  recursive: true,
);
for (final obj in objects) {
  print('Found: ${obj.key} (${obj.size} bytes)');
}
```

Sources: [minio_client.dart](lib/src/minio_client.dart#L314-L395), [artifact_publisher_integration_test.dart](test/artifact_publisher_integration_test.dart#L233-L240)

### 5. Generating Presigned URLs and Closing the Client
Presigned URLs allow external clients, browsers, or CI runners to download or upload objects directly to MinIO/S3 for a limited time window without possessing your `accessKey` or `secretKey`. Both presigned methods default to `expires: 604800` seconds (7 days). When your application shuts down, call `client.close()` to maintain API symmetry with standard client lifecycles.

| Method | Parameters | Default Expiry | Purpose |
| :--- | :--- | :--- | :--- |
| `presignedGetObject` | `String bucket`, `String key`, `{int expires = 604800}` | 7 days (`604800`s) | Generates a temporary, credential-free HTTP GET URL. |
| `presignedPutObject` | `String bucket`, `String key`, `{int expires = 604800}` | 7 days (`604800`s) | Generates a temporary, credential-free HTTP PUT upload URL. |
| `close` | — | — | No-op method retained for API compatibility (`zuraffa_minio` manages its own HTTP client lifecycle). |

Sources: [minio_client.dart](lib/src/minio_client.dart#L401-L433)

## Understanding Result-Style Returns vs. Traditional Try/Catch
Beginners coming from raw HTTP or AWS SDK clients often wrap every storage call in `try { ... } catch (e) { ... }` blocks. `MinioClient` eliminates that boilerplate by catching errors internally, logging them via the `logging` package (`Logger('MinioClient')`), and returning a safe sentinel value. The comparison table below contrasts traditional throwing code with the `MinioClient` approach.

| Operation Scenario | Traditional Throwing Client (Before) | `MinioClient` Result-Style (After) |
| :--- | :--- | :--- |
| **Check if bucket exists** | `try { await s3.headBucket(...); return true; } catch (_) { return false; }` | `final exists = await client.bucketExists('my-bucket');` |
| **Upload string data** | `try { await s3.put(...); } catch (e) { rethrow; }` | `final ok = await client.putObject(bucket: 'b', key: 'k', data: 'hello');` |
| **Fetch object content** | `try { return await s3.get(...); } catch (e) { throw StateError(e); }` | `final content = await client.getObject('b', 'k'); // null if failed` |
| **Stat object metadata** | `try { return await s3.stat(...); } catch (_) { return null; }` | `final stat = await client.statObject('b', 'k'); // null if failed` |
| **List objects by prefix** | `try { return await s3.list(...); } catch (_) { return []; }` | `final items = await client.listObjects('b', prefix: 'logs/');` |

Sources: [minio_client.dart](lib/src/minio_client.dart#L88-L147), [minio_client.dart](lib/src/minio_client.dart#L160-L225), [minio_client.dart](lib/src/minio_client.dart#L314-L395)

### Automatic Header & Metadata Sanitization
Whenever you pass `contentType` or `metadata` to `putObject`, `putObjectBytes`, or `fPutObject`, `MinioClient` automatically sanitizes values before sending them over the wire. Control characters (`\r`, `\n`, `\t`) are collapsed into spaces, non-printable or non-ASCII characters are replaced, and values exceeding 512 characters are compacted into an ASCII-safe preview prefixed with `[sanitized len=N]`. This prevents malformed S3 metadata headers from breaking uploads when your payload contains raw URLs or error traces.

Sources: [minio_client.dart](lib/src/minio_client.dart#L435-L502), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L325-L377)

## Troubleshooting Common Client Issues
Because `MinioClient` logs failures rather than throwing exceptions, checking the return value and log output is the fastest way to diagnose configuration issues.

| Symptom / Return Value | Likely Root Cause | How to Fix |
| :--- | :--- | :--- |
| `ensureBucket` or `putObject` returns `false` | Bucket does not exist, `accessKey`/`secretKey` is invalid, or `endpoint` is missing `http://` / `https://` and port. | Verify `endpoint` format (e.g. `'http://localhost:9000'`), call `ensureBucket` first, and attach a `logging` listener to see `SEVERE` logs. |
| `getObject` or `statObject` returns `null` | Object key has a typo, wrong casing, or missing file extension. | Call `listObjects(bucket, prefix: 'folder/')` to inspect exact stored object keys. |
| `listObjects` returns an empty list `[]` | `prefix` does not match any keys, or `recursive` is `false` when keys are nested in subfolders. | Set `recursive: true` or narrow down `prefix` step by step. |
| Uploaded `Content-Type` or metadata looks truncated | Custom header value exceeded 512 characters or contained non-ASCII characters. | Keep metadata values short and printable ASCII; check for `[sanitized len=...]` in stored metadata. |

Sources: [minio_client.dart](lib/src/minio_client.dart#L88-L147), [minio_client.dart](lib/src/minio_client.dart#L178-L225), [minio_client.dart](lib/src/minio_client.dart#L367-L395), [minio_client.dart](lib/src/minio_client.dart#L458-L502)

## Suggested Reading Progression
Now that you can configure and operate `MinioClient` directly, continue through the **Get Started** tier and explore the **Deep Dive** pages that explain the mechanics behind the client:

1. **[Publishing Build and Failure Artifacts with Upload Hooks](4-publishing-build-and-failure-artifacts-with-upload-hooks)** — learn how `MinIOArtifactHook` uses your `MinioClient` to automate artifact persistence.
2. **[Enabling the Storage Capability in Zuraffa Projects](5-enabling-the-storage-capability-in-zuraffa-projects)** — register the storage plugin in Zuraffa projects via the `zfa` CLI.
3. **[Result-Style Wrapper Design over zuraffa_minio](7-result-style-wrapper-design-over-zuraffa_minio)** — explore the architectural philosophy behind non-throwing return values.
4. **[HTTP Header and S3 Metadata Sanitization](10-http-header-and-s3-metadata-sanitization)** — dive into the exact normalization rules for HTTP headers and `x-amz-meta-*` attributes.
5. **[Presigned URLs and Object Lifecycle Operations](12-presigned-urls-and-object-lifecycle-operations)** — examine advanced patterns for expiring links and object management.