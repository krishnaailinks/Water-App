import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../../core/errors/app_failure.dart';
import '../../../core/extensions/build_context_x.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_error_state.dart';
import '../../../core/widgets/brand_wordmark.dart';
import '../application/auth_controller.dart';
import '../application/session_controller.dart';

/// Cold-start screen.
///
/// The router parks here while the restored session is being resolved, so no
/// user ever sees a screen belonging to the wrong role, even for one frame.
/// If resolving the profile fails, this becomes the retry surface rather than
/// dumping the user at a login form they have already passed.
class SplashScreen extends ConsumerWidget {
  /// Creates the splash screen.
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionControllerProvider);

    return Scaffold(
      backgroundColor: AppColors.surface,
      body: SafeArea(
        child: session.when(
          skipLoadingOnRefresh: false,
          loading: () => const _SplashBrand(),
          data: (_) => const _SplashBrand(),
          error: (Object error, StackTrace stackTrace) => Center(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  AppErrorState(
                    failure: error is AppFailure
                        ? error
                        : UnexpectedFailure(
                            cause: error, stackTrace: stackTrace),
                    onRetry: () =>
                        ref.read(sessionControllerProvider.notifier).reload(),
                  ),
                  TextButton(
                    onPressed: ref.watch(authControllerProvider).isLoading
                        ? null
                        : () =>
                            ref.read(authControllerProvider.notifier).signOut(),
                    child: Text(context.l10n.actionSignOut),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SplashBrand extends StatelessWidget {
  const _SplashBrand();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Stack(
        alignment: Alignment.center,
        children: [
          Image(
            image: AssetImage(BrandWordmark.asset),
            width: 166,
            height: 75.5,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.high,
            semanticLabel: AppConfig.companyName,
          ),
          Padding(
            padding: EdgeInsets.only(top: Spacing.x8 * 5),
            child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ],
      ),
    );
  }
}
