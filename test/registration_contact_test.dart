import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/core/theme/app_theme.dart';
import 'package:maruti_water/data/repositories/supabase_product_registration_repository.dart';
import 'package:maruti_water/domain/models/product_lookup.dart';
import 'package:maruti_water/features/shared/unit/presentation/product_registration_screen.dart';
import 'package:maruti_water/features/shared/unit/presentation/widgets/edit_registration_dialog.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _product = {
  'id': '11111111-1111-4111-8111-111111111111',
  'name': 'Test RO',
  'product_code': 'RO',
  'category': 'commercial',
};
const _dealer = '22222222-2222-4222-8222-222222222222';
String _id(int n) => '33333333-3333-4333-8333-${n.toString().padLeft(12, '0')}';

void main() {
  for (final dealer in [false, true]) {
    test(
        'all ${dealer ? 'dealer' : 'owner'} registrations remain accessible beyond 1,000 rows',
        () async {
      final requests = <http.Request>[];
      const total = 1001;
      final rows = [
        for (var n = 0; n < total; n++)
          {
            'id': _id(n),
            'registered_by': _dealer,
            'unit_id': 'RO-$n',
            'product_id': _product['id'],
            'created_at': DateTime.utc(2026, 1, 1, 0, n ~/ 2).toIso8601String(),
            'products': dealer ? null : _product,
          }
      ];
      final client = SupabaseClient(
        'https://registrations.invalid',
        'mock-key',
        httpClient: MockClient((request) async {
          requests.add(request);
          final params = request.url.queryParameters;
          final cursor =
              request.url.path.endsWith('catalog_view') ? null : params['id'];
          final start =
              cursor == null ? 0 : int.parse(cursor.split('-').last) + 1;
          final page = request.url.path.endsWith('catalog_view')
              ? [_product]
              : rows.skip(start).take(int.parse(params['limit']!)).toList();
          return http.Response(jsonEncode(page), 200,
              request: request,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }),
      );
      addTearDown(client.dispose);
      final result = await SupabaseProductRegistrationRepository(client)
          .fetchRegistrations(userId: dealer ? _dealer : null);
      final units = result.valueOrNull!;
      expect(units, hasLength(total));
      expect(units.map((u) => u.serialNumber).toSet(), hasLength(total));
      expect(units.first.serialNumber, 'RO-1000');
      expect(units.last.registration!.id, _id(1));
      expect(units.every((u) => u.productName == 'Test RO'), isTrue);
      final pages =
          requests.where((r) => r.url.path.endsWith('unit_registrations'));
      expect(pages, hasLength(6));
      expect(pages.last.url.queryParameters['id'], 'gt.${_id(999)}');
      for (final page in pages) {
        final params = page.url.queryParameters;
        expect(params['registered_by'], dealer ? 'eq.$_dealer' : isNull);
        expect(params['order'], startsWith('id.asc'));
        expect(params['select'], isNot(contains('products(*)')));
      }
      expect(requests.where((r) => r.url.path.endsWith('catalog_view')),
          hasLength(dealer ? 1 : 0));
    });
  }

  for (final edit in [false, true]) {
    testWidgets(
        '${edit ? 'Edit' : 'New'} registration checks the WhatsApp mobile format',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final start = DateTime(2026);
      final registration = ProductRegistrationInfo(
        id: _id(0),
        customerName: 'Test customer',
        customerPhone: '9876543210',
        installationDate: start,
        purchaseDate: start,
        warrantyStartDate: start,
        warrantyMonths: 12,
        warrantyEndDate: DateTime(2027),
      );
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
        theme: AppTheme.light,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: edit
            ? Scaffold(body: EditRegistrationDialog(initialReg: registration))
            : const ProductRegistrationScreen(),
      )));
      await tester.pumpAndSettle();
      final phone = find.byType(TextFormField).at(edit ? 1 : 4);
      final label =
          AppLocalizations.of(tester.element(phone))!.reminderPhoneError;
      await tester.ensureVisible(phone);
      for (final value in [
        'abcdefghij',
        '1234567890',
        '+1 9876543210',
        '98765432100'
      ]) {
        await tester.enterText(phone, value);
        expect(tester.state<FormFieldState<String>>(phone).validate(), isFalse);
        await tester.pumpAndSettle();
        expect(find.text(label), findsOneWidget);
      }
      for (final value in ['9876543210', '+91 98765-43210', '09876543210']) {
        await tester.enterText(phone, value);
        expect(tester.state<FormFieldState<String>>(phone).validate(), isTrue);
        await tester.pumpAndSettle();
        expect(find.text(label), findsNothing);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
