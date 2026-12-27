import 'dart:io';
import 'dart:math';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../core/errors/app_failure.dart';
import '../../../../core/utils/product_code.dart';
import '../../../../data/repositories/supabase_product_image_repository.dart';
import '../../../../data/repositories/supabase_product_repository.dart';
import '../../../../domain/enums/product_category.dart';
import '../../../../domain/models/price_validation.dart';
import '../../../../domain/models/product.dart';
import '../../../../domain/models/product_draft.dart';
import '../../../../domain/models/product_image.dart';
import '../../../../domain/models/product_specifications.dart';
import '../../labels/domain/product_label_tracker.dart';

part 'product_form_controller.g.dart';

/// Most photographs one product may carry.
const int maxProductImages = 6;

/// Owns the product form: its draft, its uploads, and its save.
///
/// Uploads land under a temporary storage prefix keyed by [_sessionId] and are
/// moved into place only on a successful save, so abandoning the form leaves
/// nothing behind in the bucket.
@riverpod
class ProductFormController extends _$ProductFormController {
  late final String _sessionId = _generateSessionId();
  ProductDraft _initial = const ProductDraft();

  @override
  Future<ProductDraft> build(String? productId) async {
    if (productId == null) {
      _initial = const ProductDraft();
      return _initial;
    }

    final productResult = await ref
        .read(productRepositoryProvider)
        .fetchById(productId);

    final product = productResult.fold(
      onSuccess: (value) => value,
      onFailure: (failure) => throw failure,
    );

    final imagesResult = await ref
        .read(productImageRepositoryProvider)
        .fetchForProduct(productId);

    final images = imagesResult.fold(
      onSuccess: (value) => value
          .map(
            (ProductImage image) => DraftImage(
              id: image.id,
              storagePath: image.storagePath,
              isPrimary: image.isPrimary,
            ),
          )
          .toList(),
      onFailure: (failure) => throw failure,
    );

    _initial = ProductDraft.fromProduct(
      product,
      images,
      _entriesFrom(product.specifications),
    );
    return _initial;
  }

  ProductDraft get _draft => state.value ?? const ProductDraft();

  void _update(ProductDraft draft) {
    state = AsyncValue<ProductDraft>.data(draft);
  }

  /// Whether anything has changed since the form opened.
  bool get isDirty {
    final current = state.valueOrNull;
    return current != null && current != _initial;
  }

  /// Initial stock quantity when the form was opened.
  int get initialStockQuantity =>
      _initial.stockQuantityValue ?? (_initial.inStock ? 1 : 0);

  /// The current pricing verdict, recomputed on every keystroke.
  PriceValidation get priceValidation => PriceRules.check(
    wholesale: _draft.wholesalePrice,
    retail: _draft.retailPrice,
    mrp: _draft.mrp,
    customer: _draft.customerPrice,
  );

  /// Whether the draft is complete enough to submit.
  bool get canSubmit =>
      _draft.name.trim().isNotEmpty &&
      _draft.category != null &&
      (_draft.customCode.trim().isEmpty && !_draft.isEditing ||
       _draft.customCode == _initial.productCode ||
       ProductCode.isValid(_draft.customCode)) &&
      (_draft.stockQuantityValue ?? -1) >= 0 &&
      _draft.stockQuantityValue! <= 2147483647 &&
      !_draft.images.any((i) => i.failureMessage != null || i.storagePath.isEmpty) &&
      priceValidation.isValid &&
      !_draft.hasUploadsInFlight;

  /// Toggles between automatic code generation and manual entry.
  void setIsManualCode(bool value) =>
      _update(_draft.copyWith(isManualCode: value));

  /// Sets the custom barcode / starting code for manual generation.
  void setCustomCode(String value) => _update(
    _draft.copyWith(
      customCode: value,
      isManualCode: value.trim().isNotEmpty,
    ),
  );

  /// Replaces the product name.
  void setName(String value) => _update(_draft.copyWith(name: value));

  /// Replaces the model number.
  void setModelNumber(String value) =>
      _update(_draft.copyWith(modelNumber: value));

  /// Replaces the description.
  void setDescription(String value) =>
      _update(_draft.copyWith(description: value));

