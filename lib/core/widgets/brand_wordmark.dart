import 'package:flutter/material.dart';

import '../config/app_config.dart';
import '../extensions/build_context_x.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';

/// Shared MWS artwork for sign-in, launch and the owner and dealer app bars.
class BrandWordmark extends StatelessWidget {
  const BrandWordmark({super.key}) : isCompact = false;
  const BrandWordmark.compact({super.key}) : isCompact = true;

  static const asset = 'assets/brand/mws.png';
  final bool isCompact;

  @override
  Widget build(BuildContext context) {
    final mark = Image.asset(
      asset,
      width: isCompact ? 88 : 165,
      height: isCompact ? 40 : 75,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      semanticLabel: AppConfig.companyName,
    );
    if (isCompact) return mark;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        mark,
        const SizedBox(height: Spacing.x2),
        Text(
          AppConfig.companyLocation,
          style: context.textTheme.bodySmall?.copyWith(
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );
  }
}
