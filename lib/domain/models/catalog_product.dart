// ignore_for_file: invalid_annotation_target

import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums/product_category.dart';
import 'product_specifications.dart';

part 'catalog_product.freezed.dart';
part 'catalog_product.g.dart';

/// Only the shared customer amount belongs in a catalogue snapshot.
/// Legacy responses used a role-dependent `price`; never deserialize it.
@freezed
class CatalogProduct with _$CatalogProduct {
  /// Creates a catalogue entry.
  const factory CatalogProduct({
    required String id,
    required String productCode,
    required String name,
    required ProductCategory category,
    @JsonKey(name: 'customer_price') @Default(0.0) double price,
    @Default(true) bool inStock,
    @Default(<String, dynamic>{}) Map<String, dynamic> specifications,
    String? modelNumber,
    String? description,
    String? capacity,
    double? mrp,
    int? warrantyMonths,
    String? primaryImagePath,
  }) = _CatalogProduct;

  const CatalogProduct._();

  /// Reads a catalog_view row.
  factory CatalogProduct.fromJson(Map<String, dynamic> json) =>
      _$CatalogProductFromJson(json);

  /// Missing legacy prices must never be quoted as a zero-rupee product.
  bool get hasCustomerPrice => price.isFinite && price > 0;

  /// Specification rows in a stable order, ready to render as a table.
  List<MapEntry<String, String>> get specificationRows =>
      visibleSpecificationRows(specifications);
}
