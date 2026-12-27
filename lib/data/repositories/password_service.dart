import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' show Client, ClientException;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config/env.dart';
import '../supabase/supabase_providers.dart';

/// Optional transport override for password recovery. Production uses the default client.
final passwordTransportProvider = Provider<Client?>((_) => null);

/// Recovery tokens must never sign the main application into a dealer account.
/// This in-memory client lives only as long as the recovery form.
GoTrueClient recoveryClient({Client? httpClient}) => GoTrueClient(
      httpClient: httpClient,
      url: '${Env.supabaseUrl.replaceFirst(RegExp(r'/+$'), '')}/auth/v1',
      headers: {'apikey': Env.supabaseAnonKey},
      autoRefreshToken: false,
      flowType: AuthFlowType.implicit,
    );

enum PasswordIssue { code, expired, rate, reuse, weak, network, server }

class PasswordService {
  PasswordService(this.auth, {required this.recovering});
  final GoTrueClient auth;
  final bool recovering;
  bool verified = false;
  bool needsNonce = false;
  String? _account;

  Future<void> request(String email) async {
    if (recovering) {
      if (verified) return;
      await auth.resetPasswordForEmail(email.trim());
    } else {
      await auth.reauthenticate();
      needsNonce = true;
    }
  }

  Future<void> submit(
      {required String password,
      required String email,
      required String code}) async {
    if (recovering && !verified) {
      final response = await auth.verifyOTP(
          email: email.trim(), token: code.trim(), type: OtpType.recovery);
      if (response.session == null ||
          response.user?.email?.toLowerCase() != email.trim().toLowerCase()) {
        throw PasswordIssue.code;
      }
      verified = true;
      _account = response.user!.id;
    }
    final active = auth.currentUser?.id;
    if (active == null || (_account != null && _account != active))
      throw PasswordIssue.expired;
    _account = active;
    try {
      await auth.updateUser(UserAttributes(
          password: password, nonce: needsNonce ? code.trim() : null));
    } on AuthException catch (e) {
      if (!recovering &&
          !needsNonce &&
          (e.code == 'reauthentication_needed' ||
              e.message.toLowerCase().contains('requires reauthentication'))) {
        await request(email);
        return;
      }
      rethrow;
    }
    needsNonce = false;
    if (recovering) {
      // The update has succeeded. A logout network failure must not invite
      // a duplicate reset or overwrite the application's existing session.
      try {
        await auth.signOut(scope: SignOutScope.local);
      } catch (_) {}
    }
  }

  static PasswordIssue issue(Object e) {
    if (e is PasswordIssue) return e;
    if (e is ClientException ||
        e is SocketException ||
        e is AuthRetryableFetchException) {
      return PasswordIssue.network;
    }
    if (e is AuthException) {
      final code = e.code ?? '';
      if (e.statusCode == '429' || code.contains('rate_limit'))
        return PasswordIssue.rate;
      if (code == 'same_password') return PasswordIssue.reuse;
      if (code == 'weak_password' || e is AuthWeakPasswordException)
        return PasswordIssue.weak;
      if (code == 'otp_expired' ||
          code == 'otp_disabled' ||
          code == 'reauthentication_not_valid' ||
          code == 'validation_failed' ||
          e.message.toLowerCase().contains('token has expired')) {
        return PasswordIssue.code;
      }
      if (code.contains('session') ||
          e is AuthSessionMissingException ||
          code == 'current_password_required') {
        return PasswordIssue.expired;
      }
    }
    return PasswordIssue.server;
  }
}

final passwordServiceProvider =
    Provider.autoDispose.family<PasswordService, bool>((ref, recovery) {
  if (!recovery)
    return PasswordService(ref.watch(supabaseClientProvider).auth,
        recovering: false);
  final client =
      recoveryClient(httpClient: ref.watch(passwordTransportProvider));
  ref.onDispose(client.dispose);
  return PasswordService(client, recovering: true);
});
