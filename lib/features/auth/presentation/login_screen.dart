import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/errors/failure_presentation.dart';
import '../../../core/extensions/build_context_x.dart';
import '../../../core/router/app_routes.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/validators.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_snackbar.dart';
import '../../../core/widgets/app_text_field.dart';
import '../application/auth_controller.dart';
import 'widgets/auth_shell.dart';
import 'password_screen.dart';
import 'signup_verification.dart';

/// Email and password sign-in.
class LoginScreen extends ConsumerStatefulWidget {
  /// Creates the login screen.
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _confirmSignup = false;

  void _enterCode() {
    _passwordController.clear();
    setState(() => _confirmSignup = true);
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    final failure = await ref.read(authControllerProvider.notifier).signIn(
          email: _emailController.text,
          password: _passwordController.text,
        );

    if (failure != null && mounted) {
      if (failure is AuthFailure &&
          failure.reason == AuthFailureReason.emailNotConfirmed) {
        _enterCode();
        return;
      }
      AppSnackbar.error(context, failure.title(context.l10n));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isSubmitting = ref.watch(authControllerProvider).isLoading;
    if (_confirmSignup) {
      return SignupVerification(
        email: _emailController.text,
        onBack: () => setState(() => _confirmSignup = false),
      );
    }

    return AuthShell(
      title: l10n.loginTitle,
      subtitle: l10n.loginSubtitle,
      children: <Widget>[
        Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              AppTextField(
                label: l10n.fieldEmail,
                controller: _emailController,
                hint: l10n.hintEmail,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                prefixIcon: Icons.mail_outline_rounded,
                autofillHints: const <String>[AutofillHints.email],
                isEnabled: !isSubmitting,
                validator: (String? value) => Validators.email(value, l10n),
              ),
              const SizedBox(height: Spacing.x5),
              AppTextField(
                label: l10n.fieldPassword,
                controller: _passwordController,
                keyboardType: TextInputType.visiblePassword,
                textInputAction: TextInputAction.done,
                prefixIcon: Icons.lock_outline_rounded,
                autofillHints: const <String>[AutofillHints.password],
                isObscured: true,
                isEnabled: !isSubmitting,
                validator: (String? value) =>
                    Validators.required(value, l10n, l10n.fieldPassword),
                onSubmitted: (_) => _submit(),
              ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: isSubmitting
                      ? null
                      : () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => PasswordScreen(
                                      recoveryEmail:
                                          _emailController.text.trim(),
                                    )),
                          ),
                  child: Text(l10n.forgotPassword),
                ),
              ),
              const SizedBox(height: Spacing.x4),
              AppButton(
                label: l10n.loginSubmit,
                onPressed: _submit,
                isLoading: isSubmitting,
              ),
              TextButton(
                onPressed: isSubmitting ? null : _enterCode,
                child: Text(SignupText(context).verifyLink),
              ),
            ],
          ),
        ),
        const SizedBox(height: Spacing.x6),
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Text(
              l10n.loginNoAccount,
              style: context.textTheme.bodyMedium?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(width: Spacing.x1),
            AppButton(
              label: l10n.loginCreateAccount,
              onPressed: isSubmitting
                  ? null
                  : () {
                      final from =
                          GoRouterState.of(context).uri.queryParameters['from'];
                      final route = from != null && from.isNotEmpty
                          ? '${AppRoutes.signup}?from=${Uri.encodeComponent(from)}'
                          : AppRoutes.signup;
                      context.push(route);
                    },
              variant: AppButtonVariant.text,
              isExpanded: false,
            ),
          ],
        ),
      ],
    );
  }
}
