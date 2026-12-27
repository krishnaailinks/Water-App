import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/core/utils/formatters.dart';
import 'package:maruti_water/data/repositories/dealer_prices.dart';
import 'package:maruti_water/data/repositories/supabase_catalog_repository.dart';
import 'package:maruti_water/domain/enums/account_status.dart';
import 'package:maruti_water/domain/enums/user_role.dart';
import 'package:maruti_water/domain/models/catalog_product.dart';
import 'package:maruti_water/domain/models/price_validation.dart';
import 'package:maruti_water/domain/models/product.dart';
import 'package:maruti_water/domain/models/product_draft.dart';
import 'package:maruti_water/domain/models/profile.dart';
import 'package:maruti_water/features/auth/application/session_controller.dart';
import 'package:maruti_water/features/shared/dealer/application/product_share.dart';
import 'package:maruti_water/features/shared/dealer/presentation/dealer_prices_screen.dart';
import 'package:maruti_water/features/shared/dealer/presentation/widgets/catalogue_card.dart';
import 'package:maruti_water/features/shared/dealer/presentation/widgets/catalogue_image.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:maruti_water/l10n/generated/app_localizations_en.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _row = {
  'id': 'one',
  'product_code': 'MWS-001',
  'name': 'Sediment filter',
  'category': 'accessory',
  'price': 310,
  'wholesale_price': 310,
  'retail_price': 450,
  'customer_price': 650,
  'mrp': 800,
  'created_at': '2026-12-01T00:00:00Z',
  'updated_at': '2026-12-22T00:00:00Z',
};

final _profile = Profile(
  id: 'A',
  role: UserRole.wholesaler,
  status: AccountStatus.approved,
  fullName: 'A',
  firmName: 'Test',
  phone: '',
  city: '',
  state: '',
  createdAt: DateTime.utc(2026),
);

class _Session extends SessionController {
  _Session(this.profile);
  final Profile profile;
  @override
  Future<SessionState> build() async => SessionSignedIn(profile);
  void signOut() => state = const AsyncData(SessionSignedOut());
  void changeRole(UserRole role) =>
      state = AsyncData(SessionSignedIn(profile.copyWith(role: role)));
}

Widget _app(Widget home, {String language = 'en'}) => MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    );

