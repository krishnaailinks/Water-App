import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/core/errors/app_failure.dart';
import 'package:maruti_water/core/router/app_router.dart';
import 'package:maruti_water/core/router/app_routes.dart';
import 'package:maruti_water/core/theme/app_theme.dart';
import 'package:maruti_water/data/repositories/supabase_auth_repository.dart';
import 'package:maruti_water/domain/enums/user_role.dart';
import 'package:maruti_water/domain/models/sign_up_request.dart';
import 'package:maruti_water/features/auth/application/session_controller.dart';
import 'package:maruti_water/features/auth/presentation/login_screen.dart';
import 'package:maruti_water/features/auth/presentation/signup_screen.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _email = 'dealer@example.invalid';
const _request = SignUpRequest(
  email: _email,
  password: 'Only-For-A-Test1',
  fullName: 'Test Dealer',
  firmName: 'Test Store',
  phone: '9876543210',
  city: 'Botad',
  state: 'Gujarat',
  role: UserRole.wholesaler,
);
const _user = {'id': 'dealer-1', 'email': _email, 'aud': 'authenticated'};
const _session = {
  'access_token': 'local-test-access',
  'refresh_token': 'local-test-refresh',
  'token_type': 'bearer',
  'user': {..._user, 'email_confirmed_at': '2026-12-26T10:00:00Z'},
};

/// Exercise the actual auth SDK without sending email or reaching Supabase.
class _Fixture {
  UserRole? approvedRole;
  bool autoConfirm = false;
  bool rateLimit = false;
  final calls = <http.Request>[];
  late final httpClient = MockClient((http.Request request) async {
    calls.add(request);
    http.Response reply(Object data, [int status = 200]) => http.Response(
          jsonEncode(data),
          status,
          request: request,
          headers: {'content-type': 'application/json'},
        );
    http.Response error(String code, [int status = 422]) =>
        reply({'error_code': code, 'code': code, 'msg': code}, status);
    switch (request.url.pathSegments.last) {
      case 'signup':
        return reply(autoConfirm ? _session : _user);
      case 'resend':
        return rateLimit ? error('over_email_send_rate_limit', 429) : reply({});
      case 'logout':
        return reply({});
      case 'verify':
        final body = jsonDecode(request.body);
        if (body['token'] != '123456' || body['type'] != 'signup') {
          return error('otp_expired');
        }
        return reply(_session);
      case 'token':
        if (approvedRole == null) return error('email_not_confirmed', 400);
        final body = jsonDecode(request.body);
        if (body['email'] != _email || body['password'] != _request.password) {
          return error('invalid_credentials', 400);
        }
        return reply(_session);
      case 'profiles':
        return reply([
          {
            'id': 'dealer-1',
            ..._request.toUserMetadata(),
            'role': (approvedRole ?? _request.role).name,
            'status': approvedRole == null ? 'pending' : 'approved',
            'created_at': '2026-12-26T10:00:00Z',
          }
        ]);
      default:
        throw StateError('Unexpected auth route');
    }
  });
  late final client = SupabaseClient(
    'https://example.invalid',
    'test-key',
    httpClient: httpClient,
    authOptions: const AuthClientOptions(
        autoRefreshToken: false, authFlowType: AuthFlowType.implicit),
  );
  late final signup = GoTrueClient(
    url: 'https://example.invalid/auth/v1',
    autoRefreshToken: false,
    flowType: AuthFlowType.implicit,
    httpClient: httpClient,
  );
  late final repo = SupabaseAuthRepository(client, signupClient: signup);
  List<String> get routes => calls.map((r) => r.url.pathSegments.last).toList();
  Future<void> dispose() async {
    signup.dispose();
    await client.dispose();
  }
}

