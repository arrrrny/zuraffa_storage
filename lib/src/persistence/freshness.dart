/// Freshness classification for retained documents (v8, STO-V8-000).
library;

import 'stored_document.dart';

/// How fresh a retained document is relative to its TTL.
enum Freshness {
  /// The document is within its TTL (or has no TTL) — a fresh hit.
  fresh,

  /// The document is past its TTL but still retained — a stale serve.
  stale,

  /// No document is retained (absent, or purged past retention).
  missing,
}

/// Classifies [doc] against [ttl] at [now].
///
/// - a `null` [doc] (absent or purged) is [Freshness.missing];
/// - a `null` [ttl] means the document never expires -> [Freshness.fresh];
/// - otherwise the document is [Freshness.fresh] while
///   `now - storedAt <= ttl` and [Freshness.stale] once it is older.
///
/// A clock that moves backwards (a `storedAt` in the future relative to [now])
/// is treated as fresh: age is clamped at zero.
Freshness classifyFreshness({
  required StoredDocument? doc,
  required Duration? ttl,
  required DateTime now,
}) {
  if (doc == null) return Freshness.missing;
  if (ttl == null) return Freshness.fresh;
  final age = now.difference(doc.storedAt);
  if (age <= Duration.zero) return Freshness.fresh;
  return age <= ttl ? Freshness.fresh : Freshness.stale;
}
