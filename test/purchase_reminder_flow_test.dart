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
import 'package:maruti_water/core/theme/app_theme.dart';
import 'package:maruti_water/core/widgets/app_button.dart';
import 'package:maruti_water/data/repositories/supabase_product_registration_repository.dart';
import 'package:maruti_water/domain/enums/account_status.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/enums/user_role.dart';
import 'package:maruti_water/domain/models/product_lookup.dart';
import 'package:maruti_water/domain/models/profile.dart';
import 'package:maruti_water/domain/repositories/product_registration_repository.dart';
import 'package:maruti_water/features/auth/application/session_controller.dart';
import 'package:maruti_water/features/owner/registrations/presentation/admin_registrations_screen.dart';
import 'package:maruti_water/features/owner/reminders/data/reminder_repository.dart';
import 'package:maruti_water/features/owner/reminders/domain/replacement_reminder.dart';
import 'package:maruti_water/features/shared/unit/presentation/product_registration_screen.dart';
import 'package:maruti_water/features/shared/unit/presentation/unit_detail_screen.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _Session extends SessionController {
  _Session(this.role);
  final UserRole role;

  @override
  Future<SessionState> build() async => SessionSignedIn(Profile(
        id: 'seller',
        role: role,
        status: AccountStatus.approved,
        fullName: 'Test Seller',
        firmName: 'Test',
        phone: '',
        city: '',
        state: '',
        createdAt: DateTime.utc(2026),
      ));
}

class _Purchases extends Fake implements ProductRegistrationRepository {
  final purchases = <ProductLookup>[];
  bool rejectRegistration = false;
  ProductLookup unit = ProductLookup(
    productName: 'Domestic RO',
    productId: 'product',
    unitId: 'RO-101',
    serialNumber: 'RO-101',
    category: ProductCategory.domestic,
    manufacturedAt: DateTime.utc(2025),
  );

  @override
  Future<Result<List<ProductLookup>>> fetchRegistrations(
          {String? userId}) async =>
      Success(purchases.toList());

  @override
  Future<Result<ProductLookup?>> findProductByBarcode(String barcode) async =>
      Success(barcode == unit.serialNumber ? unit : null);

  @override
  Future<Result<ProductRegistrationInfo>> registerUnit({
    required String unitId,
    required String customerName,
    required String customerPhone,
    required DateTime purchaseDate,
    required DateTime installationDate,
    required int warrantyMonths,
    String? customerCity,
    String? customerAddress,
    String? invoiceNumber,
    String? sellerName,
    String? sellerPhone,
    String? registeredRole,
  }) async {
    expect(unitId, unit.unitId);
    if (rejectRegistration) return const ResultFailure(ServerFailure());
    final info = ProductRegistrationInfo(
      id: 'registration-101',
      registeredBy: 'seller',
      customerName: customerName,
      customerPhone: customerPhone,
      purchaseDate: purchaseDate,
      installationDate: installationDate,
      warrantyStartDate: installationDate,
      warrantyMonths: warrantyMonths,
      warrantyEndDate: DateTime(installationDate.year + 1),
    );
    purchases.add(unit.copyWith(registration: info));
    return Success(info);
  }
}

class _Reminders extends Fake implements ReminderRepository {
  final saves = <ReplacementReminder>[];
  @override
  Future<String> save(ReplacementReminder reminder) async {
    saves.add(reminder);
    return 'reminder-101';
  }
}

