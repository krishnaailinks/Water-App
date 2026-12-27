import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/core/theme/app_theme.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/models/product_lookup.dart';
import 'package:maruti_water/features/owner/reminders/data/reminder_repository.dart';
import 'package:maruti_water/features/owner/reminders/domain/replacement_reminder.dart';
import 'package:maruti_water/features/owner/reminders/presentation/reminder_form.dart';
import 'package:maruti_water/features/owner/reminders/presentation/reminders_screen.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _phone = '+919876543210';
const _id = '11111111-1111-4111-8111-111111111111';
const _registration = '22222222-2222-4222-8222-222222222222';
final _future = DateTime.utc(DateTime.now().year + 1, 1, 1, 4, 30);

Map<String, dynamic> _row({String status = 'pending'}) => {
      'id': _id,
      'registration_id': _registration,
      'customer_name': 'Test customer',
      'phone_e164': _phone,
      'product_name': 'Test RO',
      'part_name': 'Nozzle',
      'scheduled_at': _future.toIso8601String(),
      'status': status,
      'opt_in': true,
    };

class _Repo extends Fake implements ReminderRepository {
  List<ReplacementReminder> rows = [ReplacementReminder.fromJson(_row())];
  final saved = <ReplacementReminder>[];
  final cancelled = <String>[];
  final optedOut = <String>[];
  Object? error;

  @override
  Future<List<ReplacementReminder>> list() async {
    if (error != null) throw error!;
    return rows;
  }

  @override
  Future<String> save(ReplacementReminder reminder) async {
    saved.add(reminder);
    return _id;
  }

  @override
  Future<void> cancel(String id) async => cancelled.add(id);

  @override
  Future<int> cancelForPhone(String phone) async {
    optedOut.add(phone);
    return 1;
  }
}

Future<void> _show(WidgetTester tester, _Repo repo,
    {Widget? home, String language = 'en'}) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [reminderRepositoryProvider.overrideWithValue(repo)],
    child: MaterialApp(
      theme: AppTheme.light,
      locale: Locale(language),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: home ?? const RemindersScreen(),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  final text = find.text(label);
  await tester.ensureVisible(text);
  await tester.pumpAndSettle();
  await tester.tap(text);
  await tester.pumpAndSettle();
}

