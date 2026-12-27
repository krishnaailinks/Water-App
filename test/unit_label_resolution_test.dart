import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/core/utils/product_code.dart';
import 'package:maruti_water/core/widgets/app_button.dart';
import 'package:maruti_water/data/repositories/supabase_product_registration_repository.dart';
import 'package:maruti_water/data/repositories/supabase_scan_repository.dart';
import 'package:maruti_water/domain/enums/user_role.dart';
import 'package:maruti_water/domain/repositories/scan_repository.dart';
import 'package:maruti_water/features/shared/scanner/application/scanner_controller.dart';
import 'package:maruti_water/features/shared/scanner/presentation/widgets/manual_entry_sheet.dart';
import 'package:maruti_water/features/shared/unit/presentation/product_registration_screen.dart';
import 'package:maruti_water/features/shared/unit/presentation/warranty_claim_screen.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _product = '33333333-3333-4333-8333-333333333333';
const _first = {
  'serial_number': 'RO-A-001',
  'product_name': 'Domestic purifier',
  'product_code': 'RO-A',
  'registered': false,
};
const _second = {
  'serial_number': 'BATCH/7-001',
  'product_name': 'Commercial purifier',
  'product_code': 'RO-B',
  'registered': true,
};

class _Fixture {
  final labels = <Map<String, Object>>[_first];
  final lookups = <String>[];
  final inputs = <String>[];
  final writes = <Map<String, dynamic>>[];
  final paths = <String>[];
  Completer<void>? pending;
  bool rejected = false;

  late final client = SupabaseClient('https://labels.invalid', 'fake',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
      httpClient: MockClient((request) async {
    final endpoint = request.url.pathSegments.last;
    paths.add(endpoint);
    final data = jsonDecode(request.body) as Map<String, dynamic>;
    http.Response reply(Object? obj, [int status = 200]) =>
        http.Response(jsonEncode(obj), status,
            request: request,
            headers: {'content-type': 'application/json; charset=utf-8'});
    if (endpoint == 'resolve_unit_labels') {
      inputs.add(data['p_input'] as String);
      if (rejected) return reply({'code': '42501', 'message': 'Denied'}, 403);
      await pending?.future;
      return reply(labels);
    }
    if (endpoint == 'lookup_product_by_barcode') {
      final code = data['p_barcode'] as String;
      lookups.add(code);
      final row = labels.where((l) => l['serial_number'] == code).firstOrNull;
      if (row == null) return reply(null);
      return reply({
        ...row,
        'unit_id': code,
        'product_id': _product,
        'category': 'domestic',
        'status': row['registered'] == true ? 'registered' : 'available'
      });
    }
    writes.add(data);
    return reply({...data, 'id': 'test-row'}, 201);
  }));

  Future<void> signIn() async {
    await client.auth.recoverSession(jsonEncode({
      'access_token': 'mock-session',
      'token_type': 'bearer',
      'user': {'id': 'test-user', 'aud': 'authenticated'},
    }));
  }

  Future<void> open(WidgetTester tester, Widget screen,
      {bool gujarati = false}) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await signIn();
    final router = GoRouter(routes: [
      GoRoute(
          path: '/', builder: (_, __) => const Scaffold(body: Text('Done'))),
      GoRoute(path: '/form', builder: (_, __) => screen),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        productRegistrationRepositoryProvider
            .overrideWithValue(SupabaseProductRegistrationRepository(client))
      ],
      child: MaterialApp.router(
          routerConfig: router,
          locale: Locale(gujarati ? 'gu' : 'en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales),
    ));
    await tester.pumpAndSettle();
    unawaited(router.push('/form'));
    await tester.pumpAndSettle();
  }
}

