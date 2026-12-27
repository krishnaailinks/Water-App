import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maruti_water/core/errors/app_failure.dart';
import 'package:maruti_water/core/errors/result.dart';
import 'package:maruti_water/core/theme/app_theme.dart';
import 'package:maruti_water/core/utils/formatters.dart';
import 'package:maruti_water/core/widgets/app_text_field.dart';
import 'package:maruti_water/data/repositories/supabase_product_image_repository.dart';
import 'package:maruti_water/data/repositories/supabase_product_repository.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/models/dealer_activity.dart';
import 'package:maruti_water/domain/models/product.dart';
import 'package:maruti_water/domain/models/product_draft.dart';
import 'package:maruti_water/domain/models/product_image.dart';
import 'package:maruti_water/domain/repositories/product_image_repository.dart';
import 'package:maruti_water/domain/repositories/product_repository.dart';
import 'package:maruti_water/features/owner/dashboard/application/dashboard_controller.dart';
import 'package:maruti_water/features/owner/dashboard/presentation/dashboard_screen.dart';
import 'package:maruti_water/features/owner/products/application/product_form_controller.dart';
import 'package:maruti_water/features/owner/products/application/product_list_controller.dart';
import 'package:maruti_water/features/owner/products/presentation/product_form_screen.dart';
import 'package:maruti_water/features/owner/products/presentation/widgets/product_filter_sheet.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';

final _product = Product(
  id: 'filter',
  name: 'Sediment filter',
  productCode: 'SF-100',
  category: ProductCategory.sparePart,
  wholesalePrice: 100,
  retailPrice: 200,
  customerPrice: 300,
  mrp: 400,
  stockQuantity: 1,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

class _Products extends Fake implements ProductRepository {
  final edits = <ProductDraft>[];
  final creates = <ProductDraft>[];

  @override
  Future<Result<Product>> create(ProductDraft draft) async {
    creates.add(draft);
    return Success(_product.copyWith(
      category: draft.category!,
      customerPrice: draft.customerValue,
      mrp: draft.mrpValue,
    ));
  }

  @override
  Future<Result<Product>> fetchById(String id) async => Success(_product);

  @override
  Future<Result<Product>> update(ProductDraft draft, {int? expectedStock}) async {
    edits.add(draft);
    return Success(_product.copyWith(customerPrice: draft.customerValue));
  }
}

class _Images extends Fake implements ProductImageRepository {
  @override
  Future<Result<List<ProductImage>>> fetchForProduct(String id) async =>
      const Success([]);
}

class _FailOnReload extends ProductListController {
  int loads = 0;
  @override
  Future<ProductListState> build() async {
    if (++loads > 1) throw const NetworkFailure();
    return ProductListState(products: [_product], hasMore: false);
  }
}

Widget _app(Widget home, {List<Override> overrides = const []}) =>
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home,
      ),
    );

Finder _input(String label) => find.descendant(
      of: find.byWidgetPredicate(
          (widget) => widget is AppTextField && widget.label == label),
      matching: find.byType(TextFormField),
    );

