import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/extensions/build_context_x.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/validators.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_snackbar.dart';
import '../../../core/widgets/app_text_field.dart';
import '../../../data/repositories/password_service.dart';

/// Shared by owners and dealers, and by the signed-out recovery screen.
class PasswordScreen extends ConsumerStatefulWidget {
  const PasswordScreen({super.key, this.recoveryEmail});
  final String? recoveryEmail;

  @override
  ConsumerState<PasswordScreen> createState() => _PasswordScreenState();
}

class _PasswordScreenState extends ConsumerState<PasswordScreen> {
  final _form = GlobalKey<FormState>();
  late final _email = TextEditingController(text: widget.recoveryEmail);
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool get _recovery => widget.recoveryEmail != null;
  bool _sent = false;
  bool _busy = false;

  @override
  void dispose() {
    for (final field in [_email, _code, _password, _confirm]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _run(
      {bool request = false, bool alreadyHaveCode = false}) async {
    if (_busy) return;
    if ((!request || !_sent) && !(_form.currentState?.validate() ?? false))
      return;
    final service = ref.read(passwordServiceProvider(_recovery));
    final l = context.l10n;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      if (request) {
        if (!alreadyHaveCode) await service.request(_email.text);
        if (!mounted) return;
        _code.clear();
        setState(() => _sent = true);
        if (!alreadyHaveCode)
          AppSnackbar.show(context, _recovery ? l.resetSent : l.resetReverify);
        return;
      }
      final hadNonce = service.needsNonce;
      await service.submit(
          password: _password.text, email: _email.text, code: _code.text);
      if (!mounted) return;
      if (!hadNonce && service.needsNonce) {
        _code.clear();
        setState(() => _sent = true);
        AppSnackbar.show(context, l.resetReverify);
        return;
      }
      AppSnackbar.success(
          context, _recovery ? l.resetComplete : l.passwordChanged);
      Navigator.of(context).pop();
    } on Object catch (e) {
      if (!mounted) return;
      final issue = PasswordService.issue(e);
      AppSnackbar.error(
          context,
          switch (issue) {
            PasswordIssue.code => l.badCode,
            PasswordIssue.expired => l.passwordLoginAgain,
            PasswordIssue.reuse => l.passwordReuse,
            PasswordIssue.weak => l.passwordPolicy,
            PasswordIssue.rate => l.errorRateLimitedTitle,
            PasswordIssue.network => l.errorNetworkTitle,
            PasswordIssue.server => l.errorServerTitle,
          });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final service = ref.watch(passwordServiceProvider(_recovery));
    final askEmail = _recovery && !_sent;
    final askCode =
        (_recovery && _sent && !service.verified) || service.needsNonce;
    return PopScope(
        canPop: !_busy,
        child: Scaffold(
          appBar:
              AppBar(title: Text(_recovery ? l.resetTitle : l.passwordTitle)),
          body: SafeArea(
              child: SingleChildScrollView(
            padding: const EdgeInsets.all(Spacing.x4),
            child: Form(
                key: _form,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (askEmail) ...[
                        Text(l.recoveryEmailHelp),
                        const SizedBox(height: Spacing.x4),
                        AppTextField(
                            label: l.fieldEmail,
                            controller: _email,
                            keyboardType: TextInputType.emailAddress,
                            isEnabled: !_busy,
                            autofillHints: const [AutofillHints.email],
                            validator: (v) => Validators.email(v, l)),
                      ],
                      if (askCode) ...[
                        Text(_recovery ? l.resetSent : l.resetReverify),
                        if (_recovery)
                          Text(_email.text.trim(),
                              style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: Spacing.x4),
                        AppTextField(
                            key: const ValueKey('password-code'),
                            label: l.codeLabel,
                            controller: _code,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly
                            ],
                            isEnabled: !_busy,
                            autofillHints: const [AutofillHints.oneTimeCode],
                            validator: (v) => RegExp(r'^[0-9]{6,10}$')
                                    .hasMatch(v?.trim() ?? '')
                                ? null
                                : l.badCode),
                        const SizedBox(height: Spacing.x5),
                      ],
                      if (!askEmail) ...[
                        AppTextField(
                            key: const ValueKey('new-password'),
                            label: l.passwordNewLabel,
                            controller: _password,
                            isObscured: true,
                            isEnabled: !_busy,
                            autofillHints: const [AutofillHints.newPassword],
                            validator: (v) => Validators.password(v, l)),
                        const SizedBox(height: Spacing.x5),
                        AppTextField(
                            key: const ValueKey('confirm-password'),
                            label: l.passwordConfirmLabel,
                            controller: _confirm,
                            isObscured: true,
                            isEnabled: !_busy,
                            autofillHints: const [AutofillHints.newPassword],
                            validator: (v) => v == _password.text
                                ? null
                                : l.passwordMismatch),
                      ],
                      const SizedBox(height: Spacing.x8),
                      AppButton(
                          label: askEmail ? l.sendCode : l.actionSave,
                          onPressed: () => _run(request: askEmail),
                          isLoading: _busy),
                      if (askEmail || askCode)
                        TextButton(
                            onPressed: _busy
                                ? null
                                : () => _run(
                                    request: true, alreadyHaveCode: askEmail),
                            child: Text(
                                askEmail ? l.alreadyHaveCode : l.resendCode)),
                    ])),
          )),
        ));
  }
}