void main() {
  test('installation presets clamp the last day and preserve calendar dates',
      () {
    expect(replacementDay(DateTime(2027, 1, 31), 1), DateTime(2027, 2, 28));
    expect(replacementDay(DateTime(2027, 12, 31), 2), DateTime(2028, 2, 29));
    expect(replacementDay(DateTime(2028, 2, 29), 24), DateTime(2030, 2, 28));
    expect(replacementDay(DateTime(2027, 11, 30), 3), DateTime(2028, 2, 29));
    expect(replacementDay(DateTime(2028, 2, 29), 12), DateTime(2029, 2, 28));
    expect(replacementDay(DateTime(2026, 8, 31), 6), DateTime(2027, 2, 28));
    expect(replacementDay(DateTime(2026, 12, 1), 3), DateTime(2027, 3, 1));
  });

  test(
      'India time rolls into the previous UTC day and back, including leap day',
      () {
    final instant = indiaSendInstant(DateTime(2028, 3, 1), 0, 15);
    expect(instant, DateTime.utc(2028, 2, 29, 18, 45));
    expect(indiaClock(instant), DateTime.utc(2028, 3, 1, 0, 15));
    expect(indiaSendInstant(DateTime(2030, 1, 1), 23, 45),
        DateTime.utc(2030, 1, 1, 18, 15));
  });

  test('paging more than 200 reminders retains every appointment once',
      () async {
    final rows = List.generate(
        451,
        (index) => {
              ..._row(),
              'id': index.toString().padLeft(4, '0'),
            });
    final cursors = <String?>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test',
      httpClient: MockClient((request) async {
        final query = request.url.queryParameters;
        expect(query['order'], startsWith('id.asc'));
        cursors.add(query['id']);
        final start =
            query['id'] == null ? 0 : int.parse(query['id']!.substring(3)) + 1;
        return http.Response(
            jsonEncode(
                rows.skip(start).take(int.parse(query['limit']!)).toList()),
            200,
            request: request,
            headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(client.dispose);
    final appointments = await ReminderRepository(client).list();
    expect(cursors, [null, 'gt.0199', 'gt.0399']);
    expect(appointments.map((a) => a.id).toSet(), hasLength(451));
  });

  test('Indian mobiles normalize to a single E.164 number', () {
    for (final number in [
      '9876543210',
      '09876543210',
      '+91 98765-43210',
      '91(98765)43210'
    ]) {
      expect(whatsappMobile(number), _phone);
    }
    for (final bad in [
      '1234567890',
      '98765',
      '+1 9876543210',
      '9876543210#01',
      '9876543210x'
    ]) {
      expect(whatsappMobile(bad), isNull);
    }
  });

  test(
      'fail closed for past schedules, absent consent, invalid fields and stale states',
      () {
    for (final overrides in <Map<String, dynamic>>[
      {'scheduled_at': DateTime.utc(2019).toIso8601String()},
      {'opt_in': false},
      {'opt_in': null},
      {'phone_e164': 'invalid'},
      {'customer_name': '   '},
      {'part_name': 'a' * 101},
      {'product_name': 'test\nname'},
      {'status': 'sending'},
      {'status': 'sent'},
      {'status': 'new-state'},
    ]) {
      final row = ReplacementReminder.fromJson({..._row(), ...overrides});
      expect(
          () => row.toSaveParams(now: DateTime.now()), throwsFormatException);
    }
  });

  test(
      'uses owner RPCs for updates, cancellation and phone opt-out with no direct table writes',
      () async {
    final calls = <http.Request>[];
    final client = SupabaseClient(
      'https://reminders.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        calls.add(request);
        final result = switch (request.url.pathSegments.last) {
          'replacement_reminders' => [_row(status: 'failed'), _row()],
          'save_replacement_reminder' => _id,
          'cancel_phone_reminders' => 2,
          'cancel_replacement_reminder' => null,
          _ => throw StateError('Unexpected route'),
        };
        return http.Response(
          jsonEncode(result),
          200,
          request: request,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    addTearDown(client.dispose);
    final repo = ReminderRepository(client);
    final rows = await repo.list();
    expect(rows.first.status, ReminderStatus.pending);
    expect(await repo.save(rows.first), _id);
    await repo.cancel(_id);
    expect(await repo.cancelForPhone('98765 43210'), 2);
    expect(calls.map((r) => r.method), ['GET', 'POST', 'POST', 'POST']);
    expect(calls.map((r) => r.url.path), [
      '/rest/v1/replacement_reminders',
      '/rest/v1/rpc/save_replacement_reminder',
      '/rest/v1/rpc/cancel_replacement_reminder',
      '/rest/v1/rpc/cancel_phone_reminders',
    ]);
    expect(jsonDecode(calls[1].body), {
      'p_id': _id,
      'p_registration_id': _registration,
      'p_customer_name': 'Test customer',
      'p_phone_e164': _phone,
      'p_product_name': 'Test RO',
      'p_part_name': 'Nozzle',
      'p_scheduled_at': _future.toIso8601String(),
      'p_opt_in': true,
    });
    expect(jsonDecode(calls[2].body), {'p_id': _id});
    expect(jsonDecode(calls[3].body), {'p_phone_e164': _phone});
  });

  testWidgets(
      'a registration pre-fills the form and requires a date, time and consent',
      (tester) async {
    final repo = _Repo();
    final installed = DateTime(2026);
    final purchase = ProductLookup(
      unitId: 'unit',
      serialNumber: 'Test QR',
      productId: 'product',
      productName: 'Test RO',
      category: ProductCategory.domestic,
      manufacturedAt: installed,
      registration: ProductRegistrationInfo(
        id: _registration,
        customerName: 'Test customer',
        customerPhone: '9876543210',
        purchaseDate: installed,
        installationDate: installed,
        warrantyStartDate: installed,
        warrantyMonths: 12,
        warrantyEndDate: DateTime(2027),
      ),
    );
    await _show(tester, repo,
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () =>
                        showReminderForm(context, purchase: purchase),
                    child: const Text('Open')))));
    await _tap(tester, 'Open');
    expect(find.text('Test RO'), findsOneWidget);
    expect(find.text('Test customer'), findsOneWidget);
    expect(find.text('9876543210'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField).at(0)).readOnly,
        isTrue);
    expect(tester.widget<TextField>(find.byType(TextField).at(1)).readOnly,
        isTrue);
    expect(tester.widget<TextField>(find.byType(TextField).at(3)).readOnly,
        isFalse);
    await _tap(tester, 'Filter');
    await _tap(tester, 'Schedule reminder');
    expect(repo.saved, isEmpty);
    expect(find.textContaining('future date'), findsOneWidget);
    expect(find.textContaining('permission before scheduling'), findsOneWidget);
    await _tap(tester, 'Select a date');
    await tester.tap(find.byTooltip('Next month'));
    await tester.pumpAndSettle();
    await _tap(tester, '15');
    await _tap(tester, 'OK');
    await _tap(tester, 'Select a time');
    await _tap(tester, 'OK');
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await _tap(tester, 'Schedule reminder');
    expect(repo.saved.single.registrationId, _registration);
    expect(repo.saved.single.id, isNull);
    expect(repo.saved.single.part, 'Filter');
    expect(repo.saved.single.optIn, isTrue);
    expect(indiaClock(repo.saved.single.scheduledAt).day, 15);
    expect(indiaClock(repo.saved.single.scheduledAt).hour, 10);
    expect(repo.saved.single.scheduledAt.isUtc, isTrue);
  });

  testWidgets('standalone reminder schedules two years from today in India',
      (tester) async {
    final repo = _Repo();
    final before = indiaClock(DateTime.now());
    await _show(tester, repo);
    await _tap(tester, 'Add reminder');
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Test customer');
    await tester.enterText(fields.at(1), '9876543210');
    await tester.enterText(fields.at(2), 'Test RO');
    await _tap(tester, 'Filter');
    await _tap(tester, '2 years');
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await _tap(tester, 'Schedule reminder');
    final job = repo.saved.single;
    expect(job.registrationId, isNull);
    // Allow for the test crossing midnight in India.
    expect(
        job.scheduledAt,
        isIn([
          for (final day in [before, indiaClock(DateTime.now())])
            indiaSendInstant(replacementDay(day, 24), 10, 0)
        ]));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'editing a pending reminder preserves original IDs, requires fresh consent and resets on phone change',
      (tester) async {
    // Only standalone reminders have editable customer contact details.
    final repo = _Repo()
      ..rows = [
        ReplacementReminder.fromJson({..._row(), 'registration_id': null})
      ];
    await _show(tester, repo);
    await _tap(tester, 'Edit');
    await _tap(tester, 'Save');
    expect(repo.saved, isEmpty);
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    final field = find.byType(TextFormField).at(1);
    await tester.ensureVisible(field);
    await tester.enterText(field, '9876543211');
    await tester.pumpAndSettle();
    await _tap(tester, 'Save');
    expect(repo.saved, isEmpty);
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await _tap(tester, 'Save');
    expect(repo.saved.single.id, _id);
    expect(repo.saved.single.registrationId, isNull);
    expect(repo.saved.single.scheduledAt, _future);
    expect(repo.saved.single.phone, '9876543211');
  });

  testWidgets(
      'cancel one is the default and cancel all requires explicit selection',
      (tester) async {
    final repo = _Repo();
    await _show(tester, repo);
    await _tap(tester, 'Cancel');
    await _tap(tester, 'Keep it');
    expect(repo.cancelled, isEmpty);
    await _tap(tester, 'Cancel');
    await _tap(tester, 'Cancel one');
    expect(repo.cancelled, [_id]);
    expect(repo.optedOut, isEmpty);
    await _tap(tester, 'Cancel');
    await _tap(tester, 'Cancel all pending reminders for this number');
    await _tap(tester, 'Cancel all');
    expect(repo.cancelled, [_id]);
    expect(repo.optedOut, [_phone]);
  });

  testWidgets(
      'history, failed sends and uncertain states do not offer Edit or Cancel',
      (tester) async {
    final repo = _Repo()
      ..rows = [
        ReplacementReminder.fromJson(_row(status: 'unknown')),
        ReplacementReminder.fromJson(_row(status: 'sent')),
      ];
    await _show(tester, repo);
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Cancel'), findsNothing);
    await _tap(tester, 'Needs attention');
    expect(find.text('Accepted by WhatsApp'), findsNothing);
    expect(
        find.textContaining('Check the WhatsApp send status'), findsOneWidget);
    await _tap(tester, 'History');
    expect(find.text('Accepted by WhatsApp'), findsOneWidget);
    expect(find.text('Status unknown'), findsNothing);
  });

  testWidgets('missing migration shows a setup error, then retries in Gujarati',
      (tester) async {
    final repo = _Repo()
      ..error =
          const PostgrestException(message: 'do not display', code: 'PGRST205')
      ..rows = [];
    await _show(tester, repo, language: 'gu');
    expect(find.text('do not display'), findsNothing);
    final labels =
        AppLocalizations.of(tester.element(find.byType(RemindersScreen)))!;
    expect(find.text(labels.reminderNotEnabled), findsOneWidget);
    repo.error = null;
    await _tap(tester, labels.actionRetry);
    expect(find.text(labels.reminderEmpty), findsOneWidget);
    expect(find.text(labels.reminderNew), findsOneWidget);
  });

  testWidgets(
      'narrow Gujarati screens can search, open the editor and validate inputs',
      (tester) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = _Repo();
    await _show(tester, repo, language: 'gu');
    final labels =
        AppLocalizations.of(tester.element(find.byType(RemindersScreen)))!;
    await tester.enterText(find.byType(TextField), 'unmatched');
    await tester.pumpAndSettle();
    expect(find.text(labels.reminderNoMatch), findsOneWidget);
    await tester.enterText(find.byType(TextField), '98765 43210');
    await tester.pumpAndSettle();
    expect(find.textContaining('Test customer'), findsOneWidget);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(find.text(labels.reminderFromToday), findsOneWidget);
    for (final interval in ['1 મહિનો', '2 મહિના', '2 વર્ષ']) {
      await _tap(tester, interval);
      expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, interval))
              .selected,
          isTrue);
    }
    await _tap(tester, labels.reminderSave);
    expect(
        find.text(labels.validationRequired(labels.warrantyLabelCustomerName)),
        findsOneWidget);
    expect(repo.saved, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
