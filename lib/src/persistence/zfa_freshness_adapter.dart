/// The wire-level persistence seam the v8 backends share
/// (v8, STO-V8-000).
///
/// v8 removed `ZfaPersistenceAdapter` from the framework: the durable
/// boundary is now the typed `ZfaStoreAdapter<T>` from `package:zuraffa_core`.
/// This package keeps a lower-level seam beneath it: a backend that stores and
/// reads raw entity wire maps, keyed by entity [Type] and principal id, plus
/// the one thing the freshness layer needs beyond a plain store — a way to
/// read a **retained-but-possibly-stale** record ([readRaw] / [readAllRaw]) so
/// a stale-while-revalidate serve can see a value that [load] already treats
/// as a miss because it is past its TTL but still within its retention
/// horizon.
///
/// [DurableStoreAdapter] composes a `ZfaStoreAdapter<T>` over one of these
/// backends. Both the in-memory and local-file backends implement this seam.
library;

import 'stored_document.dart';

/// A raw wire-map backend with retained-record reads.
abstract interface class ZfaFreshnessAdapter {
  /// Stores [document] for [entityType], keyed by its principal id.
  Future<void> persist(Type entityType, Map<String, Object?> document);

  /// The document for [id], or `null` past its TTL / when absent.
  Future<Map<String, Object?>?> load(Type entityType, String id);

  /// Every non-expired document of [entityType].
  Future<List<Map<String, Object?>>> loadAll(Type entityType);

  /// Removes the document for [id].
  Future<void> remove(Type entityType, String id);

  /// Removes every document of [entityType].
  Future<void> clear(Type entityType);

  /// The retained record for [id] of [entityType], ignoring its freshness TTL
  /// but respecting retention — or `null` when nothing is retained (absent, or
  /// purged past retention).
  StoredDocument? readRaw(Type entityType, String id);

  /// Every retained record for [entityType], ignoring freshness TTL but
  /// respecting retention.
  Iterable<StoredDocument> readAllRaw(Type entityType);
}
