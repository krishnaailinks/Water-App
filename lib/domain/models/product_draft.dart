import 'package:freezed_annotation/freezed_annotation.dart';

import '../enums/product_category.dart';
import 'price_validation.dart';
import 'product.dart';
import 'product_specifications.dart';

part 'product_draft.freezed.dart';

/// A pending image on the product form.
///
/// While the form is open the file lives under a temporary storage prefix. It
/// is moved to its permanent path only when the product is saved, so a
/// cancelled form leaves nothing behind in the bucket.
@freezed
class DraftImage with _$DraftImage {
  /// Creates a draft image entry.
  const factory DraftImage({
    required String id,
    required String storagePath,
    required bool isPrimary,
    @Default(false) bool isTemporary,
    @Default(1.0) double uploadProgress,
    String? localPath,
    String? failureMessage,
  }) = _DraftImage;

  const DraftImage._();

  /// Whether the upload for this image is still running.
  bool get isUploading => uploadProgress < 1.0 && failureMessage == null;
}

/// One editable row of the specifications map.
///
/// Held as an ordered list rather than a map so the owner can type a key and a
/// value independently without rows jumping around as they type.
@freezed
class SpecificationEntry with _$SpecificationEntry {
  /// Creates a specification row.
  const factory SpecificationEntry({
    required String id,
    @Default('') String key,
    @Default('') String value,
  }) = _SpecificationEntry;

  const SpecificationEntry._();

  /// Whether this row carries anything worth saving.
  bool get isComplete => key.trim().isNotEmpty && value.trim().isNotEmpty;
}

/// Everything the product form holds while it is being edited.
///
/// [productCode] is present only when editing: it is issued by the database on
/// insert and is never constructed or guessed by the app.
@freezed
class ProductDraft with _$ProductDraft {
  /// Creates a draft.
  const factory ProductDraft({
    @Default('') String name,
    @Default('') String modelNumber,
    @Default('') String description,
    @Default('') String capacity,
    ProductCategory? category,
    @Default('') String mrp,
    @Default('') String customerPrice,
    @Default('') String wholesalePrice,
    @Default('') String retailPrice,
    @Default(12) int warrantyMonths,
    @Default('1') String stockQuantity,
    @Default(true) bool inStock,
    @Default(true) bool isActive,
    @Default(<SpecificationEntry>[]) List<SpecificationEntry> specifications,
    @Default(<DraftImage>[]) List<DraftImage> images,
    @Default(false) bool isManualCode,
    @Default('') String customCode,
    @Default(<String, dynamic>{}) Map<String, dynamic> extraMetadata,
    String? id,
    String? productCode,
  }) = _ProductDraft;

  const ProductDraft._();

  /// Builds a draft from an existing product and its saved images.
  factory ProductDraft.fromProduct(
    Product product,
    List<DraftImage> images,
    List<SpecificationEntry> specifications,
  ) {
    final extra = <String, dynamic>{
      for (final entry in product.specifications.entries)
        if (isSpecificationMetadata(entry.key)) entry.key: entry.value,
    };

    return ProductDraft(
      id: product.id,
      productCode: product.productCode,
      customCode: product.productCode,
      name: product.name,
      modelNumber: product.modelNumber ?? '',
      description: product.description ?? '',
      capacity: product.capacity ?? '',
      category: product.category,
      mrp: product.mrp?.toString() ?? '',
      customerPrice: product.customerPrice?.toString() ?? '',
      wholesalePrice: product.wholesalePrice.toString(),
      retailPrice: product.retailPrice.toString(),
      warrantyMonths: product.warrantyMonths ?? 12,
      stockQuantity: product.stockQuantity?.toString() ?? (product.inStock ? '1' : '0'),
      inStock: product.inStock,
      isActive: product.isActive,
      specifications: specifications,
      images: images,
      extraMetadata: extra,
    );
  }

  /// Whether this draft edits an existing product rather than creating one.
  bool get isEditing => id != null;

  /// Parsed wholesale price, or null when the field is empty or malformed.
  double? get wholesaleValue => PriceRules.parseAmount(wholesalePrice);

  /// Parsed retail price, or null when the field is empty or malformed.
  double? get retailValue => PriceRules.parseAmount(retailPrice);

  /// A blank entry uses the printed MRP in the customer catalogue.
  double? get customerValue => PriceRules.parseAmount(customerPrice);

  /// Parsed MRP, or null when the field is empty or malformed.
  double? get mrpValue => PriceRules.parseAmount(mrp);

  /// Parsed stock quantity, or null when blank.
  int? get stockQuantityValue => int.tryParse(stockQuantity.trim());

  /// Absolute per-unit dealer margin, or null while either price is unusable.
  double? get dealerMargin {
    final wholesale = wholesaleValue;
    final retail = retailValue;
    if (wholesale == null || retail == null) {
      return null;
    }
    return retail - wholesale;
  }

  /// Dealer margin as a percentage of retail, or null when it cannot be shown.
  double? get dealerMarginPercent {
    final retail = retailValue;
    final margin = dealerMargin;
    if (retail == null || margin == null || retail <= 0) {
      return null;
    }
    return (margin / retail) * 100;
  }

  /// Completed specification rows collapsed into the jsonb payload, merging internal extra metadata.
  Map<String, dynamic> get specificationsMap => <String, dynamic>{
    ...extraMetadata,
    for (final entry in specifications)
      if (entry.isComplete && !isSpecificationMetadata(entry.key))
        entry.key.trim(): entry.value.trim(),
  };

  /// Whether any image is still uploading, which blocks save.
  bool get hasUploadsInFlight => images.any((DraftImage i) => i.isUploading);

  /// Generates the list of unit serial numbers for available stock items.
  /// If [startSequence] is provided, numbers begin from [startSequence] (e.g. 11..20 for added stock).
  List<String> generateStockSerials({
    int? quantityOverride,
    int startSequence = 1,
  }) {
    final qty = quantityOverride ?? stockQuantityValue ?? (inStock ? 1 : 0);
    if (qty <= 0) return <String>[];

    final base = (isManualCode && customCode.trim().isNotEmpty)
        ? customCode.trim().toUpperCase()
        : (productCode ?? '');

    if (base.isEmpty) return <String>[];

    final padLength = 3;
    final list = <String>[];
    for (var i = 0; i < qty; i++) {
      final currentNum = (startSequence + i).toString().padLeft(padLength, '0');
      list.add('$base-$currentNum');
    }
    return list;
  }
}
