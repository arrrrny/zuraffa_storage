Object storage uploads traverse a boundary where **untrusted, application-supplied strings** — artifact reasons, source names, trace identifiers, and free-form context metadata — are promoted into HTTP headers (`x-amz-meta-*` and `Content-Type`). Because S3/MinIO reject or corrupt requests containing control characters, non-ASCII bytes, or over-length header values, this package enforces a **two-layer, defense-in-depth sanitization pipeline**. The first layer, resident in the artifact hook, normalizes metadata *keys* and *values* derived from the `ArtifactContext`; the second layer, resident in the `MinioClient`, re-sanitizes the entire metadata map plus the `Content-Type` header immediately before dispatch. This page documents the exact normalization rules, the ASCII-safety contract, and the length-compaction strategy that together guarantee every outbound header is a printable, bounded ASCII string.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L198-L258), [minio_client.dart](lib/src/minio_client.dart#L438-L502)

## The Two-Layer Sanitization Model
Sanitization is deliberately distributed across the two architectural layers of the package so that neither the hook nor the client can emit an unsafe header, regardless of how the other behaves. The hook layer is responsible for *semantic* key derivation and value compaction of context-derived metadata; the client layer is the *last line of defense*, applying a uniform ASCII-and-length gate to every key/value pair — including the `Content-Type` header — that reaches the wire. This separation means a caller who bypasses the hook and invokes `MinioClient.putObject` directly still receives fully sanitized headers.

```mermaid
flowchart TD
    A["ArtifactContext<br/>reason, source, label,<br/>traceId, spanId, metadata"] --> B["_buildS3Metadata<br/>(Hook Layer 1)"]
    B --> C["_sanitizeMetadataKey<br/>normalize keys"]
    B --> D["_sanitizeMetadataValue<br/>compact values"]
    C --> E["s3Metadata map<br/>x-amz-meta-*"]
    D --> E
    E --> F["MinioClient.putObject / putObjectBytes"]
    G["contentType + metadata"] --> H["_withContentType<br/>(Client Layer 2)"]
    H --> I["_sanitizeHeaderValue<br/>ASCII + length gate"]
    F --> H
    I --> J["Sanitized headers<br/>→ zuraffa_minio delegate"]
```

The hook's constants (`_maxMetadataValueLength = 512`, `_metadataPreviewLength = 160`) and the client's constants (`_maxHeaderValueLength = 512`, `_headerPreviewLength = 200`) are independent, which is why the client's preview window is slightly wider than the hook's — the client is the authoritative gate and preserves a marginally longer preview when it must compact a value.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L234-L235), [minio_client.dart](lib/src/minio_client.dart#L435-L436)

## Layer 1 — Hook Metadata Construction and Key Normalization
The hook's `_buildS3Metadata` method translates the structured `ArtifactContext` into a flat `Map<String, String>` of S3 metadata. It routes every entry through a local `put` closure that sanitizes the key first (dropping the entry entirely if the key sanitizes to empty) and then sanitizes the value. The fixed semantic keys are emitted in a defined order, followed by arbitrary context metadata namespaced under a `ctx-` prefix.

| Metadata Key | Source Field | Condition |
| --- | --- | --- |
| `artifact-reason` | `context.reason` | Always |
| `artifact-source` | `context.source` | Emitted only when non-null |
| `artifact-label` | `context.label` | Emitted only when non-null |
| `trace-id` | `context.traceId` | Emitted only when non-null |
| `span-id` | `context.spanId` | Emitted only when non-null |
| `ctx-<key>` | `context.metadata` entries | One per entry, value stringified |

Key normalization, performed by `_sanitizeMetadataKey`, is a strict allow-list transformation: the key is trimmed and lowercased, then each rune is examined. Lowercase letters (`97–122`) and digits (`48–57`) pass through verbatim; any other rune (including dashes) is collapsed into a single `-`, with consecutive separators coalesced via the `previousWasDash` flag. Finally, leading and trailing dashes are stripped by a regular expression. The net effect is that `'URL Value'` becomes `url-value` and `'statusCode'` becomes `statuscode` — a form the test suite explicitly asserts while confirming the raw `'ctx-URL Value'` key is absent.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L237-L282), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L345-L353)

## Layer 1 — Value Compaction and the ASCII-Safety Contract
Value sanitization enforces the **ASCII-safety contract**: every emitted value must consist solely of code units in the printable range `32–126`, contain no CR/LF/TAB, and not exceed the length bound. `_sanitizeMetadataValue` first normalizes any run of `\r`, `\n`, or `\t` into a single space and trims the result. If the normalized string is empty it returns empty. It then applies a fast path: when `_isSafeHeaderValue` confirms every code unit lies in `32–126` **and** the length is within `_maxMetadataValueLength` (512), the value passes through unchanged.