  /// Replaces the capacity string.
  void setCapacity(String value) => _update(_draft.copyWith(capacity: value));

  /// Selects the category, which decides the product code prefix.
  void setCategory(ProductCategory category) =>
      _update(_draft.copyWith(category: category));

  /// Replaces the printed maximum retail price.
  void setMrp(String value) => _update(_draft.copyWith(mrp: value));

  /// A blank price uses the printed MRP for all customers.
  void setCustomerPrice(String value) =>
      _update(_draft.copyWith(customerPrice: value));

  /// Replaces the wholesale price.
  void setWholesalePrice(String value) =>
      _update(_draft.copyWith(wholesalePrice: value));

  /// Replaces the retail price.
  void setRetailPrice(String value) =>
      _update(_draft.copyWith(retailPrice: value));

  /// Sets the warranty length in months.
  void setWarrantyMonths(int months) =>
      _update(_draft.copyWith(warrantyMonths: months));

  /// Flips the in-stock flag.
  void setInStock({required bool value}) =>
      _update(_draft.copyWith(inStock: value));

  /// Sets the available stock quantity.
  void setStockQuantity(String value) =>
      _update(_draft.copyWith(stockQuantity: value));

  /// Flips the active flag.
  void setActive({required bool value}) =>
      _update(_draft.copyWith(isActive: value));

  /// Appends an empty specification row.
  void addSpecification() => _update(
    _draft.copyWith(
      specifications: <SpecificationEntry>[
        ..._draft.specifications,
        SpecificationEntry(id: _generateSessionId()),
      ],
    ),
  );

  /// Edits one specification row.
  void updateSpecification(String id, {String? key, String? value}) => _update(
    _draft.copyWith(
      specifications: _draft.specifications
          .map(
            (SpecificationEntry entry) => entry.id == id
                ? entry.copyWith(
                    key: key ?? entry.key,
                    value: value ?? entry.value,
                  )
                : entry,
          )
          .toList(),
    ),
  );

  /// Removes one specification row.
  void removeSpecification(String id) => _update(
    _draft.copyWith(
      specifications: _draft.specifications
          .where((SpecificationEntry entry) => entry.id != id)
          .toList(),
    ),
  );

  /// Compresses and uploads [file], appending it to the draft.
  ///
  /// The tile appears immediately with a progress value so the owner sees the
  /// work happening rather than a frozen sheet.
  Future<void> addImage(File file) async {
    if (_draft.images.length >= maxProductImages) {
      return;
    }

    final id = _generateSessionId();
    final placeholder = DraftImage(
      id: id,
      storagePath: '',
      isPrimary: _draft.images.isEmpty,
      isTemporary: true,
      uploadProgress: 0,
      localPath: file.path,
    );
    _update(
      _draft.copyWith(images: <DraftImage>[..._draft.images, placeholder]),
    );

    await _upload(id, file);
  }

  // Keep the old tile until its replacement finishes, even at the image limit.
  Future<bool> replaceImage(String id, File file) async {
    final old = _draft.images.where((i) => i.id == id).firstOrNull;
    if (old == null || old.isUploading) return false;
    final repository = ref.read(productImageRepositoryProvider);
    final link = ref.keepAlive();
    try {
      _replaceImage(id, (i) => i.copyWith(uploadProgress: 0, failureMessage: null));
      final result = await repository.uploadTemporary(file,
          sessionId: _sessionId, onProgress: (v) => _setImageProgress(id, min(v, .99)));
      final path = result.valueOrNull;
      if (path == null) {
        _replaceImage(id, (current) => old.copyWith(isPrimary: current.isPrimary));
        return false;
      }
      if (!_draft.images.any((i) => i.id == id)) {
        await repository.discardTemporary([path]);
        return false;
      }
      _replaceImage(id, (current) => DraftImage(id: id, storagePath: path,
          localPath: file.path, isPrimary: current.isPrimary, isTemporary: true));
      if (old.isTemporary && old.storagePath.isNotEmpty && old.storagePath != path) {
        await repository.discardTemporary([old.storagePath]);
      }
      return true;
    } finally {
      link.close();
    }
  }

