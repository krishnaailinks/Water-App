import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/core/errors/app_failure.dart';
import 'package:maruti_water/core/theme/app_theme.dart';
import 'package:maruti_water/core/utils/formatters.dart';
import 'package:maruti_water/data/repositories/dealer_prices.dart';
import 'package:maruti_water/data/repositories/supabase_catalog_repository.dart';
import 'package:maruti_water/data/supabase/supabase_providers.dart';
import 'package:maruti_water/domain/enums/account_status.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/enums/user_role.dart';
import 'package:maruti_water/domain/models/catalog_product.dart';
import 'package:maruti_water/domain/models/profile.dart';
import 'package:maruti_water/features/auth/application/session_controller.dart';
import 'package:maruti_water/features/retailer/retailer_experience.dart';
import 'package:maruti_water/features/shared/dealer/application/cache_status_controller.dart';
import 'package:maruti_water/features/shared/dealer/presentation/account_screen.dart';
import 'package:maruti_water/features/shared/dealer/presentation/widgets/catalogue_card.dart';
import 'package:maruti_water/features/shared/dealer/presentation/widgets/catalogue_image.dart';
import 'package:maruti_water/features/wholesaler/wholesaler_experience.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

final _dealer = Profile(
  id: 'dealer-a',
  role: UserRole.wholesaler,
  status: AccountStatus.approved,
  fullName: 'Dealer',
  firmName: 'Store',
  phone: '',
  city: 'Rajkot',
  state: 'Gujarat',
  createdAt: DateTime.utc(2026),
);

class _Session extends SessionController {
  _Session(this.initial);
  final SessionState initial;
  @override
  Future<SessionState> build() async => initial;

  void switchTo(Profile profile) => state = AsyncData(SessionSignedIn(profile));
}

SupabaseClient _client(Future<http.Response> Function(http.Request) handler) {
  final client = SupabaseClient('https://rates.invalid', 'test-key',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient(handler));
  addTearDown(client.dispose);
  return client;
}

Future<void> _setIdentity(SupabaseClient client, String id) async {
  await client.auth.recoverSession(jsonEncode({
    'access_token': 'fixture-$id',
    'token_type': 'bearer',
    'user': {'id': id, 'aud': 'authenticated'},
  }));
}

http.Response _rows(http.Request request, Object data, [int status = 200]) =>
    http.Response(jsonEncode(data), status,
        request: request, headers: {'content-type': 'application/json'});

String _code(int n) => 'MWS-${n.toString().padLeft(5, '0')}';

/// Hundreds of products with identical names, ordered by unique code.
http.Response _page(http.Request request, {required bool private}) {
  final params = request.url.queryParameters;
  expect(params['order'], startsWith('product_code.asc'));
  expect(params['limit'], '500');
  expect(request.url.path,
      private ? '/rest/v1/dealer_prices_view' : '/rest/v1/catalog_view');
  if (private) {
    expect(params['select'],
        'product_code,name,model_number,price,primary_image_path');
  } else {
    expect(params['select']!.split(','), contains('customer_price'));
    expect(params['select']!.split(','), isNot(contains('price')));
  }
  final cursor = params['product_code'];
  if (cursor != null) expect(cursor, startsWith('gt.MWS-'));
  final start = cursor == null ? 0 : int.parse(cursor.split('-').last) + 1;
  return _rows(request, [
    for (var index = start; index < start + 500 && index < 1003; index++)
      {
        'product_code': _code(index),
        'name': 'Filter',
        if (private)
          'price': 310
        else ...{
          'id': 'id-$index',
          'category': 'accessory',
          'customer_price': 650,
        }
      }
  ]);
}

Widget _app(Widget home) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.light,
      home: home,
    );

Future<ProviderContainer> _container(SupabaseClient client,
    {Profile? profile}) async {
  final container = ProviderContainer(overrides: [
    sessionControllerProvider
        .overrideWith(() => _Session(SessionSignedIn(profile ?? _dealer))),
    supabaseClientProvider.overrideWithValue(client),
  ]);
  addTearDown(container.dispose);
  await container.read(sessionControllerProvider.future);
  return container;
}

