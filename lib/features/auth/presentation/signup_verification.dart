import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/errors/failure_presentation.dart';
import '../../../core/extensions/build_context_x.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/validators.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_snackbar.dart';
import '../../../core/widgets/app_text_field.dart';
import '../application/auth_controller.dart';
import 'widgets/auth_shell.dart';

/// Copy shared by the signup form, returning users and the code form.
class SignupText {
  SignupText(BuildContext context)
      : gu = Localizations.localeOf(context).languageCode == 'gu';

  final bool gu;
  String get signupHelp => gu
      ? 'ઈમેલ પર મળેલા કોડથી ખાતું ચકાસો. હોલસેલર ખાતા માટે માલિકની મંજૂરી પણ જરૂરી છે.'
      : 'Verify your email with a code. Wholesale accounts also need the owner’s approval.';
  String get verifyLink => gu ? 'નોંધણીનો કોડ દાખલ કરો' : 'Enter signup code';
  String get title => gu ? 'ઈમેલ ચકાસો' : 'Verify your email';
  String get help => gu
      ? 'નોંધણી વખતે ઈમેલ પર આવેલો કોડ દાખલ કરો. કોડ ન મળે તો સ્પામ ફોલ્ડર તપાસો અથવા બીજો કોડ મંગાવો.'
      : 'Enter the code from your signup email. Check your spam folder or request another code if needed.';
  String get confirm => gu ? 'કોડ ચકાસો' : 'Verify code';
  String get resent => gu
      ? 'નોંધણીની ચકાસણી બાકી હશે તો નવો કોડ ઈમેલ પર મળશે.'
      : 'If this signup is awaiting verification, a new code will arrive by email.';
  String get disabled => gu
      ? 'ઈમેલ ચકાસણી સેવા ચાલુ નથી. કૃપા કરીને સંચાલકનો સંપર્ક કરો.'
      : 'Email verification is not enabled. Please contact the administrator.';
  String get back => gu ? 'સાઇન ઇન પર પાછા જાઓ' : 'Back to sign in';
  String wait(int seconds) =>
      gu ? '$seconds સેકન્ડ પછી બીજો કોડ મંગાવો' : 'Resend in $seconds seconds';
}

/// An inline step on the existing login/signup route. The verified session
/// triggers the normal profile redirect, including pending owner approval.
class SignupVerification extends ConsumerStatefulWidget {
  const SignupVerification({
    required this.email,
    required this.onBack,
    this.justRegistered = false,
    super.key,
  });

  final String email;
  final VoidCallback onBack;
  final bool justRegistered;

  @override
  ConsumerState<SignupVerification> createState() => _SignupVerificationState();
}

class _SignupVerificationState extends ConsumerState<SignupVerification> {
  late final _email = TextEditingController(text: widget.email.trim());
  final _code = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _busy = false;
  bool _resending = false;
  int _seconds = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (widget.justRegistered) _cooldown();
  }

  void _cooldown() {
    _timer?.cancel();
    _seconds = 60;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(() => _seconds--);
      if (_seconds <= 0) timer.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _email.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit({bool resend = false}) async {
    if (_busy || (resend && _seconds > 0)) return;
    final l = context.l10n;
    final text = SignupText(context);
    if (resend) {
      final invalid = Validators.email(_email.text, l);
      if (invalid != null) {
        AppSnackbar.error(context, invalid);
        return;
      }
    } else if (!_form.currentState!.validate()) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _resending = resend;
    });
    try {
      final controller = ref.read(authControllerProvider.notifier);
      final failure = resend
          ? await controller.resendSignupCode(_email.text.trim())
          : await controller.verifySignupCode(
              email: _email.text.trim(), code: _code.text.trim());
      if (!mounted) return;
      if (failure != null) {
        final badCode = failure is AuthFailure &&
            failure.reason == AuthFailureReason.invalidSignupCode;
        if (failure is AuthFailure &&
            failure.reason == AuthFailureReason.rateLimited) {
          _cooldown();
        }
        AppSnackbar.error(context, badCode ? l.badCode : failure.title(l));
      } else if (resend) {
        _code.clear();
        _cooldown();
        AppSnackbar.show(context, text.resent);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = SignupText(context);
    final l = context.l10n;
    // Keep the auto-disposed auth controller alive for the entire exchange.
    final loading = ref.watch(authControllerProvider).isLoading || _busy;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !loading) widget.onBack();
      },
      child: AuthShell(
        title: text.title,
        subtitle: text.help,
        children: [
          Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppTextField(
                  label: l.fieldEmail,
                  controller: _email,
                  isEnabled: !loading && !widget.justRegistered,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.email],
                  validator: (v) => Validators.email(v, l),
                  onChanged: (_) => _code.clear(),
                ),
                const SizedBox(height: Spacing.x5),
                AppTextField(
                  key: const ValueKey('signup-code'),
                  label: l.codeLabel,
                  controller: _code,
                  isEnabled: !loading,
                  autofillHints: const [AutofillHints.oneTimeCode],
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  validator: (v) =>
                      RegExp(r'^[0-9]{6,10}$').hasMatch(v?.trim() ?? '')
                          ? null
                          : l.badCode,
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: Spacing.x6),
                AppButton(
                  label: text.confirm,
                  isLoading: loading && !_resending,
                  onPressed: loading ? null : () => _submit(),
                ),
                const SizedBox(height: Spacing.x3),
                AppButton(
                  label: _seconds > 0 ? text.wait(_seconds) : l.resendCode,
                  variant: AppButtonVariant.secondary,
                  isLoading: loading && _resending,
                  onPressed: loading || _seconds > 0
                      ? null
                      : () => _submit(resend: true),
                ),
                TextButton(
                  onPressed: loading ? null : widget.onBack,
                  child: Text(text.back),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