  /// Retries an upload that failed, reusing the file already on the device.
  ///
  /// The picked file is still on disk, so a dropped connection costs the owner
  /// a tap rather than another trip through the camera.
  Future<void> retryImage(String id) async {
    final image = _draft.images.where((DraftImage i) => i.id == id).firstOrNull;
    if (image?.localPath == null) {
      return;
    }
    _replaceImage(
      id,
      (DraftImage current) =>
          current.copyWith(uploadProgress: 0, failureMessage: null),
    );
    await _upload(id, File(image!.localPath!));
  }

  Future<void> _upload(String id, File file) async {
    final link = ref.keepAlive();
    try {
      await _completeUpload(id, file);
    } finally {
      link.close();
    }
  }

  Future<void> _completeUpload(String id, File file) async {
    final result = await ref
        .read(productImageRepositoryProvider)
        .uploadTemporary(
          file,
          sessionId: _sessionId,
          onProgress: (double progress) => _setImageProgress(id, min(progress, .99)),
        );

    if (!_draft.images.any((i) => i.id == id)) {
      final path = result.valueOrNull;
      if (path != null) {
        await ref.read(productImageRepositoryProvider).discardTemporary([path]);
      }
      return;
    }
    result.fold(
      onSuccess: (path) => _replaceImage(
        id,
        (DraftImage image) =>
            image.copyWith(storagePath: path, uploadProgress: 1),
      ),
      // The runtime type is a diagnostic, not a message: the tile shows a
      // localised string and offers the retry.
      onFailure: (failure) => _replaceImage(
        id,
        (DraftImage image) =>
            image.copyWith(failureMessage: failure.runtimeType.toString()),
      ),
    );
  }

  /// Removes an image from the draft, deleting it if it was only temporary.
  Future<void> removeImage(String id) async {
    final image = _draft.images.where((DraftImage i) => i.id == id).firstOrNull;
    if (image == null) {
      return;
    }

    final remaining = _draft.images
        .where((DraftImage i) => i.id != id)
        .toList();

    // Losing the primary must not leave the product without one.
    if (image.isPrimary && remaining.isNotEmpty) {
      remaining[0] = remaining.first.copyWith(isPrimary: true);
    }
    _update(_draft.copyWith(images: remaining));

    if (image.isTemporary && image.storagePath.isNotEmpty) {
      await ref.read(productImageRepositoryProvider).discardTemporary(<String>[
        image.storagePath,
      ]);
    }
  }

  /// Moves an image within the ordering.
  void reorderImages(int oldIndex, int newIndex) {
    final images = <DraftImage>[..._draft.images];
    final target = newIndex > oldIndex ? newIndex - 1 : newIndex;
    images.insert(target, images.removeAt(oldIndex));
    _update(_draft.copyWith(images: images));
  }

  /// Marks one image as the catalogue thumbnail.
  void setPrimaryImage(String id) => _update(
    _draft.copyWith(
      images: _draft.images
          .map((DraftImage image) => image.copyWith(isPrimary: image.id == id))
          .toList(),
    ),
  );

  /// Saves the draft and returns the stored product.
  ///
  /// Returns a failure instead of throwing so the form can stay populated: an
  /// owner who has typed a long specification list must never lose it because
  /// the network dropped.
  Future<({Product? product, AppFailure? failure})>? _saving;
  Future<({Product? product, AppFailure? failure})> save() =>
      _saving ??= _save().whenComplete(() => _saving = null);

