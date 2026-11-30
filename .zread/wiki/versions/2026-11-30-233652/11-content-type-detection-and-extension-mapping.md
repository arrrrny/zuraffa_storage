Every artifact you publish to MinIO carries a **content type** — a short label like `text/html` or `image/png` that describes what the data actually is. This single value does two important jobs at once: it becomes the **file extension** in the stored object's key (so `.../abc-123.html` ends in `.html`), and it becomes the **HTTP `Content-Type` header** sent during the upload (so browsers and downstream tools know how to interpret the bytes). This page explains, step by step, how the `zuraffa_storage` package derives the extension, how the built-in mapping table works, and how you can override it — all without any guesswork.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L112-L129)

## The Two Jobs of a Content Type

Before diving into code, it helps to see the big picture. When you call `ArtifactPublisher.publish(...)`, you supply a `contentType`. From that one string, the `MinIOArtifactHook` produces a fully-qualified object key (with an extension) **and** forwards the content type to the upload client, which sets the HTTP header. The diagram below shows this dual flow.

```mermaid
flowchart TD
    A["You publish an artifact\ncontentType: 'text/html; charset=utf-8'"] --> B["MinIOArtifactHook.onPublish"]
    B --> C["_extensionFor(context)\nderive file extension"]
    B --> D["client.putObject / putObjectBytes\nforward contentType"]
    C --> E["Build full key\n.../abc-123.html"]
    D --> F["_withContentType\nHTTP 'Content-Type' header"]
    E --> G["Object stored in MinIO"]
    F --> G
```

The key takeaway for beginners: **the content type is the single source of truth**. You set it once, and both the filename extension and the upload header are derived from it consistently. The extension is appended to the key inside `onPublish`, while the content type itself is handed to the client for the header.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L194-L225)

## Where the Content Type Comes From

The `contentType` is not detected or guessed by this package — it is a **required input** you provide when constructing an `ArtifactContext` (defined in the core `zuraffa` package). The value is a standard MIME type string and may legally include parameters such as `; charset=utf-8`. The hook reads it directly from `context.contentType`, and the `ArtifactContext` also exposes convenience getters like `isText`, `isBinary`, `isHtml`, and `isImage` that classify the payload. Because the content type is caller-supplied, the package stays predictable: what you declare is exactly what gets stored and served.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L209-L225)

## Extension Mapping: The `_extensionFor` Method

The heart of extension mapping is a single, small method: `_extensionFor`. It takes the artifact's content type and returns a file extension (or `null` in theory, though in practice it always returns a value thanks to the final fallback). The method follows a strict, easy-to-follow sequence that always resolves in the same order.

```mermaid
flowchart TD
    S["context.contentType\n(e.g. 'text/html; charset=utf-8')"] --> N["Normalize:\nsplit(';').first\n.trim().toLowerCase()\n→ 'text/html'"]
    N --> O{"Exact match in\nextensionOverrides?"}
    O -- Yes --> R["Return override value"]
    O -- No --> P{"Prefix match in\nextensionOverrides?\n(ct.startsWith(key))"}
    P -- Yes --> R
    P -- No --> B["Built-in switch on\nnormalized content type"]
    B --> B2{"Known exact type?\n(text/html, image/png, ...)"}
    B2 -- Yes --> R2["Return mapped extension"]
    B2 -- No --> B3{"Starts with 'image/'?"}
    B3 -- Yes --> R3["'img'"]
    B3 -- No --> B4{"Starts with 'text/'?"}
    B4 -- Yes --> R4["'txt'"]
    B4 -- No --> R5["'bin' (default)"]
```

The first step is **normalization**. The raw content type is split on `;`, so any parameter like `charset=utf-8` is discarded, then the result is trimmed and lowercased. This means `'text/html; charset=utf-8'`, `'TEXT/HTML'`, and `'text/html'` all normalize to the same `'text/html'` and therefore map to the same extension. Normalization is what makes the mapping robust against the many equivalent ways a content type can be written.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L402-L404)

## Resolution Order: Overrides Before Defaults

After normalization, the method checks **user overrides first**, then falls back to built-in defaults. Overrides are matched in two passes: an **exact match** (the whole normalized content type equals a key) is checked first, and if that fails, a **prefix match** is attempted (the content type *starts with* a key, such as `'image/'` matching `'image/heic'`). Only when no override applies does the built-in table take over. This ordering guarantees that your customizations always win over the defaults, which is exactly what you want when adapting the package to a specific app.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L406-L410)

