/// Seller-scoped identity helpers (v8, STO-V8-000).
library;

/// Builds the composite, seller-scoped principal key `"<sellerId>/<localId>"`.
///
/// A seller-scoped document (a `Listing`, a `PriceSnapshot`) uses this as its
/// principal id so two sellers that pick the same [localId] never collide, and
/// a seller-scoped query (`<Entity>Fields.sellerId.equals(seller)`) can never
/// read another seller's document.
String sellerKey(String sellerId, String localId) => '$sellerId/$localId';