When either condition fails — the value contains non-ASCII characters (e.g. an emoji or a Turkish `ı`) or exceeds 512 characters — the value is replaced with a **compacted summary** of the form `[sanitized len=N] <preview>`. The preview is produced by `_headerPreview`, which maps control characters to spaces, non-ASCII code units to `?`, collapses consecutive spaces, caps the output at `_metadataPreviewLength` (160) characters, and appends `...` when the original exceeded that window. This preserves diagnostic intent (you can still read the beginning of a long URL) while guaranteeing header safety. The test suite verifies both the `[sanitized len=` wrapper and that the resulting code units are all printable ASCII.

```mermaid
flowchart LR
    V["Raw value"] --> N["Normalize CRLF/TAB<br/>→ space, trim"]
    N --> E{"Empty?"}
    E -- Yes --> Z["Return ''"]
    E -- No --> S{"Safe ASCII<br/>32..126 AND<br/>len ≤ 512?"}
    S -- Yes --> P["Pass through<br/>unchanged"]
    S -- No --> C["'[sanitized len=N] '<br/>_headerPreview (160 cap)"]
```

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L284-L338), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L355-L372)

## Layer 2 — Client-Side Header Gate and Content-Type
The `MinioClient` applies a second, uniform gate through `_sanitizeHeaderValue`, invoked for every metadata value via `_sanitizeMetadata` and for the `Content-Type` header via `_withContentType`. The logic mirrors the hook's value sanitizer — normalize control whitespace, fast-path safe ASCII within `_maxHeaderValueLength` (512), otherwise emit `[sanitized len=N] <preview>` — but uses the wider `_headerPreviewLength` of 200 for its preview window. `_withContentType` composes the two: it sanitizes the incoming metadata map and then explicitly sets a sanitized `Content-Type`, ensuring the content type header (which may carry a `; charset=utf-8` suffix) is also ASCII-bounded before dispatch to the `zuraffa_minio` delegate.

| Aspect | Hook Layer (`_sanitizeMetadataValue`) | Client Layer (`_sanitizeHeaderValue`) |
| --- | --- | --- |
| Max value length | 512 (`_maxMetadataValueLength`) | 512 (`_maxHeaderValueLength`) |
| Preview window | 160 (`_metadataPreviewLength`) | 200 (`_headerPreviewLength`) |
| Key normalization | Yes (`_sanitizeMetadataKey`) | No (keys passed through) |
| Content-Type handling | N/A | Yes (`_withContentType`) |
| Non-ASCII replacement | `?` | `?` |
| Compaction wrapper | `[sanitized len=N] ...` | `[sanitized len=N] ...` |

Because both `putObject` (string) and `putObjectBytes` (binary) route through `_withContentType`, and `fPutObject` routes through `_sanitizeMetadata`, every upload path in the client is covered by the Layer 2 gate regardless of payload type.

Sources: [minio_client.dart](lib/src/minio_client.dart#L160-L208), [minio_client.dart](lib/src/minio_client.dart#L265-L285), [minio_client.dart](lib/src/minio_client.dart#L438-L502)

## Verification and Behavioral Guarantees
The sanitization contract is pinned by a dedicated test group, `MinIOArtifactHook metadata sanitization`, which uses a `CapturingMinioClient` fake to intercept the exact metadata map handed to the client. It feeds a deliberately hostile `ArtifactContext` — a URL containing a non-ASCII apostrophe and an embedded newline, an emoji-laden value, and a numeric status code — and asserts that all emitted keys are normalized (`ctx-url-value`, `ctx-emoji`, `ctx-statuscode`), that no value contains `\n` or `\r`, that every value's code units fall within `32–126`, and that over-length/non-ASCII values carry the `[sanitized len=` marker. This confirms the end-to-end guarantee: **no untrusted string can reach the wire as an unsafe HTTP header.**

Sources: [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L316-L378), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L70-L108)

## Related Reading
The sanitization pipeline feeds directly into how object keys are structured and how content types are inferred. Continue with [Content-Type Detection and Extension Mapping](11-content-type-detection-and-extension-mapping) to see how the sanitized `Content-Type` value is derived from artifact data, and [Reason-First Object Key Structuring and Folder Normalization](9-reason-first-object-key-structuring-and-folder-normalization) for the parallel normalization applied to key segments. For the surrounding upload flow, see [Presigned URLs and Object Lifecycle Operations](12-presigned-urls-and-object-lifecycle-operations).