Future<void> _show(WidgetTester tester, _Fixture fixture, Widget home,
    {String language = 'en'}) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [authRepositoryProvider.overrideWithValue(fixture.repo)],
    child: MaterialApp(
      theme: AppTheme.light,
      locale: Locale(language),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Consumer(builder: (_, ref, __) {
        final session = ref.watch(sessionControllerProvider).valueOrNull;
        if (session is SessionSignedIn) {
          return Text(
              '${session.profile.role.name} ${session.profile.status.name}');
        }
        return home;
      }),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  final finder = find.text(label).last;
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  late _Fixture f;
  setUp(() {
    f = _Fixture()..repo;
  });
  tearDown(() => f.dispose());

  for (final language in ['en', 'gu']) {
    testWidgets('sign-in starts empty with no account shortcuts in $language',
        (tester) async {
      tester.view.physicalSize = const Size(320, 580);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _show(tester, f, const LoginScreen(), language: language);
      final labels =
          AppLocalizations.of(tester.element(find.byType(LoginScreen)))!;
      expect(find.text(labels.loginSubtitle), findsOneWidget);
      expect(find.byType(ActionChip), findsNothing);
      expect(find.byIcon(Icons.palette_outlined), findsNothing);
      final fields = tester.widgetList<EditableText>(find.byType(EditableText));
      expect(fields.map((field) => field.controller.text), ['', '']);
      expect(fields.last.obscureText, isTrue);
      await _tap(tester, labels.loginSubmit);
      expect(f.routes, isEmpty);
      expect(f.client.auth.currentSession, isNull);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (role, landing) in [
    (UserRole.owner, AppRoutes.owner),
    (UserRole.wholesaler, AppRoutes.wholesalerCatalogue),
    (UserRole.retailer, AppRoutes.retailerCatalogue),
  ]) {
    testWidgets('sign-in waits for the server to grant the ${role.name} role',
        (tester) async {
      f.approvedRole = role;
      await _show(tester, f, const LoginScreen());
      await tester.enterText(find.byType(TextFormField).first, _email);
      await tester.enterText(find.byType(TextFormField).last, 'incorrect');
      await _tap(tester, 'Sign in');
      expect(f.routes, ['token']);
      expect(f.client.auth.currentSession, isNull);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.byType(SnackBar), findsOneWidget);
      ScaffoldMessenger.of(tester.element(find.byType(LoginScreen)))
          .hideCurrentSnackBar();
      await tester.pumpAndSettle();

      await tester.enterText(
          find.byType(TextFormField).last, _request.password);
      await _tap(tester, 'Sign in');
      expect(f.routes.take(3), ['token', 'token', 'profiles']);
      expect(jsonDecode(f.calls[1].body), isNot(contains('role')));
      expect(f.calls[2].url.queryParameters['id'], 'eq.dealer-1');
      final approved = find.text('${role.name} approved');
      expect(approved, findsOneWidget);
      final scope =
          ProviderScope.containerOf(tester.element(approved), listen: false);
      final session =
          scope.read(sessionControllerProvider).requireValue as SessionSignedIn;
      expect(redirectForProfile(session.profile, Uri.parse(AppRoutes.login)),
          landing);
      expect(tester.takeException(), isNull);
    });
  }

  test(
      'signup and resend send the original dealer details once and keep the app signed out',
      () async {
    expect((await f.repo.signUp(_request)).isSuccess, isTrue);
    expect(f.client.auth.currentSession, isNull);
    expect((await f.repo.resendSignupCode(' $_email ')).isSuccess, isTrue);
    expect(f.routes, ['signup', 'resend']);
    expect(jsonDecode(f.calls[0].body)['data'], _request.toUserMetadata());
    expect(jsonDecode(f.calls[1].body)['type'], 'signup');
    expect(jsonDecode(f.calls[1].body)['email'], _email);
    expect(f.client.auth.currentSession, isNull);
  });

  test('unconfirmed signup is distinct from an invalid password', () async {
    final result =
        await f.repo.signIn(email: _email, password: _request.password);
    expect((result.failureOrNull as AuthFailure).reason,
        AuthFailureReason.emailNotConfirmed);
    expect(
        SupabaseAuthRepository.reasonFor(
            const AuthException('invalid login credentials')),
        AuthFailureReason.invalidCredentials);
  });

  test('rejects malformed, wrong, and expired codes without leaving a session',
      () async {
    for (final code in ['123', '111111']) {
      final result = await f.repo.verifySignupCode(email: _email, code: code);
      expect((result.failureOrNull as AuthFailure).reason,
          AuthFailureReason.invalidSignupCode);
    }
    expect(f.routes, ['verify']);
    expect(f.client.auth.currentSession, isNull);
    f.rateLimit = true;
    final resend = await f.repo.resendSignupCode(_email);
    expect((resend.failureOrNull as AuthFailure).reason,
        AuthFailureReason.rateLimited);
    expect(f.routes, ['verify', 'resend']);
  });

  test('misconfigured auto-confirm never publishes an app session', () async {
    f.autoConfirm = true;
    final result = await f.repo.signUp(_request);
    expect((result.failureOrNull as AuthFailure).reason,
        AuthFailureReason.confirmationDisabled);
    expect(f.routes, ['signup', 'logout']);
    expect(f.client.auth.currentSession, isNull);
    expect(f.signup.currentSession, isNull);
  });

  test(
      'signup verification establishes the app session without a password reset or privilege change',
      () async {
    final result =
        await f.repo.verifySignupCode(email: ' $_email ', code: ' 123456 ');
    expect(result.isSuccess, isTrue);
    expect(f.routes, ['verify']);
    final params = jsonDecode(f.calls.single.body);
    expect(params['type'], 'signup');
    expect(params['token'], '123456');
    expect(params['email'], _email);
    expect(f.repo.currentUserId, 'dealer-1');
  });

  testWidgets(
      'unconfirmed sign-in leads to verification and the database controls wholesale status',
      (tester) async {
    await _show(tester, f, const LoginScreen());
    await tester.enterText(find.byType(TextFormField).first, _email);
    await tester.enterText(find.byType(TextFormField).last, _request.password);
    await _tap(tester, 'Sign in');
    expect(find.text('Verify your email'), findsOneWidget);
    expect(find.text(_email), findsOneWidget);
    await _tap(tester, 'Send another code');
    expect(f.routes, ['token', 'resend']);
    expect(find.textContaining('Resend in'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).last, '123456');
    await _tap(tester, 'Verify code');
    expect(f.routes, ['token', 'resend', 'verify', 'profiles']);
    expect(find.text('wholesaler pending'), findsOneWidget);
  });

  testWidgets(
      'new registration opens verification with a resend cooldown and no password field',
      (tester) async {
    await _show(tester, f, const SignupScreen());
    final values = [
      _email,
      _request.password,
      _request.fullName,
      _request.firmName,
      _request.phone,
      _request.city
    ];
    for (var i = 0; i < values.length; i++) {
      await tester.enterText(find.byType(TextFormField).at(i), values[i]);
    }
    await _tap(tester, 'Wholesaler');
    await _tap(tester, 'Create account');
    expect(f.routes, ['signup']);
    expect(find.text('Verify your email'), findsOneWidget);
    expect(find.byType(TextFormField), findsNWidgets(2));
    expect(find.textContaining('Resend in'), findsOneWidget);
    await tester.pump(const Duration(seconds: 61));
    await _tap(tester, 'Send another code');
    expect(f.routes, ['signup', 'resend']);
    expect(f.repo.currentUserId, isNull);
  });

  testWidgets(
      'Gujarati signup-code entry can be resumed without requesting recovery',
      (tester) async {
    await _show(tester, f, const LoginScreen(), language: 'gu');
    await _tap(tester, 'નોંધણીનો કોડ દાખલ કરો');
    expect(find.text('ઈમેલ ચકાસો'), findsOneWidget);
    await _tap(tester, 'કોડ ચકાસો');
    expect(f.routes, isEmpty);
    await _tap(tester, 'સાઇન ઇન પર પાછા જાઓ');
    expect(find.text('નોંધણીનો કોડ દાખલ કરો'), findsOneWidget);
  });

  test('confirmation and recovery templates are separate and contain an OTP',
      () {
    final config = File('supabase/config.toml').readAsStringSync();
    final authEmail = config.split('[auth.email]').last.split('\n[').first;
    expect(authEmail, contains('enable_confirmations = true'));
    for (final name in ['confirmation', 'recovery']) {
      final path = 'supabase/templates/$name.html';
      expect(config, contains('[auth.email.template.$name]'));
      expect(config, contains(path));
      final template = File(path).readAsStringSync();
      expect(template, contains('{{ .Token }}'));
      expect(template, isNot(contains('{{ .ConfirmationURL }}')));
    }
  });
}
