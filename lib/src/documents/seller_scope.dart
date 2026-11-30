/// Seller-scoped identity helpers (v8, STO-V8-000).
library;

/// Builds the composite, seller-scoped principal key `"<sellerId>/<localId>"`.
///
/// A seller-scoped document (a `Listing`, a `PriceSnapshot`) uses this as its
/// principal id so two sellers that pick the same [localId] never collide, and
/// a seller-scoped query (`<Entity>Fields.sellerId.equals(seller)`) can never
/// read another seller's document.
///
/// Neither [sellerId] nor [localId] may contain `/`: the composite is
/// `"<sellerId>/<localId>"`, so a `/` inside either part would make two
/// distinct `(sellerId, localId)` pairs map to the same key (e.g.
/// `('a/b', 'c')` and `('a', 'b/c')` both yield `a/b/c`). The assertion
/// enforces whole-key uniqueness.
String sellerKey(String sellerId, String localId) {
  assert(
    !sellerId.contains('/') && !localId.contains('/'),
    'sellerKey parts must not contain "/": sellerId=$sellerId localId=$localId',
  );
  return '$sellerId/$localId';
}
