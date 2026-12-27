import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maruti_water/core/errors/app_failure.dart';
import 'package:maruti_water/core/errors/result.dart';
import 'package:maruti_water/data/repositories/supabase_product_image_repository.dart';
import 'package:maruti_water/data/repositories/supabase_product_repository.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/models/product.dart';
import 'package:maruti_water/domain/models/product_draft.dart';
import 'package:maruti_water/domain/models/product_image.dart';
import 'package:maruti_water/domain/repositories/product_image_repository.dart';
import 'package:maruti_water/domain/repositories/product_repository.dart';
import 'package:maruti_water/features/owner/products/application/product_form_controller.dart';

const _id = 'product-1';
const _issuedCode = 'MWS-COM-001013-Q';

final _stored = Product(
  id: _id,
  productCode: _issuedCode,
  name: 'Commercial RO',
  category: ProductCategory.commercial,
  wholesalePrice: 4500,
  retailPrice: 5200,
  customerPrice: 6300,
  mrp: 7000,
  stockQuantity: 3,
  specifications: const {
    'Flow': '50 L/h',
    '_label_tracker': {
      'last_sequence': 3,
      'total_capacity': 3,
      'total_generated': 3,
    }
  },
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

class _Products extends Fake implements ProductRepository {
  final creates = <ProductDraft>[];
  final updates = <ProductDraft>[];
  bool rejectWrite = false;
  Product existing = _stored;

  @override
  Future<Result<Product>> fetchById(String productId) async {
    expect(productId, _id);
    return Success(existing);
  }

  @override
  Future<Result<Product>> create(ProductDraft draft) async {
    creates.add(draft);
    return _result(draft);
  }

  @override
  Future<Result<Product>> update(ProductDraft draft, {int? expectedStock}) async {
    updates.add(draft);
    expect(draft.id, _id);
    return _result(draft);
  }

  Result<Product> _result(ProductDraft draft) {
    if (rejectWrite) return const ResultFailure(NetworkFailure());
    return Success(existing.copyWith(
      productCode: draft.customCode.trim().isEmpty
          ? _issuedCode
          : draft.customCode.trim().toUpperCase(),
      name: draft.name,
      category: draft.category!,
      specifications: draft.specificationsMap,
      wholesalePrice: draft.wholesaleValue!,
      retailPrice: draft.retailValue!,
      customerPrice: draft.customerValue,
      mrp: draft.mrpValue,
      stockQuantity: draft.stockQuantityValue,
    ));
  }
}

typedef _Photo = ({String storagePath, bool isPrimary, bool isTemporary});

class _Photos extends Fake implements ProductImageRepository {
  final commits = <List<_Photo>>[];
  final discarded = <String>[];
  final uploads = <String>[];
  int existingCount = 1;
  bool rejectFetch = false;
  bool rejectUpload = false;
  bool rejectCommit = false;
  Completer<Result<String>>? pending;

  @override
  Future<Result<List<ProductImage>>> fetchForProduct(String productId) async {
    expect(productId, _id);
    if (rejectFetch) return const ResultFailure(NetworkFailure());
    return Success(List.generate(
        existingCount,
        (i) => ProductImage(
              id: 'tile-$i',
              productId: _id,
              isPrimary: i == 0,
              sortOrder: i,
              storagePath: 'products/$_id/$i.jpg',
            )));
  }

  @override
  Future<Result<String>> uploadTemporary(
    File file, {
    required String sessionId,
    void Function(double progress)? onProgress,
  }) async {
    expect(sessionId, isNotEmpty);
    uploads.add(file.path);
    onProgress?.call(1);
    if (pending != null) return pending!.future;
    if (rejectUpload) return const ResultFailure(NetworkFailure());
    return Success('tmp/$sessionId/${uploads.length}.jpg');
  }

  @override
  Future<Result<void>> commitDraftImages(
      String productId, List<_Photo> images) async {
    expect(productId, _id);
    commits.add(List.of(images));
    if (rejectCommit) return const ResultFailure(ServerFailure());
    return const Success(null);
  }

  @override
  Future<Result<void>> discardTemporary(List<String> storagePaths) async {
    discarded.addAll(storagePaths);
    return const Success(null);
  }
}

void main() {
  late _Products products;
  late _Photos photos;
  late ProviderContainer container;
  late ProductFormControllerProvider provider;
  late ProductFormController controller;
  ProductDraft draft() => container.read(provider).requireValue;

  setUp(() {
    products = _Products();
    photos = _Photos();
    container = ProviderContainer(overrides: [
      productRepositoryProvider.overrideWithValue(products),
      productImageRepositoryProvider.overrideWithValue(photos),
    ]);
    addTearDown(container.dispose);
  });

  Future<void> open({bool editing = false}) async {
    provider = productFormControllerProvider(editing ? _id : null);
    container.listen(provider, (_, __) {});
    await container.read(provider.future);
    controller = container.read(provider.notifier);
  }

  void fill() {
    controller
      ..setName('Domestic RO')
      ..setCategory(ProductCategory.domestic)
      ..setWholesalePrice('4000')
      ..setRetailPrice('5000')
      ..setCustomerPrice('6100')
      ..setStockQuantity('3');
  }

  test(
      'blank code allows automatic barcode and uses the returned product identity',
      () async {
    await open();
    expect(controller.canSubmit, isFalse);
    fill();
    expect(controller.canSubmit, isTrue);
    final result = await controller.save();
    expect(result.failure, isNull);
    expect(products.creates.single.customCode, isEmpty);
    expect(products.creates.single.isManualCode, isFalse);
    expect(products.creates.single.extraMetadata,
        isNot(contains('_label_tracker')));
    expect(draft().id, _id);
    expect(draft().productCode, _issuedCode);
    expect(draft().customCode, _issuedCode);
    expect(draft().generateStockSerials(), [
      '$_issuedCode-001',
      '$_issuedCode-002',
      '$_issuedCode-003',
    ]);
    expect(photos.commits, isEmpty);
    expect(controller.isDirty, isFalse);
  });

  test('invalid barcode, stock, prices, name and missing category cannot write',
      () async {
    await open();
    controller
      ..setName('RO')
      ..setRetailPrice('500')
      ..setWholesalePrice('400')
      ..setCustomerPrice('600');
    expect(controller.canSubmit, isFalse);
    fill();
    controller.setName('  ');
    expect(controller.canSubmit, isFalse);
    fill();
    for (final quantity in ['', 'one', '-1', '1.5', '2147483648']) {
      controller.setStockQuantity(quantity);
      expect(controller.canSubmit, isFalse, reason: quantity);
    }
    controller.setStockQuantity('0');
    expect(controller.canSubmit, isTrue);
    controller.setCustomCode('X?');
    expect((await controller.save()).failure, isNotNull);
    controller.setCustomCode('X-01');
    controller.setCustomerPrice('');
    expect(controller.canSubmit, isFalse);
    controller.setMrp('7100');
    expect(controller.canSubmit, isTrue);
    controller.setRetailPrice('1200');
    expect((await controller.save()).failure, isNotNull);
    expect(products.creates, isEmpty);
    expect(photos.commits, isEmpty);
    controller.setRetailPrice('5100');
    expect((await controller.save()).failure, isNull);
    expect(products.creates.single.isManualCode, isTrue);
    expect(draft().productCode, 'X-01');
  });

  test('failed create preserves draft and photos for retry', () async {
    await open();
    fill();
    await controller.addImage(File('picked.jpg'));
    final before = draft();
    products.rejectWrite = true;
    final result = await controller.save();
    expect(result.failure, isA<NetworkFailure>());
    expect(result.product, isNull);
    expect(draft(), before);
    expect(photos.commits, isEmpty);
    products.rejectWrite = false;
    expect((await controller.save()).failure, isNull);
    expect(photos.uploads, ['picked.jpg']);
    expect(photos.commits.single.single.storagePath,
        before.images.single.storagePath);
    expect(controller.isDirty, isFalse);
  });

  test(
      'failed gallery commit retries the same product and upload without a duplicate insert',
      () async {
    await open();
    fill();
    await controller.addImage(File('front.jpg'));
    photos.rejectCommit = true;
    final first = await controller.save();
    expect(first.product?.id, _id);
    expect(first.failure, isA<ServerFailure>());
    expect(draft().id, _id);
    expect(draft().customCode, _issuedCode);
    expect(controller.canSubmit, isTrue);
    expect(controller.isDirty, isTrue);
    expect(draft().images.single.isTemporary, isTrue);
    expect(photos.discarded, isEmpty);
    photos.rejectCommit = false;
    expect((await controller.save()).failure, isNull);
    expect(products.creates, hasLength(1));
    expect(products.updates.single.id, _id);
    expect(photos.uploads, ['front.jpg']);
    expect(photos.commits, hasLength(2));
    expect(photos.commits.last, photos.commits.first);
    expect(photos.commits.last.single.isPrimary, isTrue);
    expect(draft().images.single.isTemporary, isFalse);
    expect(controller.isDirty, isFalse);
    await controller.discardUploads();
    expect(photos.discarded, isEmpty);
  });

  test('failed photo upload blocks save, retry uses the same file and tile',
      () async {
    await open();
    fill();
    photos.rejectUpload = true;
    await controller.addImage(File('defective.jpg'));
    final image = draft().images.single;
    expect(image.failureMessage, isNotNull);
    expect(controller.canSubmit, isFalse);
    expect((await controller.save()).failure, isNotNull);
    expect(products.creates, isEmpty);
    photos.rejectUpload = false;
    await controller.retryImage(image.id);
    expect(draft().images.single.id, image.id);
    expect(draft().images.single.failureMessage, isNull);
    expect(photos.uploads, ['defective.jpg', 'defective.jpg']);
    expect(controller.canSubmit, isTrue);
  });

  test(
      'failed photo list load blocks editing instead of replacing a gallery with an empty list',
      () async {
    photos.rejectFetch = true;
    await expectLater(open(editing: true), throwsA(isA<NetworkFailure>()));
    expect(photos.commits, isEmpty);
    expect(products.updates, isEmpty);
    photos.rejectFetch = false;
    container.invalidate(provider);
    await container.read(provider.future);
    expect(draft().images.single.storagePath, 'products/$_id/0.jpg');
  });

  test(
      'existing product can update without rewriting unchanged photos or legacy codes',
      () async {
    products.existing = _stored.copyWith(productCode: 'Legacy code');
    await open(editing: true);
    expect(controller.isDirty, isFalse);
    expect(controller.canSubmit, isTrue);
    controller.setCustomCode('');
    expect(controller.canSubmit, isFalse);
    controller.setCustomCode('Legacy code');
    controller.setName('RO 50');
    expect((await controller.save()).failure, isNull);
    expect(products.updates.single.name, 'RO 50');
    expect(products.updates.single.specificationsMap['Flow'], '50 L/h');
    expect(products.updates.single.customerValue, 6300);
    expect(photos.commits, isEmpty);
    expect(products.creates, isEmpty);
  });

  test(
      'replace at the six-photo limit preserves both order and primary selection',
      () async {
    photos.existingCount = maxProductImages;
    await open(editing: true);
    await controller.addImage(File('seventh.jpg'));
    expect(photos.uploads, isEmpty);
    expect(await controller.replaceImage('tile-0', File('new.jpg')), isTrue);
    expect(draft().images, hasLength(maxProductImages));
    expect(draft().images.first.id, 'tile-0');
    expect(draft().images.first.isPrimary, isTrue);
    expect(draft().images.first.localPath, 'new.jpg');
    expect(photos.discarded, isEmpty);
    expect((await controller.save()).failure, isNull);
    final gallery = photos.commits.single;
    expect(gallery.where((p) => p.isPrimary), hasLength(1));
    expect(gallery.first.storagePath, startsWith('tmp/'));
    expect(gallery.first.isTemporary, isTrue);
    for (var i = 1; i < maxProductImages; i++) {
      expect(gallery[i].storagePath, 'products/$_id/$i.jpg');
      expect(gallery[i].isTemporary, isFalse);
    }
  });

  test(
      'failed replacement preserves original and a later replacement cleans only temporary files',
      () async {
    await open(editing: true);
    final original = draft().images.single;
    photos.rejectUpload = true;
    expect(
        await controller.replaceImage(original.id, File('bad.jpg')), isFalse);
    expect(draft().images.single, original);
    expect(controller.isDirty, isFalse);
    photos.rejectUpload = false;
    expect(
        await controller.replaceImage(original.id, File('first.jpg')), isTrue);
    final first = draft().images.single;
    expect(
        await controller.replaceImage(original.id, File('second.jpg')), isTrue);
    expect(photos.discarded, [first.storagePath]);
    await controller.discardUploads();
    expect(photos.discarded,
        [first.storagePath, draft().images.single.storagePath]);
    expect(photos.discarded, isNot(contains(original.storagePath)));
  });

  test('a removed tile cannot reappear after its pending replacement completes',
      () async {
    photos.existingCount = 2;
    await open(editing: true);
    final upload = photos.pending = Completer<Result<String>>();
    final replacement = controller.replaceImage('tile-0', File('delayed.jpg'));
    expect(controller.canSubmit, isFalse);
    expect(draft().images.first.storagePath, 'products/$_id/0.jpg');
    expect(
        await controller.replaceImage('tile-0', File('second.jpg')), isFalse);
    await controller.removeImage('tile-0');
    upload.complete(const Success('tmp/delayed.jpg'));
    expect(await replacement, isFalse);
    expect(photos.discarded, ['tmp/delayed.jpg']);
    expect(draft().images.single.id, 'tile-1');
    expect(draft().images.single.isPrimary, isTrue);
  });

  test('editing specifications cannot overwrite reserved label metadata',
      () async {
    await open(editing: true);
    expect(draft().specifications.single.key, 'Flow');
    controller.addSpecification();
    controller.updateSpecification(draft().specifications.last.id,
        key: '  _label_tracker ', value: 'invalid tracker');
    final saved = await controller.save();
    expect(saved.failure, isNull);
    expect(saved.product!.specifications, _stored.specifications);
    expect(draft().specifications.single.key, 'Flow');
  });

  test('stock capacity grows only once when image commit needs a retry',
      () async {
    await open(editing: true);
    controller.setStockQuantity('5');
    await controller.addImage(File('new.jpg'));
    photos.rejectCommit = true;
    expect((await controller.save()).failure, isA<ServerFailure>());
    photos.rejectCommit = false;
    expect((await controller.save()).failure, isNull);
    expect(products.updates, hasLength(2));
    for (final saved in products.updates) {
      final tracker = saved.extraMetadata['_label_tracker'] as Map;
      expect(tracker['last_sequence'], 3);
      expect(tracker['total_capacity'], 5);
    }
  });
}