void main() {
  for (final role in [UserRole.wholesaler, UserRole.owner, UserRole.retailer]) {
    testWidgets('general scan offers eligible actions only for $role',
        (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final purchases = _Purchases();
      final info = (await purchases.registerUnit(
        unitId: 'RO-101',
        customerName: 'Test customer',
        customerPhone: '9876543210',
        purchaseDate: DateTime(2026),
        installationDate: DateTime(2026),
        warrantyMonths: 12,
      ))
          .valueOrNull!;
      Future<void> show(
          {ProductRegistrationInfo? registration,
          bool redacted = false}) async {
        purchases.unit = purchases.unit.copyWith(
          registration: registration,
          status: registration != null || redacted ? 'registered' : 'available',
        );
        await tester.pumpWidget(ProviderScope(
          key: UniqueKey(),
          overrides: [
            sessionControllerProvider.overrideWith(() => _Session(role)),
            productRegistrationRepositoryProvider.overrideWithValue(purchases),
          ],
          child: MaterialApp(
            theme: AppTheme.light,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: const UnitDetailScreen(serialNumber: 'RO-101'),
          ),
        ));
        await tester.pumpAndSettle();
      }

      final canRegister = role != UserRole.retailer;
      await show();
      expect(find.text('Register purchase'),
          canRegister ? findsOneWidget : findsNothing);
      await show(registration: info);
      expect(find.text('Set filter reminder'),
          canRegister ? findsOneWidget : findsNothing);
      await show(registration: info.copyWith(registeredBy: 'someone-else'));
      expect(find.text('Set filter reminder'),
          role == UserRole.owner ? findsOneWidget : findsNothing);
      await show(redacted: true);
      expect(find.text('Register purchase'), findsNothing);
      expect(find.text('Set filter reminder'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final action in ['save', 'skip', 'missing RPC', 'registration failed']) {
    testWidgets('wholesaler scan and filter reminder — $action',
        (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final purchases = _Purchases()
        ..rejectRegistration = action == 'registration failed';
      final calls = <http.Request>[];
      final client = (await tester.runAsync(() async =>
          SupabaseClient('https://test.invalid', 'fixture',
              httpClient: MockClient((request) async {
            calls.add(request);
            return http.Response(
              action == 'missing RPC'
                  ? jsonEncode(
                      {'code': 'PGRST202', 'message': 'private diagnostics'})
                  : jsonEncode('reminder-id'),
              action == 'missing RPC' ? 404 : 200,
              request: request,
              headers: {'content-type': 'application/json'},
            );
          }))))!;
      addTearDown(client.dispose);
      final router = GoRouter(routes: [
        GoRoute(
            path: '/',
            builder: (_, __) => const Scaffold(body: Text('Scanner'))),
        GoRoute(
          path: AppRoutes.productRegistration,
          builder: (_, state) => ProductRegistrationScreen(
            initialSerial: state.uri.queryParameters['serialNumber'],
          ),
        ),
      ]);
      addTearDown(router.dispose);
      final container = ProviderContainer(overrides: [
        sessionControllerProvider
            .overrideWith(() => _Session(UserRole.wholesaler)),
        productRegistrationRepositoryProvider.overrideWithValue(purchases),
        reminderRepositoryProvider
            .overrideWithValue(ReminderRepository(client)),
      ]);
      addTearDown(container.dispose);
      await container.read(sessionControllerProvider.future);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          theme: AppTheme.light,
          routerConfig: router,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
        ),
      ));
      await tester.pumpAndSettle();
      router.push<void>('${AppRoutes.productRegistration}?serialNumber=RO-101');
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(3), 'Test customer');
      await tester.enterText(fields.at(4), '9876543210');
      await tap(find.widgetWithText(AppButton, 'Register Product Unit'));
      if (purchases.rejectRegistration) {
        expect(purchases.purchases, isEmpty);
        expect(find.text('Purchase registered'), findsNothing);
        expect(find.text('Set filter reminder'), findsNothing);
        expect(find.text('Test customer'), findsOneWidget);
        expect(calls, isEmpty);
        return;
      }
      expect(find.text('Purchase registered'), findsOneWidget);
      expect(calls, isEmpty);
      if (action == 'skip') {
        await tap(find.text('Close'));
        expect(calls, isEmpty);
      } else {
        await tap(find.widgetWithText(FilledButton, 'Set filter reminder'));
        expect(find.text('RO-101'), findsOneWidget);
        expect(find.text('Domestic RO'), findsOneWidget);
        expect(find.text('9876543210'), findsOneWidget);
        expect(find.text('Nozzle'), findsNothing);
        expect(
          tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).map(
                (chip) => (chip.label as Text).data,
              ),
          [
            '1 month',
            '2 months',
            '3 months',
            '6 months',
            '12 months',
            '2 years'
          ],
        );
        await tap(find.text('3 months'));
        await tap(find.text('Schedule reminder'));
        expect(find.textContaining('permission before scheduling'),
            findsOneWidget);
        expect(calls, isEmpty);
        await tap(find.byType(Checkbox));
        final twoYears = action == 'save';
        await tap(find.text(twoYears ? '2 years' : '6 months'));
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
        await tap(find.byType(Checkbox));
        await tap(find.text('Schedule reminder'));
        expect(
            calls.single.url.path, '/rest/v1/rpc/schedule_registration_filter');
        final params = jsonDecode(calls.single.body);
        expect(params['p_registration_id'], 'registration-101');
        expect(params['p_product_id'], 'product');
        expect(params['p_customer_name'], 'Test customer');
        expect(params['p_product_name'], 'Domestic RO');
        expect(params['p_phone_e164'], '+919876543210');
        expect(params['p_opt_in'], isTrue);
        expect(params.containsKey('p_part_name'), isFalse);
        final sendAt = DateTime.parse(params['p_scheduled_at'] as String);
        expect(sendAt.isUtc, isTrue);
        expect(indiaClock(sendAt).hour, 10);
        final installed =
            purchases.purchases.single.registration!.installationDate;
        expect(
            sendAt,
            indiaSendInstant(
                replacementDay(installed, twoYears ? 24 : 6), 10, 0));
        if (action == 'missing RPC') {
          expect(find.textContaining('not set up yet'), findsOneWidget);
          expect(find.textContaining('private diagnostics'), findsNothing);
          await tap(find.byType(CloseButton));
        }
      }
      expect(find.text('Scanner'), findsOneWidget);
      expect(purchases.purchases, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  for (final (width, preset, months) in [
    (360.0, '1 month', 1),
    (360.0, '2 months', 2),
    (360.0, null, 0),
    (768.0, null, 0),
    (1440.0, null, 0),
  ]) {
    testWidgets(
        'purchase to optional WhatsApp reminder at width $width (${preset ?? "custom"})',
        (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final purchases = _Purchases();
      final reminders = _Reminders();
      final router = GoRouter(routes: [
        GoRoute(
            path: '/', builder: (_, __) => const AdminRegistrationsScreen()),
        GoRoute(
            path: AppRoutes.productRegistration,
            builder: (_, __) => const ProductRegistrationScreen()),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionControllerProvider
              .overrideWith(() => _Session(UserRole.owner)),
          productRegistrationRepositoryProvider.overrideWithValue(purchases),
          reminderRepositoryProvider.overrideWithValue(reminders),
        ],
        child: MaterialApp.router(
          theme: AppTheme.light,
          routerConfig: router,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
        ),
      ));
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('Register purchase'));
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.first, 'RO-101');
      await tap(find.byTooltip('Look up serial'));
      await tester.enterText(fields.at(3), 'Test customer');
      await tester.enterText(fields.at(4), '9876543210');
      await tap(find.widgetWithText(AppButton, 'Register Product Unit'));
      expect(purchases.purchases, hasLength(1));
      expect(find.text('Purchase registered'), findsOneWidget);
      expect(reminders.saves, isEmpty);
      if (width == 768) {
        await tap(find.text('Close'));
        expect(reminders.saves, isEmpty);
        expect(find.text('Customer: Test customer'), findsOneWidget);
        // A skipped reminder can still be added later from the list.
        await tap(find.text('Add reminder'));
      } else {
        await tap(find.widgetWithText(FilledButton, 'Add reminder'));
      }
      expect(find.text('Domestic RO'), findsOneWidget);
      expect(find.text('9876543210'), findsOneWidget);
      await tap(find.text('Nozzle'));
      if (preset == null) {
        await tap(find.text('Select a date'));
        await tap(find.byTooltip('Next month'));
        await tap(find.text('15'));
        await tap(find.text('OK'));
        await tap(find.text('Select a time'));
        await tap(find.text('OK'));
      } else {
        await tap(find.text(preset));
      }
      await tap(find.byType(Checkbox));
      await tap(find.text('Schedule reminder'));
      final job = reminders.saves.single;
      expect(job.registrationId, 'registration-101');
      expect(job.optIn, isTrue);
      expect(job.part, 'Nozzle');
      expect(job.scheduledAt.isUtc, isTrue);
      if (preset != null) {
        final installed =
            purchases.purchases.single.registration!.installationDate;
        expect(job.scheduledAt,
            indiaSendInstant(replacementDay(installed, months), 10, 0));
      }
      expect(job.toSaveParams(now: DateTime.now())['p_phone_e164'],
          '+919876543210');
      expect(purchases.purchases, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }
}