  Future<({Product? product, AppFailure? failure})> _save() async {
    if (!canSubmit) return (product: null, failure: const ServerFailure());
    var draft = _draft;
    final repository = ref.read(productRepositoryProvider);

    // A new tracker needs the actual server-assigned ID and product code.
    if (draft.isEditing) {
      final prevStock = _initial.stockQuantityValue ?? (_initial.inStock ? 1 : 0);
      final newStock = draft.stockQuantityValue ?? (draft.inStock ? 1 : 0);
      final extra = Map<String, dynamic>.from(draft.extraMetadata);

      if (newStock > prevStock) {
        final added = newStock - prevStock;
        final rawTracker = extra['_label_tracker'];
        ProductLabelTracker tracker;
        if (rawTracker is Map) {
          tracker = ProductLabelTracker.fromJson(
            Map<String, dynamic>.from(rawTracker),
            productId: draft.id ?? '',
            productCode: draft.isManualCode && draft.customCode.trim().isNotEmpty
                ? draft.customCode
                : (draft.productCode ?? ''),
          );
        } else {
          final mockProduct = Product(
            id: draft.id ?? '',
            productCode: draft.productCode ?? '',
            name: draft.name,
            category: draft.category ?? ProductCategory.domestic,
            wholesalePrice: draft.wholesaleValue ?? 0,
            retailPrice: draft.retailValue ?? 0,
            inStock: draft.inStock,
            isActive: draft.isActive,
            stockQuantity: prevStock,
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          );
          tracker = ProductLabelTracker.fromProduct(mockProduct);
        }
        final updatedTracker = tracker.addStockCapacity(added);
        extra['_label_tracker'] = updatedTracker.toJson();
        draft = draft.copyWith(extraMetadata: extra);
      }
    }

    final saved = draft.isEditing
        ? await repository.update(draft, expectedStock: _initial.stockQuantityValue)
        : await repository.create(draft);

    final failure = saved.failureOrNull;
    if (failure != null) {
      return (product: null, failure: failure);
    }

    final product = saved.valueOrNull!;

    // Persist the returned id before committing photos. If storage fails,
    // pressing Save again updates this same product instead of inserting twice.
    final before = _initial.images;
    _initial = ProductDraft.fromProduct(product, before, _entriesFrom(product.specifications));
    _update(_initial.copyWith(images: draft.images));
    if (before.length != draft.images.length ||
        before.indexed.any((pair) => pair.$2 != draft.images[pair.$1])) {
      final images = [...draft.images];
      if (images.isNotEmpty && !images.any((i) => i.isPrimary)) {
        images[0] = images[0].copyWith(isPrimary: true);
      }
      final commit = await ref.read(productImageRepositoryProvider).commitDraftImages(
        product.id, [for (final i in images)
          (storagePath: i.storagePath, isPrimary: i.isPrimary, isTemporary: i.isTemporary)],
      );
      if (commit.failureOrNull != null) {
        return (product: product, failure: commit.failureOrNull);
      }
      _initial = _initial.copyWith(images: [
        for (final i in images) i.copyWith(
            storagePath: i.isTemporary ? 'products/${product.id}/${i.storagePath.split('/').last}' : i.storagePath,
            isTemporary: false, localPath: null)
      ]);
      _update(_initial);
    }
    return (product: product, failure: null);
  }

  /// Deletes any upload that was never committed.
  Future<void> discardUploads() async {
    final orphans = _draft.images
        .where(
          (DraftImage image) =>
              image.isTemporary && image.storagePath.isNotEmpty,
        )
        .map((DraftImage image) => image.storagePath)
        .toList();

    if (orphans.isEmpty) {
      return;
    }
    await ref.read(productImageRepositoryProvider).discardTemporary(orphans);
  }

  void _setImageProgress(String id, double progress) => _replaceImage(
    id,
    (DraftImage image) => image.copyWith(uploadProgress: progress),
  );

  void _replaceImage(String id, DraftImage Function(DraftImage) transform) {
    final current = state.valueOrNull;
    if (current == null) {
      return;
    }
    _update(
      current.copyWith(
        images: current.images
            .map(
              (DraftImage image) => image.id == id ? transform(image) : image,
            )
            .toList(),
      ),
    );
  }

  static List<SpecificationEntry> _entriesFrom(Map<String, dynamic> map) => map
      .entries
      .where((entry) => !isSpecificationMetadata(entry.key))
      .map(
        (MapEntry<String, dynamic> entry) => SpecificationEntry(
          id: '${entry.key}-${entry.value}',
          key: entry.key,
          value: '${entry.value}',
        ),
      )
      .toList();

  static String _generateSessionId() {
    final random = Random();
    final suffix = List<String>.generate(
      8,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
    return '${DateTime.now().microsecondsSinceEpoch}-$suffix';
  }
}
