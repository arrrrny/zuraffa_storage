/// A retained record as the freshness layer sees it (v8, STO-V8-000).
///
/// A [StoredDocument] is the raw wire map a backend still holds for an id,
/// paired with the [storedAt] instant the injected clock recorded when it was
/// written. It is what [ZfaFreshnessAdapter.readRaw] returns and what
/// [classifyFreshness] classifies: a record can be retained (within its
/// retention horizon) yet stale (past its freshness TTL), which is exactly the
/// state a stale-while-revalidate serve needs.
library;

/// One retained document plus the instant it was stored.
class StoredDocument {
  /// Creates a stored-document view over [wire] written at [storedAt].
  const StoredDocument({
    required this.id,
    required this.wire,
    required this.storedAt,
  });

  /// The principal id the record is stored under.
  final String id;

  /// The raw entity wire map.
  final Map<String, Object?> wire;

  /// When the record was written, per the injected clock.
  final DateTime storedAt;
}
