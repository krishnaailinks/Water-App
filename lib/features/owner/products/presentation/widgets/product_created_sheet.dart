import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../../../../core/extensions/build_context_x.dart';
import '../../../../../core/theme/app_colors.dart';
import '../../../../../core/theme/app_spacing.dart';
import '../../../../../core/utils/app_logger.dart';
import '../../../../../core/widgets/app_button.dart';
import '../../../../../core/widgets/app_snackbar.dart';
import '../../../../../data/repositories/supabase_product_repository.dart';
import '../../../../../domain/models/business_settings.dart';
import '../../../../../domain/models/product.dart';
import '../../../labels/data/label_pdf_builder.dart';
import '../../../labels/domain/label_sheet_spec.dart';
import '../../../labels/domain/product_label_tracker.dart';
import '../../../settings/application/business_settings_controller.dart';
import 'barcode_block.dart';

enum _PrintMode { newLabels, allLabels, custom }

// Keep label PDFs bounded on phones, including when stock covers many batches.
const _batchLimit = 500;

final productLabelOutputProvider = Provider((ref) {
  final business = ref.watch(businessSettingsControllerProvider).valueOrNull ??
      const BusinessSettings(businessName: 'Maruti Water Solution');
  return ProductLabelOutput(business);
});

/// Builds the selected batch and returns the native print or share result.
class ProductLabelOutput {
  const ProductLabelOutput(this._business);
  final BusinessSettings _business;

  Future<Uint8List> _pdf(LabelJobItem item) => LabelPdfBuilder.build(
        items: [item],
        spec: LabelSheets.newProductDefault,
        business: _business,
      );

  Future<bool> printLabels(LabelJobItem item) async {
    final bytes = await _pdf(item);
    return Printing.layoutPdf(onLayout: (_) async => bytes);
  }

  Future<ShareResult> shareLabels(LabelJobItem item) async {
    final bytes = await _pdf(item);
    return SharePlus.instance.share(ShareParams(
      files: [
        XFile.fromData(
          bytes,
          name: '${item.product.productCode}.pdf',
          mimeType: 'application/pdf',
        ),
      ],
    ));
  }
}

/// Shown after a product is created or restocked.
class ProductCreatedSheet extends ConsumerStatefulWidget {
  /// Creates the sheet.
  const ProductCreatedSheet({
    required this.product,
    this.previousStock = 0,
    super.key,
  });

  /// The product that was created or updated.
  final Product product;

  /// Stock quantity before this edit/restock.
  final int previousStock;

  /// Opens the sheet for [product].
  static Future<void> show(
    BuildContext context, {
    required Product product,
    int previousStock = 0,
  }) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        isDismissible: false,
        enableDrag: false,
        builder: (_) => ProductCreatedSheet(
          product: product,
          previousStock: previousStock,
        ),
      );

  @override
  ConsumerState<ProductCreatedSheet> createState() =>
      _ProductCreatedSheetState();
}

class _ProductCreatedSheetState extends ConsumerState<ProductCreatedSheet> {
  bool _isBusy = false;
  _PrintMode _mode = _PrintMode.newLabels;
  int _customQuantity = 1;
  int _reprintOffset = 0;
  late ProductLabelTracker _tracker;

  @override
  void initState() {
    super.initState();
    _tracker = ProductLabelTracker.fromProduct(widget.product);
    final totalQty = widget.product.stockQuantity ?? 1;
    final prevQty = widget.previousStock;
    final addedQty = (totalQty - prevQty).clamp(0, totalQty);
    _customQuantity =
        (addedQty > 0 ? addedQty : totalQty).clamp(1, _batchLimit);
    if (_tracker.newLabelsAvailable == 0) _mode = _PrintMode.allLabels;
  }

  int get _allCount => _tracker.existingLabelsCount;

  ({int start, int count}) get _batch => switch (_mode) {
        _PrintMode.newLabels => (
            start: _tracker.nextSequenceNumber,
            count: _tracker.newLabelsAvailable.clamp(0, _batchLimit),
          ),
        _PrintMode.allLabels => (
            start: _tracker.startNumber + _reprintOffset,
            count: (_allCount - _reprintOffset).clamp(0, _batchLimit),
          ),
        _PrintMode.custom => (
            start: _tracker.startNumber,
            count: _customQuantity
          ),
      };

