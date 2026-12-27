import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/models/catalog_product.dart';
import 'package:maruti_water/features/shared/dealer/application/catalogue_controller.dart';
import 'package:maruti_water/features/shared/dealer/presentation/widgets/catalogue_category_bar.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';

CatalogProduct _item(
        String id, String name, ProductCategory category, double price,
        {bool inStock = true}) =>
    CatalogProduct(
      id: id,
      productCode: id,
      name: name,
      category: category,
      price: price,
      inStock: inStock,
    );

class _Catalogue extends CatalogueController {
  _Catalogue(this.source);
  final CatalogueSource source;

  @override
  Future<CatalogueState> build() async => CatalogueState(
        source: source,
        fetchedAt: DateTime.utc(2026),
        products: [
          _item('ACC', 'Adapter', ProductCategory.accessory, 0),
          _item('IND', 'Beta', ProductCategory.industrial, 100),
          _item('COM', 'Delta', ProductCategory.commercial, 200),
          _item('DOM3', 'Amber', ProductCategory.domestic, 50, inStock: false),
          _item('DOM2', 'Zulu', ProductCategory.domestic, 400),
          _item('SPR', 'Filter', ProductCategory.sparePart, 30),
          _item('DOM1', 'Echo', ProductCategory.domestic, 300),
        ],
      );
}

Future<ProviderContainer> _load(CatalogueSource source) async {
  final container = ProviderContainer(overrides: [
    catalogueControllerProvider.overrideWith(() => _Catalogue(source)),
  ]);
  addTearDown(container.dispose);
  await container.read(catalogueControllerProvider.future);
  return container;
}

List<String> _ids(ProviderContainer container) =>
    container.read(visibleCatalogueProvider).map((item) => item.id).toList();

void main() {
  for (final source in CatalogueSource.values) {
    test('Home order for ${source.name} keeps each category together',
        () async {
      final container = await _load(source);
      const expected = ['DOM1', 'DOM2', 'DOM3', 'COM', 'IND', 'SPR', 'ACC'];
      expect(_ids(container), expected);
      final query = container.read(catalogueQueryControllerProvider.notifier);
      query.setCategory(ProductCategory.commercial);
      expect(_ids(container), ['COM']);
      query.setCategory(ProductCategory.accessory);
      expect(_ids(container), ['SPR', 'ACC']);
      query.reset();
      expect(_ids(container), expected);
    });
  }

  test('Manual sorts span categories and can return to category order',
      () async {
    final container = await _load(CatalogueSource.live);
    final query = container.read(catalogueQueryControllerProvider.notifier);
    query.setSort(CatalogueSort.name);
    expect(
        _ids(container), ['ACC', 'IND', 'COM', 'DOM1', 'SPR', 'DOM2', 'DOM3']);
    query.setSort(CatalogueSort.priceAscending);
    expect(
        _ids(container), ['SPR', 'IND', 'COM', 'DOM1', 'DOM2', 'ACC', 'DOM3']);
    query.setSort(CatalogueSort.priceDescending);
    expect(
        _ids(container), ['DOM2', 'DOM1', 'COM', 'IND', 'SPR', 'ACC', 'DOM3']);
    query.setSort(CatalogueSort.category);
    expect(
        _ids(container), ['DOM1', 'DOM2', 'DOM3', 'COM', 'IND', 'SPR', 'ACC']);
  });

  testWidgets('Category menu and default sort follow home order',
      (tester) async {
    final container = await _load(CatalogueSource.live);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: CatalogueCategoryBar()),
      ),
    ));
    await tester.tap(find.text('Category'));
    await tester.pumpAndSettle();
    final locations = ['All Categories', 'Domestic', 'Commercial', 'Industrial']
        .map((label) => tester.getCenter(find.text(label)).dy)
        .toList();
    expect(locations, orderedEquals(locations.toList()..sort()));
    await tester.tap(find.text('All Categories'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sort'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Name (A–Z)'));
    await tester.pumpAndSettle();
    expect(_ids(container).first, 'ACC');
    await tester.tap(find.text('A–Z'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byType(PopupMenuItem<CatalogueSort>),
      matching: find.text('Category'),
    ));
    await tester.pumpAndSettle();
    expect(_ids(container).first, 'DOM1');
  });
}