void main() {
  test('customer catalogue includes every product beyond the API cap',
      () async {
    final cursors = <String?>[];
    final client = _client((request) async {
      cursors.add(request.url.queryParameters['product_code']);
      return _page(request, private: false);
    });
    final result = await SupabaseCatalogRepository(client).fetchCatalogue();
    expect(cursors, [null, 'gt.MWS-00499', 'gt.MWS-00999']);
    final products = result.valueOrNull!;
    expect(products.map((p) => p.productCode), List.generate(1003, _code));
    expect(products.map((p) => p.price), everyElement(650));
  });

  test('a failed page never replaces a full catalogue with partial data',
      () async {
    final client = _client((request) async {
      if (request.url.queryParameters.containsKey('product_code')) {
        return _rows(request, {'code': '42501', 'message': 'denied'}, 403);
      }
      return _page(request, private: false);
    });
    final result = await SupabaseCatalogRepository(client).fetchCatalogue();
    expect(result.failureOrNull, isA<PermissionFailure>());
    expect(result.valueOrNull, isNull);
  });

  for (final switchUser in [false, true]) {
    test(
        'private pagination enforces identity on each response (switch $switchUser)',
        () async {
      final cursors = <String?>[];
      late final SupabaseClient client;
      client = _client((request) async {
        cursors.add(request.url.queryParameters['product_code']);
        if (switchUser && cursors.length == 2) {
          await _setIdentity(client, 'dealer-b');
        }
        return _page(request, private: true);
      });
      await _setIdentity(client, _dealer.id);
      final container = await _container(client);
      final provider =
          dealerPricesProvider((id: _dealer.id, role: _dealer.role));
      final listener = container.listen(provider, (_, __) {});
      addTearDown(listener.close);
      final result = container.read(provider.future);
      if (switchUser) {
        await expectLater(result, throwsA(isA<PermissionFailure>()));
        expect(cursors, [null, 'gt.MWS-00499']);
      } else {
        final rows = await result;
        expect(cursors, [null, 'gt.MWS-00499', 'gt.MWS-00999']);
        expect(rows.map((row) => row.code), List.generate(1003, _code));
        expect(rows.map((row) => row.price), everyElement(310));
      }
    });
  }

  test('retailers cannot fetch private prices even with a wholesaler key',
      () async {
    final requests = <Uri>[];
    final client = _client((request) async {
      requests.add(request.url);
      return _rows(request, []);
    });
    await _setIdentity(client, _dealer.id);
    final container = await _container(client,
        profile: _dealer.copyWith(role: UserRole.retailer));
    for (final role in [UserRole.retailer, UserRole.wholesaler]) {
      final provider = dealerPricesProvider((id: _dealer.id, role: role));
      await expectLater(
          container.read(provider.future), throwsA(isA<PermissionFailure>()));
    }
    expect(requests, isEmpty);
  });

  for (final role in [null, UserRole.retailer, UserRole.wholesaler]) {
    testWidgets('Account offers My prices only to a wholesaler ($role)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      SharedPreferences.setMockInitialValues({});
      final session = _Session(role == null
          ? const SessionSignedOut()
          : SessionSignedIn(_dealer.copyWith(role: role)));
      const amount = 310;
      const photo = 'products/id/filter.png';
      final requests = <Uri>[];
      late final SupabaseClient client;
      await tester.runAsync(() async {
        client = _client((request) async {
          requests.add(request.url);
          return _rows(request, [
            {
              'product_code': 'MWS-1',
              'name': 'Filter',
              'price': amount,
              'primary_image_path': photo
            },
          ]);
        });
        if (role != null) await _setIdentity(client, _dealer.id);
      });
      await tester.pumpWidget(ProviderScope(
          overrides: [
            sessionControllerProvider.overrideWith(() => session),
            supabaseClientProvider.overrideWithValue(client),
            catalogueImageBytesProvider(photo).overrideWith((_) async => null),
            cacheStatusProvider.overrideWith((_) async =>
                const CacheStatus(productCount: 0, sizeInBytes: 0)),
          ],
          child: _app(DealerAccountScreen(
              experience: role == UserRole.retailer
                  ? retailerExperience
                  : wholesalerExperience))));
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      if (role != UserRole.wholesaler) {
        expect(find.text('My prices'), findsNothing);
        expect(find.text('Private retailer prices'), findsNothing);
        return;
      }
      await tester.tap(find.text('My prices'));
      await tester.pumpAndSettle();
      expect(requests.single.path, '/rest/v1/dealer_prices_view');
      expect(requests.single.queryParameters['select'],
          'product_code,name,model_number,price,primary_image_path');
      expect(find.text('Private wholesale prices'), findsOneWidget);
      expect(
          tester
              .widget<CatalogueImage>(find.byType(CatalogueImage))
              .storagePath,
          photo);
      expect(find.byIcon(Icons.water_drop_outlined), findsOneWidget);
      expect(find.text(AppFormat.rupees(amount)), findsOneWidget);
      expect(find.text(AppFormat.rupees(650)), findsNothing);
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();
      expect(requests.length, 2);
      session.switchTo(_dealer.copyWith(id: 'dealer-b'));
      await tester.pumpAndSettle();
      expect(find.text(AppFormat.rupees(amount)), findsNothing);
      expect(find.text('My prices'), findsNothing);
      expect(find.byType(CatalogueImage), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'a narrow tile separates MRP and omits rounded 0% / 100% discounts',
      (tester) async {
    for (final amount in [999.99, 0.01, 750.0]) {
      final product = CatalogProduct(
        id: 'item',
        productCode: 'MWS-1',
        name: 'Filter',
        category: ProductCategory.accessory,
        price: amount,
        mrp: 1000,
      );
      await tester.pumpWidget(_app(Scaffold(
          body: Center(
              child: SizedBox(
        width: 158,
        height: 310,
        child: CatalogueCard(product: product, onTap: () {}),
      )))));
      await tester.pumpAndSettle();
      final price = find.text(AppFormat.rupees(amount));
      final mrp = find.text(AppFormat.rupees(1000));
      expect(tester.getTopLeft(price).dy, lessThan(tester.getTopLeft(mrp).dy));
      expect(find.text('-0%'), findsNothing);
      expect(find.text('-100%'), findsNothing);
      if (amount == 750) expect(find.text('-25%'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
