import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/core/errors/app_failure.dart';
import 'package:maruti_water/core/errors/result.dart';
import 'package:maruti_water/core/router/app_routes.dart';
import 'package:maruti_water/core/widgets/app_button.dart';
import 'package:maruti_water/data/repositories/supabase_product_registration_repository.dart';
import 'package:maruti_water/data/repositories/supabase_product_repository.dart';
import 'package:maruti_water/data/repositories/supabase_warranty_claim_repository.dart';
import 'package:maruti_water/domain/enums/account_status.dart';
import 'package:maruti_water/domain/enums/user_role.dart';
import 'package:maruti_water/domain/models/product.dart';
import 'package:maruti_water/domain/models/profile.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/models/product_lookup.dart';
import 'package:maruti_water/domain/models/warranty_claim.dart';
import 'package:maruti_water/domain/repositories/product_registration_repository.dart';
import 'package:maruti_water/features/owner/products/application/product_actions_controller.dart';
import 'package:maruti_water/features/shared/dealer/application/product_lookup_controller.dart';
import 'package:maruti_water/features/shared/unit/presentation/product_registration_screen.dart';
import 'package:maruti_water/features/shared/unit/presentation/warranty_claim_screen.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _serial = 'MWS-COM-001013-Q-002';
const _product = '22222222-2222-2222-2222-222222222222';
const _id = '33333333-3333-3333-3333-333333333333';
const _unit = {
  'unit_id': _serial,
  'product_id': _product,
  'serial_number': _serial,
  'product_name': 'Commercial RO 50L',
  'product_code': 'MWS-COM-001013-Q',
  'category': 'commercial',
  'manufactured_at': '2026-09-01T10:00:00Z',
};

class _Lookup extends Fake implements ProductRegistrationRepository {
  final codes = <String>[];
  final pending = Completer<Result<ProductLookup?>>();

  @override
  Future<Result<ProductLookup?>> findProductByBarcode(String barcode) {
    codes.add(barcode);
    return pending.future;
  }
}

