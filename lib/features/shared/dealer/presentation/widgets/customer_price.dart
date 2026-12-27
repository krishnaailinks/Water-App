import 'package:flutter/material.dart';

import '../../../../../core/extensions/build_context_x.dart';
import '../../../../../core/theme/app_colors.dart';
import '../../../../../core/theme/app_spacing.dart';
import '../../../../../core/utils/formatters.dart';
import '../../../../../domain/models/catalog_product.dart';

/// All catalogue surfaces show this same public amount, including guest mode.
class CustomerPrice extends StatelessWidget {
  const CustomerPrice({required this.product, this.large = false, super.key});

  final CatalogProduct product;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final text = context.textTheme;
    final mrp = product.mrp;
    final showMrp =
        product.hasCustomerPrice && mrp != null && mrp > product.price;
    final discount =
        showMrp ? ((mrp - product.price) / mrp * 100).round() : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          context.l10n.customerPrice,
          style: text.labelSmall?.copyWith(color: AppColors.textSecondary),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: Spacing.x1),
        // Keep the selling price legible on a narrow two-column card.
        FittedBox(
          alignment: AlignmentDirectional.centerStart,
          fit: BoxFit.scaleDown,
          child: Text(
            product.hasCustomerPrice
                ? AppFormat.rupees(product.price)
                : context.l10n.askForPrice,
            maxLines: 1,
            style: (large ? text.headlineLarge : text.titleMedium)?.copyWith(
              color: AppColors.ink,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        if (showMrp)
          FittedBox(
            alignment: AlignmentDirectional.centerStart,
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  AppFormat.rupees(mrp),
                  style: (large ? text.titleMedium : text.bodySmall)?.copyWith(
                    color: AppColors.textSecondary,
                    decoration: TextDecoration.lineThrough,
                  ),
                ),
                if (discount != null && discount > 0 && discount < 100) ...[
                  const SizedBox(width: Spacing.x2),
                  Text(
                    '-$discount%',
                    style: text.labelMedium?.copyWith(
                      color: AppColors.primaryDark,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}
