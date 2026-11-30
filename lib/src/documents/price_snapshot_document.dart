import 'package:zorphy_annotation/zorphy_annotation.dart';

part 'price_snapshot_document.zorphy.dart';

/// A short-lived price snapshot document (v8, STO-V8-000).
///
/// A [PriceSnapshot] is the kind of document a 15-minute TTL applies to: it is
/// seller-scoped by its composite principal [id] (`"<sellerId>/<localId>"`)
/// and carries [sellerId] as its own field for seller-scoped queries.
///
/// [capturedAt] is epoch milliseconds — when the price was observed. The
/// persistence layer's injected clock decides freshness against the configured
/// TTL; the document itself only records the capture instant.
@ZorphyEntity(principalKey: #id)
abstract class $PriceSnapshot {
  /// The seller-scoped principal key: `"<sellerId>/<localId>"`.
  String get id;

  /// The owning seller's id.
  String get sellerId;

  /// The observed price, in minor units (e.g. cents).
  int get priceCents;

  /// When the price was observed, in epoch milliseconds.
  int get capturedAt;
}
