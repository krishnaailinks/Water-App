import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums/product_category.dart';

part 'product.freezed.dart';
part 'product.g.dart';

/// A catalogue product exactly as the owner sees it.
///
/// Owner queries include both trade prices and the optional customer price.
/// The shared catalogue only receives the effective customer amount.
@freezed
class Product with _$Product {
  /// Creates a product.
  const factory Product({
    required String id,
    required String productCode,
    required String name,
    required ProductCategory category,
    @Default(0.0) double wholesalePrice,
    @Default(0.0) double retailPrice,
    @Default(true) bool inStock,
    @Default(true) bool isActive,
    required DateTime createdAt,
    required DateTime updatedAt,
    @Default(<String, dynamic>{}) Map<String, dynamic> specifications,
    String? modelNumber,
    String? description,
    String? capacity,
    double? mrp,
    double? customerPrice,
    int? warrantyMonths,
    int? stockQuantity,
    String? createdBy,
  }) = _Product;

  const Product._();

  /// Reads a products row.
  factory Product.fromJson(Map<String, dynamic> json) =>
      _$ProductFromJson(json);

  /// The same fallback used by the public catalogue view.
  double? get cataloguePrice => customerPrice ?? ((mrp ?? 0) > 0 ? mrp : null);

  /// Available stock count (defaults to 0 if out of stock).
  int get availableStock => stockQuantity ?? (inStock ? 1 : 0);

  /// Absolute margin a dealer makes on one unit.
  double get dealerMargin => retailPrice - wholesalePrice;

  /// Margins as a percentage of the retail price, or null when retail is zero.
  double? get dealerMarginPercent =>
      retailPrice <= 0 ? null : (dealerMargin / retailPrice) * 100;

  /// Retrieves the persisted or default label sequence tracker for this product.
  Map<String, dynamic>? get rawLabelTracker {
    final raw = specifications['_label_tracker'];
    return raw is Map<String, dynamic> ? raw : null;
  }
}