http.Response _json(Object? data, [int status = 200]) => http.Response(
      jsonEncode(data),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

SupabaseClient _client(http.Response Function(http.Request) respond) {
  final client = SupabaseClient(
    'https://unit-tests.invalid',
    'test-key',
    httpClient: MockClient((request) async {
      final response = respond(request);
      return http.Response.bytes(
        response.bodyBytes,
        response.statusCode,
        request: request,
        headers: response.headers,
      );
    }),
  );
  addTearDown(client.dispose);
  return client;
}

Future<void> _signInFixture(SupabaseClient client) async {
  await client.auth.recoverSession(jsonEncode({
    'access_token': 'mock-session',
    'token_type': 'bearer',
    'user': {'id': 'test-user', 'aud': 'authenticated'},
  }));
}

void main() {
  test('QR allocation never repeats a failed or ambiguous write', () async {
    for (final response in [
      _json({'message': 'denied', 'code': '42501'}, 403),
      _json({'message': 'timeout', 'code': '57014'}, 504),
      _json([]),
      _json([_serial, _serial]),
    ]) {
      final requests = <String>[];
      final repo = SupabaseProductRepository(_client((request) {
        requests.add(request.url.path);
        return response;
      }));
      final result = await repo.allocateQrLabels(_product, 2);
      expect(result.failureOrNull, isNotNull);
      expect(requests, ['/rest/v1/rpc/allocate_product_qr_labels']);
    }
  });

  test('QR allocation fallback preserves four-digit label numbers', () async {
    final writes = <dynamic>[];
    final repo = SupabaseProductRepository(_client((request) {
      if (request.url.path.endsWith('/allocate_product_qr_labels')) {
        return _json({'message': 'missing function', 'code': 'PGRST202'}, 404);
      }
      if (request.url.path.endsWith('/products')) {
        return _json({'id': _product, 'product_code': 'MWS-COM-001013-Q'});
      }
      if (request.method == 'POST') {
        writes.addAll(jsonDecode(request.body) as List);
        return _json([], 201);
      }
      return _json([
        {'sequence_number': 999}
      ]);
    }));
    final result = await repo.allocateQrLabels(_product, 1);
    expect(result.valueOrNull, ['MWS-COM-001013-Q-1000']);
    expect(writes.single['sequence_number'], 1000);
  });

  for (final registration in [true, false]) {
    final name = registration ? 'registration' : 'claim';
    testWidgets(
        '$name receives the scanned serial and invalidates a stale lookup',
        (tester) async {
      final repository = _Lookup();
      final router = GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => registration
              ? const ProductRegistrationScreen()
              : const WarrantyClaimScreen(),
        ),
        GoRoute(
          path: registration
              ? AppRoutes.serialScanRegister
              : AppRoutes.serialScanClaim,
          builder: (context, _) => Scaffold(
            body: TextButton(
                onPressed: () => context.pop(_serial),
                child: const Text('Return scan')),
          ),
        ),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          productRegistrationRepositoryProvider.overrideWithValue(repository)
        ],
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scan Physical Unit QR'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Return scan'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(repository.codes, [_serial]);
      final serial = find.byType(TextFormField).first;
      expect(tester.widget<TextFormField>(serial).controller!.text, _serial);

      await tester.enterText(serial, 'ANOTHER-UNIT');
      repository.pending
          .complete(Success<ProductLookup?>(ProductLookup.fromJson(_unit)));
      await tester.pumpAndSettle();
      expect(find.text('Commercial RO 50L'), findsNothing);
      await tester.tap(find.byTooltip('Look up serial'));
      await tester.pumpAndSettle();
      expect(find.text('Commercial RO 50L'), findsOneWidget);
      await tester.enterText(serial, 'THIRD-UNIT');
      await tester.pump();
      expect(find.text('Commercial RO 50L'), findsNothing);
      final action = tester.widgetList<AppButton>(find.byType(AppButton)).last;
      expect(action.onPressed, isNull);
    });
  }

  test('scanner lookup survives an auto-dispose frame during RPC', () async {
    final repo = _Lookup();
    final container = ProviderContainer(overrides: [
      productRegistrationRepositoryProvider.overrideWithValue(repo),
    ]);
    addTearDown(container.dispose);
    final pending = container
        .read(productLookupControllerProvider.notifier)
        .lookup(_serial);
    await container.pump();
    repo.pending.complete(const ResultFailure<ProductLookup?>(ServerFailure()));
    expect(await pending, isA<LookupFailed>());
    await container.pump();
    expect(container.exists(productLookupControllerProvider), isFalse);
  });

  test(
      'registration history shows each label separately for a shared product code',
      () async {
    final client = _client((_) => _json([
          for (final serial in ['RO-001', 'RO-002'])
            {
              'id': serial,
              'unit_id': serial,
              'products': {
                'id': _product,
                'product_code': 'RO',
                'model_number': 'STANDARD'
              },
            },
        ]));
    final result = await SupabaseProductRegistrationRepository(client)
        .fetchRegistrations();
    expect(result.valueOrNull!.map((item) => item.serialNumber),
        ['RO-001', 'RO-002']);
    expect(result.valueOrNull!.map((item) => item.productCode), ['RO', 'RO']);
  });

  Future<Result<ProductRegistrationInfo>> register(
    List<Map<String, dynamic>> payloads, {
    http.Response Function()? rejectInsert,
  }) async {
    final client = _client((request) {
      if (request.url.path.endsWith('lookup_product_by_barcode'))
        return _json(_unit);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      payloads.add(body);
      if (rejectInsert != null && payloads.length == 1) return rejectInsert();
      return _json({...body, 'id': _id}, 201);
    });
    await _signInFixture(client);
    return SupabaseProductRegistrationRepository(client).registerUnit(
      unitId: _serial,
      customerName: 'Fixture',
      customerPhone: '0000000000',
      purchaseDate: DateTime(2024, 1, 26),
      installationDate: DateTime(2024, 1, 31),
      warrantyMonths: 1,
    );
  }

  test(
      'registration carries the RPC product ID and uses the final calendar day',
      () async {
    final payloads = <Map<String, dynamic>>[];
    final result = await register(payloads);
    expect(result.isSuccess, isTrue);
    expect(payloads.single['product_id'], _product);
    expect(payloads.single['warranty_end_date'], '2024-02-29');
    expect(payloads.single['unit_id'], _serial);
  });

  for (final (code, message) in [
    (
      'PGRST204',
      "Could not find the 'warranty_end_date' column of 'unit_registrations' in the schema cache",
    ),
    (
      '42703',
      'column "warranty_end_date" of relation "unit_registrations" does not exist',
    ),
    (
      '428C9',
      'cannot insert a non-DEFAULT value into column "warranty_end_date"'
    ),
  ]) {
    test('registration omits only the rejected end date after $code', () async {
      final payloads = <Map<String, dynamic>>[];
      final result = await register(
        payloads,
        rejectInsert: () => _json({'code': code, 'message': message}, 400),
      );
      expect(payloads, hasLength(2));
      expect(payloads.first['warranty_end_date'], '2024-02-29');
      expect(payloads.last, {...payloads.first}..remove('warranty_end_date'));
      expect(result.valueOrNull?.warrantyEndDate, DateTime(2024, 2, 29));
    });
  }

  test('unrelated insert failures and lost responses never retry registration',
      () async {
    for (final rejection in [
      () => _json({
            'code': 'PGRST204',
            'message':
                "Could not find the 'seller_name' column of 'unit_registrations' in the schema cache",
          }, 400),
      () => _json({
            'code': '42703',
            'message':
                'column "warranty_end_date" of relation "other_table" does not exist',
          }, 400),
      () => _json({
            'code': '428C9',
            'message':
                'cannot insert a non-DEFAULT value into column "old_warranty_end_date"',
          }, 400),
      () => _json({
            'code': '42501',
            'message': 'permission denied for column "warranty_end_date"',
          }, 403),
      () => throw http.ClientException('connection lost'),
    ]) {
      final payloads = <Map<String, dynamic>>[];
      final result = await register(payloads, rejectInsert: rejection);
      expect(result.isSuccess, isFalse);
      expect(payloads, hasLength(1));
    }
  });

  test('failed registration, claim and product writes cannot report success',
      () async {
    final requests = <http.Request>[];
    final client = _client((request) {
      requests.add(request);
      return _json({'message': 'No matching row', 'code': 'PGRST116'}, 406);
    });
    final registrations = SupabaseProductRegistrationRepository(client);
    final edit = await registrations.updateRegistration(
      registrationId: _id,
      customerName: 'Fixture',
      customerPhone: '0000000000',
    );
    expect(edit.isSuccess, isFalse);
    expect((await registrations.deleteRegistration(_id)).isSuccess, isFalse);
    expect(requests.last.url.queryParameters['id'], 'eq.$_id');
    expect(requests.last.url.queryParameters['or'], isNull);
    final claim =
        await SupabaseWarrantyClaimRepository(client).updateClaimStatus(
      claimId: _id,
      status: WarrantyClaimStatus.approved,
    );
    expect(claim.isSuccess, isFalse);
    expect((await SupabaseProductRepository(client).delete(_product)).isSuccess,
        isFalse);
    expect(requests.map((r) => r.url.pathSegments.last), [
      'unit_registrations',
      'unit_registrations',
      'warranty_claims',
      'products',
    ]);
  });

  test('both claim status vocabularies load without losing the physical serial',
      () async {
    final client = _client((_) => _json([
          for (final status in [
            'pending',
            'submitted',
            'under_review',
            'in_repair',
            'completed',
            'resolved'
          ])
            {
              'id': status,
              'user_id': 'fixture',
              'unit_id': _serial,
              'status': status,
              'product_id': _product
            },
        ]));
    final result = await SupabaseWarrantyClaimRepository(client).fetchClaims();
    expect(result.valueOrNull!.map((claim) => claim.status.name), [
      'pending',
      'pending',
      'pending',
      'pending',
      'resolved',
      'resolved',
    ]);
    expect(result.valueOrNull!.first.serialNumber, _serial);
  });

  test('refused deletion stops before changing images or the product list',
      () async {
    final calls = <String>[];
    final client = _client((req) {
      calls.add(req.url.path);
      return _json({'code': '42501', 'message': 'denied'}, 403);
    });
    final container = ProviderContainer(overrides: [
      productRepositoryProvider
          .overrideWithValue(SupabaseProductRepository(client)),
    ]);
    addTearDown(container.dispose);
    final product = Product(
      id: _product,
      productCode: 'RO',
      name: 'Fixture',
      category: ProductCategory.commercial,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    final failure = await container
        .read(productActionsControllerProvider.notifier)
        .delete(product);
    expect(failure, isA<PermissionFailure>());
    expect(calls, ['/rest/v1/products']);
  });

  test('claim submission falls back only for a rolled-back schema constraint',
      () async {
    final attempts = <Map<String, dynamic>>[];
    final client = _client((req) {
      if (req.url.path.endsWith('get_warranty_claim_details')) {
        return _json({
          'id': _id,
          'status': 'submitted',
          'unit_id': _serial,
          'product_name': 'Fixture'
        });
      }
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      attempts.add(body);
      if (attempts.length == 1) {
        return _json({
          'code': '23514',
          'message':
              'violates check constraint "warranty_claims_claim_type_check"'
        }, 400);
      }
      return _json({...body, 'id': _id, 'status': 'submitted'}, 201);
    });
    await _signInFixture(client);
    final result = await SupabaseWarrantyClaimRepository(client).submitClaim(
      unitId: _serial,
      productId: _product,
      claimType: 'Part Replacement',
      description: 'Hose',
      contactPhone: '0000000000',
    );
    expect(result.valueOrNull?.status, WarrantyClaimStatus.pending);
    expect(attempts.length, 2);
    expect(attempts.last['claim_type'], 'replacement');
    expect(attempts.last['description'], contains('Hose'));
    expect(attempts.last.containsKey('status'), isFalse);
  });

  test('rejected warranty submission never retries a permission denial',
      () async {
    var attempts = 0;
    final client = _client((req) {
      attempts++;
      return _json({'code': '42501', 'message': 'denied'}, 403);
    });
    await _signInFixture(client);
    final result = await SupabaseWarrantyClaimRepository(client).submitClaim(
      unitId: _serial,
      productId: _product,
      claimType: 'Warranty Claim',
      description: 'Issue',
      contactPhone: '0000000000',
    );
    expect(result.failureOrNull, isA<PermissionFailure>());
    expect(attempts, 1);
  });

  test('a note preserves an in-progress repair', () async {
    final writes = <Map<String, dynamic>>[];
    final client = _client((req) {
      if (req.method == 'GET') return _json({'status': 'in_repair'});
      writes.add(jsonDecode(req.body) as Map<String, dynamic>);
      return _json({'id': _id});
    });
    final result =
        await SupabaseWarrantyClaimRepository(client).updateClaimStatus(
      claimId: _id,
      status: WarrantyClaimStatus.pending,
      adminNotes: 'Waiting for a part',
    );
    expect(result.isSuccess, isTrue);
    expect(writes.single.containsKey('status'), isFalse);
    expect(writes.single['admin_notes'], 'Waiting for a part');
  });

  test('only the approved registrant or approved owner sees private scan data',
      () async {
    final client = _client((_) => _json({
          ..._unit,
          'registration': {
            'id': _id,
            'registered_by': 'test-user',
            'customer_name': 'Fixture',
            'customer_phone': '0000000000',
            'invoice_number': 'FAKE-BILL',
          }
        }));
    Profile viewer(String id, UserRole role,
            {AccountStatus status = AccountStatus.approved}) =>
        Profile(
          id: id,
          role: role,
          status: status,
          fullName: 'Name',
          firmName: 'Shop',
          phone: '0000000000',
          city: 'City',
          state: 'State',
          createdAt: DateTime(2026),
        );
    Future<ProductLookup> scan(Profile? profile) async {
      final result =
          await SupabaseProductRegistrationRepository(client, viewer: profile)
              .findProductByBarcode(_serial);
      final data = result.valueOrNull!;
      expect(data.status, 'registered');
      return data;
    }

    expect((await scan(null)).registration, isNull);
    await _signInFixture(client);
    expect(
        (await scan(viewer('test-user', UserRole.wholesaler)))
            .registration
            ?.invoiceNumber,
        'FAKE-BILL');
    expect(
        (await scan(viewer('test-user', UserRole.owner,
                status: AccountStatus.suspended)))
            .registration,
        isNull);
    expect((await scan(viewer('stale-owner', UserRole.owner))).registration,
        isNull);
    await client.auth.recoverSession(jsonEncode({
      'access_token': 'other-mock-session',
      'token_type': 'bearer',
      'user': {'id': 'another-user', 'aud': 'authenticated'},
    }));
    expect((await scan(viewer('another-user', UserRole.retailer))).registration,
        isNull);
    expect(
        (await scan(viewer('another-user', UserRole.owner)))
            .registration
            ?.customerName,
        'Fixture');
  });

  test('a server-redacted serial cannot be registered twice', () async {
    final requests = <String>[];
    final client = _client((req) {
      requests.add(req.url.pathSegments.last);
      return _json({..._unit, 'status': 'registered', 'registration': null});
    });
    await _signInFixture(client);
    final result =
        await SupabaseProductRegistrationRepository(client).registerUnit(
      unitId: _serial,
      customerName: 'Fixture',
      customerPhone: '0000000000',
      purchaseDate: DateTime(2026),
      installationDate: DateTime(2026),
      warrantyMonths: 12,
    );
    expect(requests, ['lookup_product_by_barcode']);
    expect(result.isSuccess, isFalse);
  });
}
