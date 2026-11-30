import 'package:zorphy_annotation/zorphy_annotation.dart';

part 'listing_document.zorphy.dart';

/// A persistent listing document (v8, STO-V8-000).
///
/// A [Listing] is seller-scoped: its principal [id] is the composite
/// `"<sellerId>/<localId>"`, so two sellers that use the same local id never
/// collide and a seller-scoped read can never observe another seller's
/// document. [sellerId] is carried as its own field so a [ZfaQuery] can scope
/// reads to one seller (`ListingFields.sellerId.equals(seller)`).
///
/// [updatedAt] is epoch milliseconds (the persistence layer's injected clock
/// is the freshness authority; the document only records when it last changed).
@ZorphyEntity(principalKey: #id)
abstract class $Listing {
  /// The seller-scoped principal key: `"<sellerId>/<localId>"`.
  String get id;

  /// The owning seller's id.
  String get sellerId;

  /// The human-readable listing title.
  String get title;

  /// When the listing last changed, in epoch milliseconds.
  int get updatedAt;
}
