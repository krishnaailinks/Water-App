import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/core/theme/app_theme.dart';
import 'package:maruti_water/data/repositories/password_service.dart';
import 'package:maruti_water/features/auth/presentation/password_screen.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _user = {
  'id': 'dealer-a',
  'email': 'test@example.invalid',
  'aud': 'authenticated'
};
const _session = {
  'access_token': 'test-access',
  'refresh_token': 'test-refresh',
  'token_type': 'bearer',
  'user': _user
};
const _newPassword = 'Changed-In-Test-1234';

class AuthStub {
  final requests = <http.Request>[];
  final updateErrors = <String>[];
  bool rejectOtp = false;
  late final client = GoTrueClient(
      url: 'https://example.invalid/auth/v1',
      autoRefreshToken: false,
      flowType: AuthFlowType.implicit,
      httpClient: MockClient((request) async {
        requests.add(request);
        http.Response reply(Object data, [int status = 200]) =>
            http.Response(jsonEncode(data), status,
                request: request,
                headers: {'content-type': 'application/json'});
        http.Response error(String code) =>
            reply({'code': code, 'error_code': code, 'msg': code}, 422);
        switch (request.url.path.split('/').last) {
          case 'recover':
          case 'logout':
          case 'reauthenticate':
            return reply({});
          case 'verify':
            return rejectOtp ? error('otp_expired') : reply(_session);
          case 'user':
            return updateErrors.isNotEmpty
                ? error(updateErrors.removeAt(0))
                : reply(_user);
          default:
            throw StateError('Unexpected call');
        }
      }));
  List<String> get calls =>
      requests.map((r) => r.url.path.split('/').last).toList();
}

void main() {
  late AuthStub stub;
  setUp(() {
    stub = AuthStub();
  });
  tearDown(() => stub.client.dispose());
  test(
      'email code verifies only the isolated recovery session, then logs it out',
      () async {
    final service = PasswordService(stub.client, recovering: true);
    await service.request(' test@example.invalid ');
    await service.submit(
        password: _newPassword, email: 'test@example.invalid', code: '123456');
    expect(stub.calls, ['recover', 'verify', 'user', 'logout']);
    expect(
        jsonDecode(stub.requests.first.body)['email'], 'test@example.invalid');
    expect(jsonDecode(stub.requests[1].body)['type'], 'recovery');
    expect(jsonDecode(stub.requests[1].body)['token'], '123456');
    expect(stub.requests[2].headers['Authorization'], 'Bearer test-access');
    expect(jsonDecode(stub.requests[2].body), {'password': _newPassword});
    expect(stub.client.currentSession, isNull);
  });
  test('invalid or expired recovery code cannot update a password', () async {
    stub.rejectOtp = true;
    final service = PasswordService(stub.client, recovering: true);
    await expectLater(
        service.submit(
            password: _newPassword,
            email: 'test@example.invalid',
            code: '111111'),
        throwsA(predicate(
            (Object e) => PasswordService.issue(e) == PasswordIssue.code)));
    expect(stub.calls, ['verify']);
    expect(service.verified, isFalse);
  });
  test(
      'retry after password policy rejection does not consume the email code twice',
      () async {
    stub.updateErrors.add('same_password');
    final service = PasswordService(stub.client, recovering: true);
    await expectLater(
        service.submit(
            password: _newPassword,
            email: 'test@example.invalid',
            code: '123456'),
        throwsA(predicate(
            (Object e) => PasswordService.issue(e) == PasswordIssue.reuse)));
    await service.submit(
        password: 'Newer-Test-5678', email: 'test@example.invalid', code: '');
    expect(stub.calls, ['verify', 'user', 'user', 'logout']);
  });
  test('signed-in password change uses a confirmation nonce when required',
      () async {
    await stub.client.recoverSession(jsonEncode(_session));
    stub.updateErrors.add('reauthentication_needed');
    final service = PasswordService(stub.client, recovering: false);
    await service.submit(password: _newPassword, email: '', code: '');
    expect(service.needsNonce, isTrue);
    expect(stub.calls, ['user', 'reauthenticate']);
    await service.submit(password: _newPassword, email: '', code: '654321');
    expect(service.needsNonce, isFalse);
    expect(jsonDecode(stub.requests.last.body)['nonce'], '654321');
    expect(stub.client.currentUser?.id, 'dealer-a');
  });
  test('missing active session stops password changes', () async {
    final service = PasswordService(stub.client, recovering: false);
    await expectLater(
        service.submit(password: _newPassword, email: '', code: ''),
        throwsA(PasswordIssue.expired));
    expect(stub.requests, isEmpty);
  });
  testWidgets(
      'recovery UI accepts an owner-sent code and blocks differing passwords',
      (tester) async {
    final service = PasswordService(stub.client, recovering: true);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          passwordServiceProvider(true).overrideWithValue(service),
        ],
        child: MaterialApp(
            theme: AppTheme.light,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home:
                const PasswordScreen(recoveryEmail: 'test@example.invalid'))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('I already have a code'));
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNWidgets(3));
    await tester.enterText(find.byType(TextFormField).at(0), '123456');
    await tester.enterText(find.byType(TextFormField).at(1), _newPassword);
    await tester.enterText(find.byType(TextFormField).at(2), 'does-not-match');
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('The two passwords do not match'), findsOneWidget);
    expect(stub.requests, isEmpty);
  });
}