Future<void> _tap(WidgetTester tester, String text) async {
  final target = find.text(text);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  test('only complete database-sized amounts can be previewed or saved', () {
    for (final invalid in [
      '1,500.75',
      '1.239',
      '3e2',
      'NaN',
      'Infinity',
      '9' * 400
    ]) {
      final draft = ProductDraft(
        wholesalePrice: invalid,
        retailPrice: invalid,
        customerPrice: invalid,
        mrp: invalid,
      );
      expect(draft.wholesaleValue, isNull);
      expect(draft.retailValue, isNull);
      expect(draft.customerValue, isNull);
      expect(draft.mrpValue, isNull);
      expect(draft.dealerMargin, isNull);
    }
    expect(const ProductDraft(customerPrice: '99999999.99').customerValue,
        99999999.99);
  });

  testWidgets(
      'the new product form accepts spare parts and never truncates a pasted price',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final products = _Products();
    await tester.pumpWidget(_app(const ProductFormScreen(), overrides: [
      productRepositoryProvider.overrideWithValue(products),
    ]));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
        tester.element(find.byType(ProductFormScreen)));
    final provider = productFormControllerProvider(null);
    await tester.enterText(_input('Product name'), 'Sediment filter');
    await _tap(tester, 'Spare part');
    expect(container.read(provider).requireValue.category,
        ProductCategory.sparePart);
    for (final price in ['1,500.75', '10.999']) {
      await tester.enterText(_input('Customer price'), price);
      await tester.pump();
      final draft = container.read(provider).requireValue;
      expect(draft.customerPrice, price);
      expect(draft.customerValue, isNull);
      expect(
          container.read(provider.notifier).priceValidation.isValid, isFalse);
    }
    await tester.enterText(_input('Customer price'), '1500.75');
    await tester.enterText(_input('Wholesaler price'), '100');
    await tester.enterText(_input('Retailer price'), '9' * 400);
    await tester.pump();
    expect(container.read(provider).requireValue.dealerMargin, isNull);
    await tester.enterText(_input('Retailer price'), '200');
    await tester.pump();
    expect(container.read(provider.notifier).priceValidation.isValid, isTrue);
    expect(container.read(provider).requireValue.customerValue, 1500.75);
    await _tap(tester, 'Save');
    expect(products.creates.single.category, ProductCategory.sparePart);
    expect(products.creates.single.customerValue, 1500.75);
    expect(find.text('Product created'), findsOneWidget);
  });

  testWidgets('spare parts can be filtered independently of accessories',
      (tester) async {
    await tester.pumpWidget(_app(const Scaffold(body: ProductFilterSheet())));
    await tester.pumpAndSettle();
    await _tap(tester, 'Spare part');
    final container = ProviderScope.containerOf(
        tester.element(find.byType(ProductFilterSheet)));
    expect(container.read(productQueryControllerProvider).category,
        ProductCategory.sparePart);
  });

  testWidgets(
      'saved price closes the edit screen even when the list refresh fails',
      (tester) async {
    final products = _Products();
    final list = _FailOnReload();
    await tester.pumpWidget(_app(
      Consumer(builder: (context, ref, _) {
        final state = ref.watch(productListControllerProvider);
        return Scaffold(
            body: TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ProductFormScreen(productId: _product.id),
          )),
          child: Text(state.hasError ? 'Offline' : 'Edit filter'),
        ));
      }),
      overrides: [
        productRepositoryProvider.overrideWithValue(products),
        productImageRepositoryProvider.overrideWithValue(_Images()),
        productListControllerProvider.overrideWith(() => list),
      ],
    ));
    await tester.pumpAndSettle();
    await _tap(tester, 'Edit filter');
    await tester.enterText(_input('Customer price'), '335.50');
    await tester.pumpAndSettle();
    await _tap(tester, 'Save');
    expect(products.edits.single.customerValue, 335.50);
    expect(list.loads, 2);
    expect(find.byType(ProductFormScreen), findsNothing);
    expect(find.text('Offline'), findsOneWidget);
  });

  testWidgets('dashboard shows catalogue prices and the missing price fallback',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(768, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_app(const DashboardScreen(), overrides: [
      recentProductsCardProvider.overrideWith((_) async => [
            _product,
            _product.copyWith(id: 'b', customerPrice: null),
            _product.copyWith(id: 'c', customerPrice: null, mrp: null),
          ]),
      productCountsCardProvider.overrideWith((_) async =>
          const ProductCounts(total: 3, outOfStock: 0, inactive: 0)),
      dealerCountsCardProvider.overrideWith((_) async => DealerCounts.zero),
      topScannedCardProvider.overrideWith((_) async => []),
      dealerActivityCardProvider.overrideWith((_) async => []),
    ]));
    await tester.pumpAndSettle();
    expect(find.text(AppFormat.rupees(300)), findsOneWidget);
    expect(find.text(AppFormat.rupees(400)), findsOneWidget);
    expect(find.text('Ask for price'), findsOneWidget);
    expect(find.text(AppFormat.rupees(200)), findsNothing);
    expect(find.text(AppFormat.rupees(100)), findsNothing);
  });
}