## The Built-in Mapping Table

When no override matches, a `switch` expression maps the normalized content type to an extension. The table below lists every built-in mapping, including the prefix-based fallbacks and the final default. Notice that the two `image/` and `text/` prefix rules act as safety nets for content types that are not explicitly listed, and `bin` is the catch-all for anything else.

| Normalized Content Type | Extension | Match Type |
|---|---|---|
| `text/html` | `html` | Exact |
| `application/json` | `json` | Exact |
| `text/plain` | `txt` | Exact |
| `text/xml` | `xml` | Exact |
| `application/xml` | `xml` | Exact |
| `image/jpeg` | `jpg` | Exact |
| `image/png` | `png` | Exact |
| `image/gif` | `gif` | Exact |
| `image/webp` | `webp` | Exact |
| `image/svg+xml` | `svg` | Exact |
| `application/pdf` | `pdf` | Exact |
| `application/octet-stream` | `bin` | Exact |
| `image/*` (any other image) | `img` | Prefix |
| `text/*` (any other text) | `txt` | Prefix |
| anything else | `bin` | Default |

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L412-L429)

## Customizing Extensions with Overrides

The `MinIOArtifactHook` constructor exposes an `extensionOverrides` map (defaulting to empty) that lets you reshape the mapping without touching the library. Each key is either an **exact content type** (like `'application/json'`) or a **prefix** (like `'image/'`), and each value is the extension **without a leading dot**. Because overrides are consulted before the built-in table, you can both add new mappings and shadow existing ones. The example below shows how to make JSON artifacts use `.jsonl` and route every image type to `.dat`.

```dart
final hook = MinIOArtifactHook(
  client: client,
  bucket: 'artifacts',
  extensionOverrides: {
    'application/json': 'jsonl', // exact match wins
    'image/': 'dat',             // prefix match for all images
  },
);
```

The comparison table below summarizes when to reach for each override style, so you can pick the right key granularity for your needs.

| Override Style | Example Key | Matches | Best For |
|---|---|---|---|
| Exact | `'application/json'` | Only that exact type | Overriding one specific type |
| Prefix | `'image/'` | Any type starting with `image/` | Grouping a whole family of types |

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L112-L148)

## Content Type as the HTTP Header

The extension is only half the story. When the hook actually uploads, it passes `context.contentType` to the client's `putObject` or `putObjectBytes` method. Inside the client, the `_withContentType` helper merges the content type into the request metadata under the `Content-Type` key, running it through `_sanitizeHeaderValue` first. That sanitizer collapses newlines and tabs, and — if the value is not clean printable ASCII or exceeds the length limit — replaces it with a safe `[sanitized len=N] preview` summary. This guarantees the header is always valid HTTP, no matter what string the caller supplied.

Sources: [minio_client.dart](lib/src/minio_client.dart#L438-L502)

## File-Based Uploads and Auto-Detection

There is one path where you do **not** supply a content type at all: `fPutObject`, which uploads a local file from disk. Its documentation notes that the content type is **auto-detected from the file extension**, and this detection is delegated to the underlying `zuraffa_minio` fork rather than implemented in this package. This is the mirror image of the hook's behavior — the hook goes *content type → extension*, while `fPutObject` goes *extension → content type*. For artifact publishing through `MinIOArtifactHook`, though, the content type always comes from your `ArtifactContext`, so the `_extensionFor` logic described above is the one that governs your stored keys.

Sources: [minio_client.dart](lib/src/minio_client.dart#L259-L285)

## Where to Go Next

Now that you understand how a content type becomes both a file extension and an HTTP header, you can see how it fits into the larger storage workflow. To learn how the object key is assembled around that extension, read [Reason-First Object Key Structuring and Folder Normalization](9-reason-first-object-key-structuring-and-folder-normalization). To see how the content type and other metadata are sanitized for S3, continue with [HTTP Header and S3 Metadata Sanitization](10-http-header-and-s3-metadata-sanitization). For the broader picture of how artifacts flow through the client, see [Configuring and Using the S3/MinIO Object Client](3-configuring-and-using-the-s3-minio-object-client).