The storage companion ships `MinIOArtifactHook`, but the machinery that decides *which* hooks run and *in what order* lives one layer up in the core `zuraffa` package's `ArtifactPublisher`. This page documents that registry-and-dispatch engine as it is consumed from `zuraffa_storage`: how hooks are registered and replaced, how priority ordering is computed, how `shouldPublish` filters the candidate set, and how a single failing hook is prevented from blocking the rest. Understanding this spine is essential before you register the MinIO hook or author a custom one, because every artifact upload you trigger ultimately flows through this deterministic, fault-isolated pipeline.

Sources: [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L85-L137), [artifact_publisher.dart](/Users/arrrrny/.pub-cache/hosted/pub.dev/zuraffa-7.6.0/lib/src/core/artifact_publisher.dart#L276-L300)

## The Registry and Dispatch Model at a Glance

`ArtifactPublisher` is a **process-wide singleton** — its factory constructor always returns the same private instance, and `ArtifactPublisher.instance` exposes it as a convenience getter. All hooks live in a single in-memory `List<ArtifactHook>` that is kept **sorted by ascending priority** at all times. Publishing is a two-phase operation: first the registry filters candidates through each hook's `shouldPublish` predicate, then it invokes the survivors sequentially in priority order, isolating failures per hook. The diagram below shows the participant relationships and the control flow of a single `publish` call.

```mermaid
classDiagram
    class ArtifactPublisher {
        -List~ArtifactHook~ _hooks
        -bool _isDisposed
        +instance() ArtifactPublisher
        +register(ArtifactHook)
        +unregister(String id)
        +clear()
        +hooks() List~ArtifactHook~
        +publish(data, ...) Future
        +publishFireAndForget(data, ...)
        +dispose()
    }
    class ArtifactHook {
        <<abstract>>
        +id() String
        +priority() int
        +shouldPublish(ctx) bool
        +onPublish(ctx) Future
    }
    class MinIOArtifactHook {
        +id = "minio-artifact"
        +priority = 100
        +onPublish(ctx)
    }
    class MinIOUploadHook {
        <<deprecated>>
        -MinIOArtifactHook _delegate
        +id() delegate.id
        +priority() delegate.priority
    }
    ArtifactPublisher "1" o-- "*" ArtifactHook : sorted registry
    ArtifactHook <|-- MinIOArtifactHook
    ArtifactHook <|-- MinIOUploadHook
    MinIOUploadHook ..> MinIOArtifactHook : delegates
```

The registry is deliberately minimal: a list, a sort, and a filter. There is no async queue, no worker pool, and no retry layer inside the publisher itself — ordering and fault isolation are the only guarantees it provides.

Sources: [artifact_publisher.dart](/Users/arrrrny/.pub-cache/hosted/pub.dev/zuraffa-7.6.0/lib/src/core/artifact_publisher.dart#L276-L300), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L19-L78)

## Registration, Replacement, and Priority Sorting

Registration is **idempotent by identifier with replace semantics**. When you call `register(hook)`, the publisher first invokes `unregister(hook.id)` to remove any existing hook sharing that `id`, then appends the new hook and re-sorts the entire list with `a.priority.compareTo(b.priority)`. Because the sort key is the integer `priority` and the comparison is ascending, **lower priority values run first** and the default priority is `0`. The `hooks` getter returns an `List.unmodifiable` view of the sorted list, so external code can observe ordering without mutating it.

The replace-by-id rule has a subtle consequence worth internalizing: `MinIOArtifactHook` fixes its `id` to `'minio-artifact'` and its `priority` to `100`, and the deprecated `MinIOUploadHook` **delegates both `id` and `priority` to its internal `MinIOArtifactHook` delegate**. Registering a `MinIOUploadHook` and a `MinIOArtifactHook` in the same process therefore collide on the same id — the second registration silently replaces the first. This is by design for backward compatibility, but it means you should register exactly one MinIO-family hook per process.

| Operation | Signature | Behavior |
|---|---|---|
| Register | `register(ArtifactHook hook)` | Removes same-id hook, appends, re-sorts ascending by `priority`; ignored after `dispose` |
| Unregister | `unregister(String id)` | Removes all hooks whose `id` matches |
| Clear | `clear()` | Empties the registry |
| Observe | `hooks` (getter) | Unmodifiable list, sorted by priority |
| Default priority | `ArtifactHook.priority` | `0` (lowest runs first) |
| MinIO priority | `MinIOArtifactHook.priority` | `100` (runs after default-priority hooks) |

Sources: [artifact_publisher.dart](/Users/arrrrny/.pub-cache/hosted/pub.dev/zuraffa-7.6.0/lib/src/core/artifact_publisher.dart#L302-L329), [minio_artifact_hook.dart](lib/src/minio_artifact_hook.dart#L133-L137), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L65-L73)

## The Dispatch Sequence: Filter, Then Execute in Order

`publish` executes a fixed, verifiable sequence. It first short-circuits if the publisher has been disposed, then resolves W3C trace/span IDs (auto-capturing from the active OTel span when not explicitly supplied), and constructs a single immutable `ArtifactContext` that is shared across every hook. Next it computes the **applicable set** with `_hooks.where((h) => h.shouldPublish(context))` — because `_hooks` is already sorted, this filtered iterable preserves priority order. If no hook accepts the context, the method returns early without logging an upload. Otherwise it iterates the survivors, `await`ing each `onPublish` in turn.

```mermaid
flowchart TD
    A[publish called] --> B{disposed?}
    B -- yes --> Z[log warning, return]
    B -- no --> C[resolve trace/span IDs]
    C --> D[build ArtifactContext]
    D --> E[_hooks.where shouldPublish]
    E --> F{applicable empty?}
    F -- yes --> Y[return silently]
    F -- no --> G[log publishing summary]
    G --> H[for each hook in priority order]
    H --> I[await onPublish]
    I --> J{throws?}
    J -- yes --> K[log severe, continue]
    J -- no --> L[log hook completed]
    K --> H
    L --> H
```

The critical ordering guarantee is that **the loop never re-sorts**; it relies entirely on the invariant established at registration time. This means priority is a *registration-time* property, not a dispatch-time one — mutating a hook's priority after registration has no effect until the hook is re-registered.

Sources: [artifact_publisher.dart](/Users/arrrrny/.pub-cache/hosted/pub.dev/zuraffa-7.6.0/lib/src/core/artifact_publisher.dart#L337-L392)

## Filtering with `shouldPublish`

Each hook decides independently whether a given artifact concerns it. The base `ArtifactHook.shouldPublish` returns `true` unconditionally, so a hook that does not override it — **including `MinIOArtifactHook`, which handles every artifact** — participates in every publish. Hooks that care about only a subset of traffic (for example, only `reason == 'failure'`) override the predicate to narrow their scope. The deprecated `MinIOUploadHook` forwards `shouldPublish` to its delegate, so it inherits the delegate's accept-all behavior. Filtering happens *before* `onPublish`, so a rejected hook is never invoked and never contributes to the applicable-count log line.

Sources: [artifact_publisher.dart](/Users/arrrrny/.pub-cache/hosted/pub.dev/zuraffa-7.6.0/lib/src/core/artifact_publisher.dart#L210-L214), [minio_upload_hook.dart](lib/src/minio_upload_hook.dart#L71-L73)

## Fault Isolation and Lifecycle Guarantees

The publisher's most important runtime property is **per-hook fault isolation**. Each `onPublish` call is wrapped in its own `try/catch`; a thrown exception is logged at `severe` level with its stack trace and the loop proceeds to the next hook. A single misbehaving hook can therefore never starve or block the others — a guarantee the base class documents explicitly and the test suite verifies directly. Two lifecycle controls reinforce this: `publishFireAndForget` wraps `publish` in `unawaited` so callers can trigger uploads without blocking, and `dispose` sets an internal flag that causes all subsequent `register` and `publish` calls to be ignored with a warning, after clearing the registry.

| Guarantee | Mechanism | Verified By |
|---|---|---|
| Lower priority runs first | Ascending sort at `register` | `hooks are called in priority order` → `['low','mid','high']` |
| Same-id replacement | `unregister` before append | `register replaces hook with same id` |
| Predicate filtering | `where shouldPublish` | `shouldPublish filters hooks` |
| Failure isolation | Per-hook `try/catch` + continue | `hook exception does not block other hooks` |
| Fire-and-forget | `unawaited(publish(...))` | `publishFireAndForget` wrapper |

Sources: [artifact_publisher.dart](/Users/arrrrny/.pub-cache/hosted/pub.dev/zuraffa-7.6.0/lib/src/core/artifact_publisher.dart#L383-L435), [artifact_publisher_test.dart](test/artifact_publisher_test.dart#L252-L313)

## Where to Go Next

The registry you just studied is the entry point for every artifact the MinIO hook uploads. To see how a registered hook actually structures the object key and enriches S3 metadata, continue to [Reason-First Object Key Structuring and Folder Normalization](9-reason-first-object-key-structuring-and-folder-normalization) and [HTTP Header and S3 Metadata Sanitization](10-http-header-and-s3-metadata-sanitization). For the mechanics of registering the MinIO hook in a real app, return to the task-oriented [Publishing Build and Failure Artifacts with Upload Hooks](4-publishing-build-and-failure-artifacts-with-upload-hooks). To understand why the registry lives in the core package while the hook lives in this companion, see [Companion Package Architecture and Dependency Isolation](6-companion-package-architecture-and-dependency-isolation); for the deprecated alias's compatibility contract, see [Backward Compatibility and API Migration](17-backward-compatibility-and-api-migration).