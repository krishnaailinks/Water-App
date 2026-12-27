import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/core/theme/app_theme.dart';
import 'package:maruti_water/data/repositories/supabase_product_repository.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/models/product.dart';
import 'package:maruti_water/domain/models/product_draft.dart';
import 'package:maruti_water/features/owner/labels/domain/product_label_tracker.dart';
import 'package:maruti_water/features/owner/products/application/product_detail_controller.dart';
import 'package:maruti_water/features/owner/products/presentation/product_detail_screen.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// The offline test exercises the real detail widget without realtime sockets.
class _Detail extends ProductDetailController {
  _Detail(this.product);
  final Product product;

  @override
  Future<ProductDetail> build(String productId) async =>
      ProductDetail(product: product, images: const [], scanCount: 0);
}

Future<void> _show(WidgetTester tester, Product product) async {
  await tester.pumpWidget(ProviderScope(
    key: UniqueKey(),
    overrides: [
      productDetailControllerProvider(product.id)
          .overrideWith(() => _Detail(product)),
    ],
    child: MaterialApp(
      theme: AppTheme.light,
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ProductDetailScreen(productId: product.id),
    ),
  ));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(find.text('Specifications'), 240,
      scrollable: find.byType(Scrollable).first);
  await tester.pumpAndSettle();
  expect(find.text('Specifications'), findsOneWidget);
  expect(find.textContaining('_label_tracker'), findsNothing);
  expect(find.textContaining('last_sequence'), findsNothing);
}

void main() {
  testWidgets('Dispensing nozzle shows capacity without internal labels',
      (tester) async {
    final nozzle = Product.fromJson({
      'id': 'nozzle',
      'product_code': 'NOZ-001',
      'name': 'Dispensing nozzle',
      'category': 'accessory',
      'capacity': '¼ inch',
      'created_at': '2026-12-26T10:00:00Z',
      'updated_at': '2026-12-26T10:00:00Z',
      'specifications': {
        '_label_tracker': {'last_sequence': 6, 'total_capacity': 6}
      },
    });
    expect(nozzle.rawLabelTracker?['last_sequence'], 6);
    await _show(tester, nozzle);
    expect(find.text('¼ inch'), findsOneWidget);
    expect(find.text('No specifications recorded.'), findsNothing);
  });

  testWidgets('only public specifications appear after creation and restocking',
      (tester) async {
    // Supabase starts a JSON isolate, so finish its lifecycle outside fake time.
    final (created, stocked) = (await tester.runAsync(_createAndRestock))!;
    expect(created.rawLabelTracker?['total_capacity'], 3);
    await _show(tester, created);
    expect(find.text('No specifications recorded.'), findsOneWidget);
    await _show(tester, stocked);
    expect(find.text('Flow'), findsOneWidget);
    expect(find.text('50 L/h'), findsOneWidget);
    expect(find.text('No specifications recorded.'), findsNothing);
    expect(ProductLabelTracker.fromProduct(stocked).nextSequenceNumber, 6);
  });
}

Future<(Product, Product)> _createAndRestock() async {
  final requests = <http.Request>[];
  final api = SupabaseClient('https://products.invalid', 'test-key',
      httpClient: MockClient((request) async {
    requests.add(request);
    final data = jsonDecode(request.body) as Map<String, dynamic>;
    final stock = request.method == 'POST' ? 3 : 5;
    final specs = data['specifications'] as Map;
    // Simulate the server returning its current label sequence, which
    // may have advanced since the owner opened the product.
    return http.Response(
        jsonEncode({
          ...data,
          'id': 'filter',
          'product_code': 'FILTER-001',
          'created_at': '2026-12-26T10:00:00Z',
          'updated_at': '2026-12-26T10:00:00Z',
          'stock_quantity': stock,
          'specifications': {
            ...specs,
            '_label_tracker': {'last_sequence': stock, 'total_capacity': stock}
          },
        }),
        200,
        request: request,
        headers: {'content-type': 'application/json'});
  }));
  try {
    final repository = SupabaseProductRepository(api);
    final created = (await repository.create(const ProductDraft(
      name: 'Filter',
      category: ProductCategory.sparePart,
      customerPrice: '420',
      retailPrice: '310',
      wholesalePrice: '260',
      stockQuantity: '3',
    )))
        .valueOrNull!;
    final edited = ProductDraft.fromProduct(created, [], const [
      SpecificationEntry(id: 'flow', key: 'Flow', value: '50 L/h'),
    ]);
    final stocked = (await repository.update(edited)).valueOrNull!;
    expect(requests.map((r) => '${r.method} ${r.url.path}'),
        ['POST /rest/v1/products', 'PATCH /rest/v1/products']);
    expect(requests.last.url.queryParameters['id'], 'eq.filter');
    final submitted = jsonDecode(requests.last.body)['specifications'];
    expect(submitted['Flow'], '50 L/h');
    expect(submitted['_label_tracker'], created.rawLabelTracker);
    expect(stocked.stockQuantity, 5);
    return (created, stocked);
  } finally {
    await api.dispose();
  }
}
