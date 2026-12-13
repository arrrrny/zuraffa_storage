import 'package:zorphy_annotation/zorphy_annotation.dart';

part 'product.zorphy.dart';

/// A test-only entity exercising the generic store adapter: the fixture the
/// shared conformance suite builds entities, patches and filters from.
@ZorphyEntity(principalKey: #id)
abstract class $Product {
  String get id;

  String get name;

  double get price;
}
