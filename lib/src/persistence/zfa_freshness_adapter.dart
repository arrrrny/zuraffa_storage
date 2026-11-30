/// The freshness-aware persistence seam the v8 backends share
/// (v8, STO-V8-000).
///
/// [ZfaPersistenceAdapter] (from `package:zuraffa`) is the reflection-free
/// hydration contract: `persist` / `load` / `loadAll` / `remove` / `clear`,
/// keyed by entity [Type] and principal id. This base adds the one thing the
/// freshness layer needs beyond it — a way to read a **retained-but-possibly-
/// stale** record ([readRaw] / [readAllRaw]) — so a stale-while-revalidate
/// serve can see a value that [load] already treats as a miss because it is
/// past its TTL but still within its retention horizon.
///
/// Both the in-memory and local-file backends extend this base; the
/// `persistEntity` / `hydrate` convenience methods come from the upstream
/// [ZfaPersistenceAdapter] and are inherited unchanged.
library;

import 'package:zuraffa/zuraffa.dart';

import 'stored_document.dart';

/// A [ZfaPersistenceAdapter] that also exposes retained-but-stale records.
abstract class ZfaFreshnessAdapter extends ZfaPersistenceAdapter {
  /// The retained record for [id] of [entityType], ignoring its freshness TTL
  /// but respecting retention — or `null` when nothing is retained (absent, or
  /// purged past retention).
  StoredDocument? readRaw(Type entityType, String id);

  /// Every retained record for [entityType], ignoring freshness TTL but
  /// respecting retention.
  Iterable<StoredDocument> readAllRaw(Type entityType);
}