void main() {
  test(
      'owner edits and copies the customer price independently of trade prices',
      () {
    final product = Product.fromJson(_row);
    final draft = ProductDraft.fromProduct(product, [], []);
    expect(draft.customerValue, 650);
    expect(draft.wholesaleValue, 310);
    expect(draft.retailValue, 450);
    expect(draft.copyWith(customerPrice: '675.25').customerValue, 675.25);
    expect(product.copyWith(customerPrice: null).cataloguePrice, 800);
    expect(product.copyWith(customerPrice: null, mrp: null).cataloguePrice,
        isNull);
    expect(product.toJson()['customer_price'], 650);
  });

  test('owner can set customer price, MRP or both, without invalid amounts',
      () {
    PriceValidation check(String price, String mrp) => PriceRules.check(
        wholesale: '310', retail: '450', customer: price, mrp: mrp);
    expect(check('', '').errors, contains(PriceError.customerMissing));
    expect(check('', '800').isValid, isTrue);
    expect(check('650.25', '').isValid, isTrue);
    expect(check('650', '800').isValid, isTrue);
    expect(check('900', '800').errors, contains(PriceError.customerAboveMrp));
    for (final price in ['NaN', 'Infinity', '12.999', '-1', '0', '123456789']) {
      expect(check(price, '800').errors, contains(PriceError.customerInvalid));
    }
  });

  test('legacy trade prices are never deserialized, shared or cached', () {
    final old = Map<String, dynamic>.of(_row)..remove('customer_price');
    final product = CatalogProduct.fromJson(old);
    expect(product.hasCustomerPrice, isFalse);
    final text = buildShareMessage(
        product: product,
        business: fallbackShareBusiness,
        l10n: AppLocalizationsEn());
    expect(text, contains('Ask for price'));
    for (final amount in [0, 310, 450]) {
      expect(text, isNot(contains(AppFormat.rupees(amount))));
    }
    final current = CatalogProduct.fromJson(_row);
    expect(current.toJson(), isNot(contains('price')));
    expect(current.toJson(), isNot(contains('retail_price')));
    expect(current.toJson(), isNot(contains('wholesale_price')));
    expect(CatalogProduct.fromJson(current.toJson()).price, 650);
    expect(
        buildShareMessage(
            product: current,
            business: fallbackShareBusiness,
            l10n: AppLocalizationsEn()),
        contains(AppFormat.rupees(650)));
  });

  for (final legacy in [false, true]) {
    test(
        'catalogue and direct lookup never request trade prices (legacy $legacy)',
        () async {
      final seen = <String>[];
      final client = SupabaseClient('https://test.invalid', 'test-key',
          httpClient: MockClient((request) async {
        final columns = request.url.queryParameters['select']!;
        seen.add(columns);
        final missing = legacy && !columns.contains('customer_price:mrp');
        return http.Response(
            jsonEncode(missing
                ? {
                    'message':
                        'column catalog_view.customer_price does not exist',
                    'code': '42703'
                  }
                : [
                    {..._row, if (legacy) 'customer_price': 800}
                  ]),
            missing ? 400 : 200,
            request: request,
            headers: {'content-type': 'application/json'});
      }));
      addTearDown(client.dispose);
      final repo = SupabaseCatalogRepository(client);
      expect((await repo.fetchCatalogue()).valueOrNull?.single.price,
          legacy ? 800 : 650);
      expect((await repo.findByCode('MWS-001')).valueOrNull?.price,
          legacy ? 800 : 650);
      expect(seen, hasLength(legacy ? 4 : 2));
      for (final columns in seen) {
        expect(columns.split(','), isNot(contains('price')));
        expect(columns, isNot(contains('wholesale_price')));
        expect(columns, isNot(contains('retail_price')));
      }
    });
  }

  test('only approved wholesalers qualify for private prices', () {
    expect(approvedDealer(null), isNull);
    expect(approvedDealer(const SessionSignedOut()), isNull);
    expect(
        approvedDealer(
            SessionSignedIn(_profile.copyWith(role: UserRole.owner))),
        isNull);
    expect(
        approvedDealer(
            SessionSignedIn(_profile.copyWith(role: UserRole.retailer))),
        isNull);
    for (final status in [
      AccountStatus.pending,
      AccountStatus.suspended,
      AccountStatus.rejected
    ]) {
      expect(approvedDealer(SessionSignedIn(_profile.copyWith(status: status))),
          isNull);
    }
  });

  for (final language in ['en', 'gu']) {
    testWidgets(
        'shared customer tile in $language suppresses both dealer costs',
        (tester) async {
      await tester.pumpWidget(_app(
          Scaffold(
              body: SizedBox(
                  width: 160,
                  height: 310,
                  child: CatalogueCard(
                      product: CatalogProduct.fromJson(_row), onTap: () {}))),
          language: language));
      await tester.pumpAndSettle();
      expect(find.text(language == 'en' ? 'Customer price' : 'ગ્રાહક ભાવ'),
          findsOneWidget);
      expect(find.text(AppFormat.rupees(650)), findsOneWidget);
      expect(find.text(AppFormat.rupees(310)), findsNothing);
      expect(find.text(AppFormat.rupees(450)), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final role in [UserRole.retailer, UserRole.wholesaler]) {
    testWidgets(
        'a retailer opening the $role price screen directly cannot read rates',
        (tester) async {
      final dealer = (id: 'A', role: role);
      var requested = false;
      await tester.pumpWidget(ProviderScope(overrides: [
        sessionControllerProvider.overrideWith(
            () => _Session(_profile.copyWith(role: UserRole.retailer))),
        dealerPricesProvider(dealer).overrideWith((ref) async {
          requested = true;
          return [];
        }),
      ], child: _app(DealerPricesScreen(dealer: dealer))));
      await tester.pumpAndSettle();
      expect(requested, isFalse);
      expect(find.text('My prices'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);
    });
  }

  testWidgets('private prices are searchable and hidden at sign-out',
      (tester) async {
    const dealer = (id: 'A', role: UserRole.wholesaler);
    const amount = 310.0;
    final session = _Session(_profile);
    await tester.pumpWidget(ProviderScope(overrides: [
      sessionControllerProvider.overrideWith(() => session),
      dealerPricesProvider(dealer).overrideWith((ref) async => [
            (
              code: 'MWS-001',
              name: 'Filter',
              model: 'D1',
              price: amount,
              primaryImagePath: null
            ),
            (
              code: 'MWS-002',
              name: 'Nozzle',
              model: null,
              price: 23.0,
              primaryImagePath: null
            ),
          ]),
    ], child: _app(DealerPricesScreen(dealer: dealer))));
    await tester.pumpAndSettle();
    expect(find.text(AppFormat.rupees(amount)), findsOneWidget);
    expect(find.text(AppFormat.rupees(450)), findsNothing);
    await tester.enterText(find.byType(TextField), 'd1');
    await tester.pumpAndSettle();
    expect(find.text('Filter'), findsOneWidget);
    expect(find.text('Nozzle'), findsNothing);
    await tester.enterText(find.byType(TextField), 'none');
    await tester.pumpAndSettle();
    expect(find.text('No matching products'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Nozzle'), findsOneWidget);
    expect(find.byIcon(Icons.water_drop_outlined), findsNWidgets(2));
    session.signOut();
    await tester.pumpAndSettle();
    expect(find.text(AppFormat.rupees(amount)), findsNothing);
    expect(find.text('My prices'), findsNothing);
    expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);
  });

  testWidgets(
      'wholesale photos and rates fit a compact screen and clear on demotion',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 344);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const dealer = (id: 'A', role: UserRole.wholesaler);
    const photo = 'products/id/purifier.png';
    final session = _Session(_profile);
    final bytes = await tester.runAsync(() async {
      final image = await createTestImage();
      try {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        return png!.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    });
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionControllerProvider.overrideWith(() => session),
          catalogueImageBytesProvider(photo).overrideWith((_) async => bytes),
          dealerPricesProvider(dealer).overrideWith((ref) async => [
                (
                  code: 'MWS-DOM-001011-A',
                  name: 'Home RO 8L',
                  model: 'MW-H8',
                  price: 9500.0,
                  primaryImagePath: photo
                ),
              ]),
        ],
        child: _app(
            const MediaQuery(
              data: MediaQueryData(
                  size: Size(320, 344), textScaler: TextScaler.linear(1.6)),
              child: DealerPricesScreen(dealer: dealer),
            ),
            language: 'gu')));
    await tester.pumpAndSettle();
    final price = find.text(AppFormat.rupees(9500));
    await tester.dragUntilVisible(
        price, find.byType(CustomScrollView), const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(price.hitTestable(), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(CatalogueImage), matching: find.byType(Image)),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    session.changeRole(UserRole.retailer);
    await tester.pumpAndSettle();
    expect(price, findsNothing);
    expect(find.byType(CatalogueImage), findsNothing);
  });
}
