import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maruti_water/core/errors/app_failure.dart';
import 'package:maruti_water/core/errors/result.dart';
import 'package:maruti_water/core/theme/app_theme.dart';
import 'package:maruti_water/data/repositories/supabase_product_repository.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/models/product.dart';
import 'package:maruti_water/domain/repositories/product_repository.dart';
import 'package:maruti_water/features/owner/labels/data/label_pdf_builder.dart';
import 'package:maruti_water/features/owner/products/presentation/widgets/product_created_sheet.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:share_plus/share_plus.dart';

class _Output extends Fake implements ProductLabelOutput {
  final jobs = <LabelJobItem>[];
  bool printed = true;
  ShareResultStatus shared = ShareResultStatus.success;

  @override
  Future<bool> printLabels(LabelJobItem item) async {
    jobs.add(item);
    return printed;
  }

  @override
  Future<ShareResult> shareLabels(LabelJobItem item) async {
    jobs.add(item);
    return ShareResult('', shared);
  }
}

class _Products extends Fake implements ProductRepository {
  _Products(this.product);
  final Product product;
  final writes = <Map<String, dynamic>>[];
  bool offline = false;

  bool labelServiceDown = false;
  String? replacement;
  @override
  Future<Result<List<String>>> ensureLabelRange(
      String productId, int first, int count) async {
    if (labelServiceDown) return const ResultFailure(NetworkFailure());
    return Success(List.generate(
        count,
        (index) => index == 0 && replacement != null
            ? replacement!
            : 'RO-${(first + index).toString().padLeft(3, '0')}'));
  }

  @override
  Future<Result<Product>> updateLabelSequence(
      String productId, Map<String, dynamic> trackerJson) async {
    expect(productId, product.id);
    writes.add(trackerJson);
    if (offline) return const ResultFailure(NetworkFailure());
    return Success(
        product.copyWith(specifications: {'_label_tracker': trackerJson}));
  }
}

void main() {
  late _Output output;
  late _Products products;

  Future<void> open(WidgetTester tester,
      {int printed = 4, int stock = 7}) async {
    final product = Product(
      id: 'a',
      name: 'Filter',
      productCode: 'RO',
      category: ProductCategory.sparePart,
      stockQuantity: stock,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
      specifications: {
        '_label_tracker': {
          'prefix': 'RO-',
          'last_sequence': printed,
          'total_capacity': stock,
          'total_generated': printed,
        },
      },
    );
    output = _Output();
    products = _Products(product);
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        productRepositoryProvider.overrideWithValue(products),
        productLabelOutputProvider.overrideWithValue(output),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body:
                ProductCreatedSheet(product: product, previousStock: printed)),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'cancelled print and dismissed or unknown share leave pending labels untouched',
      (tester) async {
    await open(tester);
    output.printed = false;
    await tap(tester, find.text('Print'));
    for (final status in [
      ShareResultStatus.dismissed,
      ShareResultStatus.unavailable
    ]) {
      output.shared = status;
      await tap(tester, find.text('Share'));
    }
    expect(products.writes, isEmpty);
    expect(output.jobs, hasLength(3));
    for (final job in output.jobs) {
      expect(job.serialNumbers, ['RO-005', 'RO-006', 'RO-007']);
    }
    expect(find.textContaining('RO-005 → RO-007'), findsOneWidget);
  });

  testWidgets(
      'only completed batches advance and the final short batch is exact',
      (tester) async {
    await open(tester, stock: 507);
    await tap(tester, find.text('Print'));
    expect(output.jobs.first.quantity, 500);
    expect(output.jobs.first.serialNumbers.first, 'RO-005');
    expect(output.jobs.first.serialNumbers.last, 'RO-504');
    expect(products.writes.single['last_sequence'], 504);
    expect(find.textContaining('RO-505 → RO-507'), findsOneWidget);
    await tap(tester, find.text('Share'));
    expect(output.jobs.last.serialNumbers, ['RO-505', 'RO-506', 'RO-507']);
    expect(products.writes.last['last_sequence'], 507);
    expect(products.writes.last['total_generated'], 507);
    expect(products.writes, hasLength(2));
  });

  testWidgets(
      'large stocks render and reprint in bounded batches without changing the tracker',
      (tester) async {
    await open(tester, stock: 2147483647, printed: 1073741823);
    expect(
        find.textContaining('RO-1073741824 → RO-1073742323'), findsOneWidget);
    await tap(tester, find.textContaining('1073741823)'));
    expect(find.textContaining('RO-001 → RO-500'), findsOneWidget);
    await tap(tester, find.byIcon(Icons.chevron_right));
    await tap(tester, find.text('Print'));
    expect(output.jobs.single.serialNumbers.first, 'RO-501');
    expect(output.jobs.single.serialNumbers.last, 'RO-1000');
    await tap(tester, find.byIcon(Icons.chevron_left));
    expect(find.textContaining('RO-001 → RO-500'), findsOneWidget);
    await tap(tester, find.text('Custom Quantity'));
    await tap(tester, find.text('Share'));
    expect(output.jobs.last.quantity, 500);
    expect(products.writes, isEmpty);
  });

  testWidgets('reprints use actual batch labels and require a confirmed range',
      (tester) async {
    await open(tester);
    await tap(tester, find.text('Print All Labels (4)'));
    products.labelServiceDown = true;
    await tap(tester, find.text('Print'));
    expect(output.jobs, isEmpty);
    products.labelServiceDown = false;
    products.replacement = 'LOT-001';
    await tap(tester, find.text('Print'));
    expect(output.jobs.single.serialNumbers.first, 'LOT-001');
    expect(products.writes, isEmpty);
  });

  testWidgets('unsaved tracker never advances the local range', (tester) async {
    await open(tester);
    products.offline = true;
    await tap(tester, find.text('Print'));
    expect(products.writes.single['last_sequence'], 7);
    expect(find.textContaining('RO-005 → RO-007'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
  });
}