Future<void> _search(WidgetTester tester, String value) async {
  await tester.enterText(find.byType(TextFormField).first, value);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

String _serial(WidgetTester tester) => tester
    .widget<TextFormField>(find.byType(TextFormField).first)
    .controller!
    .text;

void main() {
  late _Fixture fixture;
  setUp(() {
    fixture = _Fixture();
    addTearDown(fixture.client.dispose);
  });

  test(
      'scanning accepts both product check digits and a 75-character unit label',
      () {
    expect(ProductCode.normalise('MWS-DOM-001042-E'), 'MWS-DOM-001042-E');
    expect(ProductCode.normalise('MWS-DOM-001042-Z'), 'MWS-DOM-001042-Z');
    final batch = 'A' * 64;
    final label = '$batch-2147483647';
    expect(ProductCode.normalise(batch), batch);
    expect(ProductCode.normalise(label), label);
    expect(ProductCode.normalise('${label}1'), isNull);
    expect(ProductCode.normalise('A' * 65), isNull);
  });

  test('a guest cannot enumerate unit labels', () async {
    final r = await SupabaseProductRegistrationRepository(fixture.client)
        .resolveUnitLabels('001');
    expect(r.valueOrNull, isEmpty);
    expect(fixture.paths, isEmpty);
  });

  test(
      'camera and manual lookups only log scan events, never dispatch inventory',
      () async {
    await fixture.signIn();
    final repo = SupabaseScanRepository(fixture.client);
    for (final source in ScanSource.values) {
      final r = await repo.logScan(
          productId: _product, source: source, role: UserRole.wholesaler);
      expect(r.isSuccess, isTrue);
    }
    expect(fixture.paths, ['scan_events', 'scan_events']);
    expect(fixture.writes.first['product_id'], _product);
    expect(fixture.writes.first['scanned_by'], 'test-user');
    expect(fixture.writes.map((row) => row['source']), ['camera', 'manual']);
  });

  testWidgets(
      '001 resolves the full physical serial through registration submission',
      (tester) async {
    await fixture.open(tester, const ProductRegistrationScreen());
    await _search(tester, ' 001 ');
    expect(fixture.inputs, ['001']);
    expect(fixture.lookups, ['RO-A-001']);
    expect(_serial(tester), 'RO-A-001');
    expect(find.text('Choose a unit'), findsNothing);
    for (final (index, value) in [(3, 'Test Customer'), (4, '9876543210')]) {
      final field = find.byType(TextFormField).at(index);
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
      await tester.pumpAndSettle();
    }
    final save = find.widgetWithText(AppButton, 'Register Product Unit');
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(fixture.lookups, ['RO-A-001', 'RO-A-001']);
    expect(fixture.writes.single['unit_id'], 'RO-A-001');
    expect(fixture.writes.single['product_id'], _product);
    expect(find.text('Done'), findsOneWidget);
  });

  testWidgets(
      'ambiguous suffix shows names, serials and registration state before choosing',
      (tester) async {
    fixture.labels.add(_second);
    await fixture.open(tester, const ProductRegistrationScreen());
    await _search(tester, '001');
    expect(fixture.lookups, isEmpty);
    expect(find.text('Choose a unit'), findsOneWidget);
    expect(find.textContaining('Domestic purifier · RO-A'), findsOneWidget);
    expect(
        find.textContaining('Commercial purifier · RO-B · Already registered'),
        findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'commercial');
    await tester.pumpAndSettle();
    expect(find.text('RO-A-001'), findsNothing);
    await tester.tap(find.text('BATCH/7-001'));
    await tester.pumpAndSettle();
    expect(_serial(tester), 'BATCH/7-001');
    expect(fixture.lookups, ['BATCH/7-001']);
    expect(find.text('Unit Already Registered'), findsOneWidget);
    expect(fixture.writes, isEmpty);
  });

  testWidgets(
      'generic product code requires explicit choice even for one label',
      (tester) async {
    await fixture.open(
        tester, const ProductRegistrationScreen(initialSerial: 'ro-a'));
    expect(find.text('Choose a unit'), findsOneWidget);
    await tester.tap(find.byTooltip('Change code'));
    await tester.pumpAndSettle();
    expect(fixture.lookups, isEmpty);
    await _search(tester, 'ro-a');
    await tester.tap(find.text('RO-A-001'));
    await tester.pumpAndSettle();
    expect(fixture.lookups, ['RO-A-001']);
    expect(_serial(tester), 'RO-A-001');
  });

  testWidgets('exact QR prefill wins over other options in a warranty claim',
      (tester) async {
    fixture.labels.add(_second);
    await fixture.open(
        tester, const WarrantyClaimScreen(initialSerial: 'batch/7-001'));
    expect(fixture.inputs, ['BATCH/7-001']);
    expect(fixture.lookups, ['BATCH/7-001']);
    expect(_serial(tester), 'BATCH/7-001');
    expect(find.text('Choose a unit'), findsNothing);
  });

  testWidgets('a delayed or denied label search cannot replace newer input',
      (tester) async {
    fixture.labels.add(_second);
    fixture.pending = Completer<void>();
    await fixture.open(tester, const ProductRegistrationScreen());
    await tester.enterText(find.byType(TextFormField).first, '001');
    await tester.tap(find.byTooltip('Look up serial'));
    await tester.pump();
    await tester.enterText(find.byType(TextFormField).first, '002');
    fixture.pending!.complete();
    await tester.pumpAndSettle();
    expect(_serial(tester), '002');
    expect(find.text('Choose a unit'), findsNothing);
    fixture.rejected = true;
    await _search(tester, 'RO-A');
    expect(fixture.lookups, isEmpty);
    expect(fixture.writes, isEmpty);
  });

  testWidgets('manual scanner resolves a suffix through the Gujarati picker',
      (tester) async {
    fixture.labels.add(_second);
    ScanOutcome? outcome;
    await fixture.open(
        tester,
        Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      outcome = await ManualEntrySheet.show(context);
                    },
                    child: const Text('Open')))),
        gujarati: true);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '001');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('યુનિટ પસંદ કરો'), findsOneWidget);
    await tester.tap(find.text('RO-A-001'));
    await tester.pumpAndSettle();
    expect((outcome as ScanUnitMatched).unit.serialNumber, 'RO-A-001');
    expect(fixture.writes, isEmpty);
  });
}
