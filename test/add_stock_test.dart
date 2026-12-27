import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/core/errors/result.dart';
import 'package:maruti_water/core/theme/app_theme.dart';
import 'package:maruti_water/data/repositories/supabase_product_repository.dart';
import 'package:maruti_water/data/supabase/supabase_providers.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/models/paged_result.dart';
import 'package:maruti_water/domain/models/product.dart';
import 'package:maruti_water/domain/models/product_query.dart';
import 'package:maruti_water/domain/repositories/product_repository.dart';
import 'package:maruti_water/features/owner/labels/data/label_pdf_builder.dart';
import 'package:maruti_water/features/owner/products/application/add_stock.dart';
import 'package:maruti_water/features/owner/products/application/product_list_controller.dart';
import 'package:maruti_water/features/owner/products/presentation/product_list_screen.dart';
import 'package:maruti_water/features/owner/products/presentation/widgets/add_stock_dialog.dart';
import 'package:maruti_water/features/owner/products/presentation/widgets/product_created_sheet.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

final _product = Product(
  id: '22222222-2222-2222-2222-222222222222',
  productCode: 'RO-50',
  name: 'Commercial RO',
  category: ProductCategory.commercial,
  stockQuantity: 7,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

class _Products extends Fake implements ProductRepository {
  final queries = <ProductQuery>[];
  @override
  Future<Result<PagedResult<Product>>> fetchPage(ProductQuery query) async {
    queries.add(query);
    return Success(PagedResult(
        items: [_product], page: query.page, hasMore: query.page == 0));
  }
}

class _OwnerList extends ProductListController {
  int reloads = 0;
  @override
  Future<ProductListState> build() async {
    reloads++;
    return ProductListState(products: [_product], hasMore: false);
  }
}

class _Printer extends Fake implements ProductLabelOutput {
  final jobs = <LabelJobItem>[];
  @override
  Future<bool> printLabels(LabelJobItem item) async {
    jobs.add(item);
    return true;
  }
}

Widget _app(Widget home, {String locale = 'en'}) => MaterialApp(
      locale: Locale(locale),
      theme: AppTheme.light,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    );

void main() {
  test(
      'stock input matches batch and count rules, including exact older product codes',
      () {
    for (final text in ['0', '-2', '1.5', '1001', '5a', '0x10', '']) {
      expect(StockAddition.validQuantity(text), isNull);
    }
    expect(StockAddition.validQuantity('1'), 1);
    expect(StockAddition.validQuantity(' 1000 '), 1000);
    for (final code in ['-', 'A B', '?', 'A' * 65, '']) {
      expect(StockAddition.validBatch(code, 'RO'), isFalse);
    }
    expect(StockAddition.validBatch('Legacy #1', 'Legacy #1'), isTrue);
    expect(StockAddition.validBatch('Ro-23_1/7.A', 'RO'), isTrue);
    expect(StockAddition.validBatch('A' * 64, 'RO'), isTrue);
  });

  test(
      'the server RPC is the only write and duplicate labels are never printed',
      () async {
    final calls = <http.Request>[];
    final client = SupabaseClient('https://stock.invalid', 'test',
        httpClient: MockClient((request) async {
      calls.add(request);
      final last = calls.length == 1 ? 'ABC-008' : 'ABC-009';
      return http.Response(
          jsonEncode({
            'stock_quantity': 9,
            'first_code': 'ABC-008',
            'last_code': last,
            'labels': ['ABC-008', last],
          }),
          200,
          request: request,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(client.dispose);
    final container = ProviderContainer(
        overrides: [supabaseClientProvider.overrideWithValue(client)]);
    addTearDown(container.dispose);
    final request =
        StockAddition(productId: _product.id, batch: 'ABC', quantity: 2);
    final add = container.read(addStockProvider);
    await expectLater(add(request), throwsFormatException);
    final receipt = await add(request);
    expect(receipt.stock, 9);
    expect(receipt.labels, ['ABC-008', 'ABC-009']);
    expect(calls, hasLength(2));
    for (final call in calls) {
      expect(call.method, 'POST');
      expect(call.url.path, '/rest/v1/rpc/add_product_stock');
      expect(jsonDecode(call.body), {
        'p_product_id': _product.id,
        'p_batch_code': 'ABC',
        'p_quantity': 2,
        'p_request_id': request.requestId,
      });
    }
    expect(
        request.requestId,
        matches(RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
  });

  testWidgets(
      'owner searches the whole catalogue, retries once and prints only server labels',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(380, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final products = _Products();
    final printer = _Printer();
    final list = _OwnerList();
    final calls = <StockAddition>[];
    final pending = Completer<StockReceipt>();
    await tester.pumpWidget(ProviderScope(overrides: [
      productRepositoryProvider.overrideWithValue(products),
      productListControllerProvider.overrideWith(() => list),
      productLabelOutputProvider.overrideWithValue(printer),
      addStockProvider.overrideWithValue((request) async {
        calls.add(request);
        if (calls.length == 1) throw TimeoutException('Unconfirmed');
        return pending.future;
      }),
    ], child: _app(const ProductListScreen())));
    await tester.pumpAndSettle();
    expect(find.text('Add product'), findsOneWidget);
    await tester.tap(find.text('Add new stock'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'RO-50');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(products.queries.last.searchTerm, 'RO-50');
    await tester.tap(find.descendant(
        of: find.byType(AddStockDialog), matching: find.text('Commercial RO')));
    await tester.pumpAndSettle();
    final fields = find.descendant(
        of: find.byType(AddStockDialog), matching: find.byType(TextFormField));
    expect(
        tester.widget<TextFormField>(fields.first).controller!.text, 'RO-50');
    expect(find.text('Current stock · 7'), findsOneWidget);
    await tester.enterText(fields.first, 'NEW-BATCH');
    await tester.enterText(fields.last, '-2');
    await tester.tap(find.text('Add stock'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.enterText(fields.last, '2');
    await tester.pumpAndSettle();
    expect(find.text('7 + 2 = 9'), findsOneWidget);
    await tester.tap(find.text('Add stock'));
    await tester.pumpAndSettle();
    expect(calls.single.batch, 'NEW-BATCH');
    expect(calls.single.productId, _product.id);
    expect(calls.single.quantity, 2);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(calls, hasLength(2));
    expect(calls[1].requestId, calls[0].requestId);
    pending.complete((stock: 10, labels: ['NEW-BATCH-012', 'NEW-BATCH-013']));
    await tester.pumpAndSettle();
    expect(list.reloads, 2);
    expect(find.text('New stock · 10'), findsOneWidget);
    expect(find.text('NEW-BATCH-012'), findsOneWidget);
    expect(find.text('NEW-BATCH-013'), findsOneWidget);
    await tester.tap(find.descendant(
        of: find.byType(AddStockDialog), matching: find.text('Print labels')));
    await tester.pumpAndSettle();
    expect(
        printer.jobs.single.serialNumbers, ['NEW-BATCH-012', 'NEW-BATCH-013']);
    expect(calls, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Gujarati form uses a fresh request when the quantity changes',
      (tester) async {
    final calls = <StockAddition>[];
    await tester.pumpWidget(ProviderScope(overrides: [
      productRepositoryProvider.overrideWithValue(_Products()),
      addStockProvider.overrideWithValue((request) async {
        calls.add(request);
        throw TimeoutException('Unconfirmed');
      }),
    ], child: _app(const AddStockDialog(), locale: 'gu')));
    await tester.pumpAndSettle();
    expect(find.text('નવો સ્ટોક ઉમેરો'), findsOneWidget);
    await tester.tap(find.text('Commercial RO'));
    await tester.pumpAndSettle();
    for (final amount in ['1', '3']) {
      await tester.enterText(find.byType(TextFormField).last, amount);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('સ્ટોક ઉમેરો'));
      await tester.tap(find.text('સ્ટોક ઉમેરો'));
      await tester.pumpAndSettle();
    }
    expect(calls, hasLength(2));
    expect(calls[0].requestId, isNot(calls[1].requestId));
    expect(calls[1].batch, 'RO-50');
  });
}