  Future<void> _output({required bool share}) async {
    if (_isBusy) return;
    final batch = _batch;
    final isNew = _mode == _PrintMode.newLabels;
    setState(() => _isBusy = true);
    try {
      // Reserve before output. A cancelled print can reuse exactly this range.
      final result = await ref
          .read(productRepositoryProvider)
          .ensureLabelRange(widget.product.id, batch.start, batch.count);
      if (!mounted) return;
      final serials = result.valueOrNull;
      if (serials == null || serials.length != batch.count) {
        AppSnackbar.error(context, context.l10n.labelsGenerateFailed);
        return;
      }
      final item =
          LabelJobItem(product: widget.product, serialNumbers: serials);
      final output = ref.read(productLabelOutputProvider);
      final completed = share
          ? (await output.shareLabels(item)).status == ShareResultStatus.success
          : await output.printLabels(item);
      if (!completed || !isNew || !mounted) return;

      final next = _tracker.allocateLabels(batch.count).tracker;
      final update = await ref
          .read(productRepositoryProvider)
          .updateLabelSequence(widget.product.id, next.toJson());
      if (!mounted) return;
      if (!update.isSuccess) {
        AppSnackbar.error(context, context.l10n.errorServerTitle);
        return;
      }
      setState(() {
        _tracker = next;
        if (_tracker.newLabelsAvailable == 0) _mode = _PrintMode.allLabels;
      });
    } on Object catch (error, stackTrace) {
      AppLog.error('Product label output failed', error, stackTrace);
      if (mounted) {
        AppSnackbar.error(context, context.l10n.labelsGenerateFailed);
      }
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final totalQty = widget.product.stockQuantity ?? 1;
    final prevQty = widget.previousStock;
    final addedQty = (totalQty - prevQty).clamp(0, totalQty);
    final isRestock = prevQty > 0 && addedQty > 0;

    final newCount = _tracker.newLabelsAvailable;
    final allCount = _allCount;
    final batch = _batch;
    final first = _tracker.formatLabel(batch.start);
    final serialPreview = batch.count == 1
        ? first
        : '$first → ${_tracker.formatLabel(batch.start + batch.count - 1)}';

    return PopScope(
      canPop: !_isBusy,
      child: AbsorbPointer(
        absorbing: _isBusy,
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Spacing.x5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Align(
                  child: Icon(
                    Icons.check_circle_rounded,
                    color: AppColors.success,
                    size: 44,
                  ),
                ),
                const SizedBox(height: Spacing.x4),
                Text(
                  isRestock ? 'Product Restocked!' : l10n.createdTitle,
                  textAlign: TextAlign.center,
                  style: context.textTheme.titleLarge?.copyWith(
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: Spacing.x2),
                Text(
                  isRestock
                      ? 'Added $addedQty new units to stock (Total: $totalQty units).'
                      : l10n.createdBody,
                  textAlign: TextAlign.center,
                  style: context.textTheme.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: Spacing.x4),
                if (_tracker.totalCapacity > 0) ...[
                  Text(
                    'PRINT LABELS',
                    style: context.textTheme.labelSmall?.copyWith(
                      color: AppColors.textSecondary,
                      letterSpacing: 1,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: Spacing.x2),
                  Wrap(
                    spacing: Spacing.x2,
                    runSpacing: Spacing.x2,
                    children: <Widget>[
                      ChoiceChip(
                        label: Text('Print New Labels ($newCount)'),
                        selected: _mode == _PrintMode.newLabels,
                        showCheckmark: false,
                        onSelected: newCount == 0
                            ? null
                            : (_) =>
                                setState(() => _mode = _PrintMode.newLabels),
                      ),
                      ChoiceChip(
                        label: Text('Print All Labels ($allCount)'),
                        selected: _mode == _PrintMode.allLabels,
                        showCheckmark: false,
                        onSelected: allCount == 0
                            ? null
                            : (_) =>
                                setState(() => _mode = _PrintMode.allLabels),
                      ),
                      ChoiceChip(
                        label: const Text('Custom Quantity'),
                        selected: _mode == _PrintMode.custom,
                        showCheckmark: false,
                        onSelected: (_) =>
                            setState(() => _mode = _PrintMode.custom),
                      ),
                    ],
                  ),
                  if (_mode == _PrintMode.allLabels && allCount > _batchLimit)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: MaterialLocalizations.of(context)
                              .previousPageTooltip,
                          icon: const Icon(Icons.chevron_left),
                          onPressed: _reprintOffset == 0
                              ? null
                              : () =>
                                  setState(() => _reprintOffset -= _batchLimit),
                        ),
                        Flexible(
                            child: Text(
                                '${_reprintOffset + 1}–${_reprintOffset + batch.count} / $allCount')),
                        IconButton(
                          tooltip:
                              MaterialLocalizations.of(context).nextPageTooltip,
                          icon: const Icon(Icons.chevron_right),
                          onPressed: _reprintOffset + batch.count >= allCount
                              ? null
                              : () =>
                                  setState(() => _reprintOffset += _batchLimit),
                        ),
                      ],
                    ),
                  if (_mode == _PrintMode.custom) ...<Widget>[
                    const SizedBox(height: Spacing.x3),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        IconButton(
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: _customQuantity > 1
                              ? () => setState(() => _customQuantity--)
                              : null,
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: Spacing.x3),
                          child: Text(
                            '$_customQuantity Labels',
                            style: context.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.add_circle_outline),
                          onPressed: _customQuantity <
                                  _tracker.totalCapacity.clamp(0, _batchLimit)
                              ? () => setState(() => _customQuantity++)
                              : null,
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: Spacing.x4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Spacing.x3,
                      vertical: Spacing.x2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primaryTint,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        const Icon(
                          Icons.qr_code_2_rounded,
                          size: 18,
                          color: AppColors.primaryDark,
                        ),
                        const SizedBox(width: Spacing.x2),
                        Flexible(
                          child: Text(
                            '$serialPreview (${batch.count} labels)',
                            style: context.textTheme.bodySmall?.copyWith(
                              color: AppColors.primaryDark,
                              fontWeight: FontWeight.bold,
                              fontFamily: 'monospace',
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: Spacing.x4),
                  BarcodeBlock(productCode: widget.product.productCode),
                  const SizedBox(height: Spacing.x6),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: AppButton(
                          label: l10n.actionPrint,
                          onPressed: () => _output(share: false),
                          icon: Icons.print_outlined,
                          isLoading: _isBusy,
                        ),
                      ),
                      const SizedBox(width: Spacing.x3),
                      Expanded(
                        child: AppButton(
                          label: l10n.actionShare,
                          onPressed: () => _output(share: true),
                          icon: Icons.ios_share_rounded,
                          variant: AppButtonVariant.secondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: Spacing.x3),
                ],
                AppButton(
                  label: l10n.actionDone,
                  onPressed: () => Navigator.of(context).pop(),
                  variant: AppButtonVariant.text,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
