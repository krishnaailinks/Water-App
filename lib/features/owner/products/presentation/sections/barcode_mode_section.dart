import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../core/extensions/build_context_x.dart';
import '../../../../../core/theme/app_colors.dart';
import '../../../../../core/theme/app_spacing.dart';
import '../../../../../core/widgets/app_badge.dart';
import '../../../../../core/utils/product_code.dart';
import '../../../../../core/widgets/app_text_field.dart';
import '../../../../../domain/models/product_draft.dart';
import '../../application/product_form_controller.dart';

/// Code & Barcode section (Always visible) with live stock series preview.
class BarcodeModeSection extends ConsumerWidget {
  /// Creates the barcode mode section.
  const BarcodeModeSection({
    required this.productId,
    required this.draft,
    required this.customCodeController,
    super.key,
  });

  /// Which form instance this belongs to.
  final String? productId;

  /// The draft being edited.
  final ProductDraft draft;

  /// Controller for the custom barcode/code input.
  final TextEditingController customCodeController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(
      productFormControllerProvider(productId).notifier,
    );

    final isEditing = draft.isEditing;
    final initialStock = isEditing ? controller.initialStockQuantity : 0;
    final currentStock = draft.stockQuantityValue ?? (draft.inStock ? 1 : 0);

    final List<String> generatedSerials;
    final String sectionTitle;

    if (!isEditing) {
      generatedSerials = draft.generateStockSerials(quantityOverride: currentStock.clamp(0, 10));
      sectionTitle = 'QR preview (up to 10 of $currentStock)';
    } else {
      final tracker = draft.extraMetadata['_label_tracker'];
      final previous = tracker is Map
          ? (tracker['last_sequence'] as num?)?.toInt() ?? initialStock
          : initialStock;
      final added = currentStock - initialStock;
      if (added > 0) {
        generatedSerials = draft.generateStockSerials(
          quantityOverride: added.clamp(0, 10),
          startSequence: previous + 1,
        );
        sectionTitle = 'QR preview (up to 10 of $added)';
      } else {
        generatedSerials = <String>[];
        sectionTitle = '';
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          'PRODUCT CODE',
          style: context.textTheme.labelLarge?.copyWith(
            color: AppColors.ink,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: Spacing.x2),
        AppTextField(
          label: 'Product Code',
          hint: 'e.g. ABC-500-X or MWS-COM-001013-Q',
          controller: customCodeController,
          helperText: isEditing ? null : context.l10n.formAutomaticCode,
          textCapitalization: TextCapitalization.characters,
          validator: (val) =>
              (!isEditing && (val ?? '').trim().isEmpty) ||
              val == draft.productCode || ProductCode.isValid(val)
              ? null : context.l10n.scanInvalidCode,
          onChanged: (String val) {
            controller.setCustomCode(val);
          },
        ),
        if (generatedSerials.isNotEmpty) ...<Widget>[
          const SizedBox(height: Spacing.x4),
          Container(
            padding: const EdgeInsets.all(Spacing.x3),
            decoration: BoxDecoration(
              color: AppColors.primaryTint,
              borderRadius: BorderRadius.circular(Spacing.x2),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Icon(Icons.qr_code_2, size: 18, color: AppColors.primary),
                    const SizedBox(width: Spacing.x2),
                    Expanded(child: Text(
                      sectionTitle,
                      style: context.textTheme.labelMedium?.copyWith(
                        color: AppColors.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    )),
                  ],
                ),
                const SizedBox(height: Spacing.x2),
                Wrap(
                  spacing: Spacing.x2,
                  runSpacing: Spacing.x2,
                  children: <Widget>[
                    if (generatedSerials.length <= 10)
                      for (final serial in generatedSerials)
                        AppBadge(label: serial, tone: AppBadgeTone.info)
                    else ...<Widget>[
                      for (final serial in generatedSerials.take(4))
                        AppBadge(label: serial, tone: AppBadgeTone.info),
                      AppBadge(
                        label: '+${generatedSerials.length - 8} more',
                        tone: AppBadgeTone.neutral,
                      ),
                      for (final serial in generatedSerials.skip(generatedSerials.length - 4))
                        AppBadge(label: serial, tone: AppBadgeTone.info),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ] else if (isEditing && initialStock > 0) ...<Widget>[
          const SizedBox(height: Spacing.x4),
          Container(
            padding: const EdgeInsets.all(Spacing.x3),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(Spacing.x2),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: <Widget>[
                const Icon(Icons.info_outline_rounded, size: 18, color: AppColors.textSecondary),
                const SizedBox(width: Spacing.x2),
                Expanded(
                  child: Text(
                    'For a new batch, use Add new stock in Products. Existing labels keep their original codes.',
                    style: context.textTheme.bodySmall?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
