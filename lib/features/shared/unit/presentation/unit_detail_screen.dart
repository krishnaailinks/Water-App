import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/errors/app_failure.dart';
import '../../../../core/extensions/build_context_x.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/app_badge.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../../core/widgets/app_error_state.dart';
import '../../../../core/widgets/app_skeleton.dart';
import '../../../../core/widgets/app_snackbar.dart';
import '../../../../data/repositories/supabase_product_registration_repository.dart';
import '../../../../domain/enums/user_role.dart';
import '../../../../domain/models/product_lookup.dart';
import '../../../auth/application/session_controller.dart';
import 'registration_reminder.dart';

/// Screen displaying product and warranty details for a scanned product barcode.
class UnitDetailScreen extends ConsumerWidget {
  /// Creates the product detail screen.
  const UnitDetailScreen({
    required this.serialNumber,
    super.key,
  });

  /// The product barcode scanned or looked up.
  final String serialNumber;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final unitAsync = ref.watch(_unitProvider(serialNumber));
    final session = ref.watch(sessionControllerProvider).asData?.value;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.unitDetailsTitle),
      ),
      body: unitAsync.when(
        loading: () => const _UnitDetailSkeleton(),
        error: (Object error, StackTrace stackTrace) => AppErrorState(
          failure: error is AppFailure
              ? error
              : UnexpectedFailure(cause: error, stackTrace: stackTrace),
          onRetry: () => ref.invalidate(_unitProvider(serialNumber)),
        ),
        data: (ProductLookup? unit) {
          if (unit == null) {
            return AppEmptyState(
              icon: Icons.qr_code_scanner_rounded,
              title: l10n.unitNotFoundTitle,
              message: l10n.unitNotFoundBody,
              actionLabel: l10n.actionClose,
              onAction: () => context.pop(),
            );
          }

          final role = reminderRole(session, unit);
          final canRegister = unit.registration == null &&
              unit.status == 'available' &&
              session is SessionSignedIn &&
              session.profile.isApproved &&
              (session.profile.role == UserRole.owner ||
                  session.profile.role == UserRole.wholesaler);
          return SingleChildScrollView(
            padding: const EdgeInsets.all(Spacing.x4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // Product Summary Header
                _ProductHeaderCard(unit: unit),
                const SizedBox(height: Spacing.x4),

                // Product Information
                _MachineDetailsCard(unit: unit),
                const SizedBox(height: Spacing.x4),

                // Warranty Status & Details
                _WarrantyDetailsCard(unit: unit),
                const SizedBox(height: Spacing.x6),

                if (canRegister) ...[
                  AppButton(
                    label: l10n.registerPurchase,
                    icon: Icons.app_registration_rounded,
                    onPressed: () async {
                      final route = Uri(
                          path: AppRoutes.productRegistration,
                          queryParameters: {'serialNumber': unit.serialNumber});
                      final saved =
                          await context.push<ProductLookup>(route.toString());
                      if (context.mounted && saved != null) {
                        ref.invalidate(_unitProvider(serialNumber));
                      }
                    },
                  ),
                  const SizedBox(height: Spacing.x3),
                ] else if (role != null) ...[
                  RegistrationReminderButton(purchase: unit, role: role),
                  const SizedBox(height: Spacing.x3),
                ],
                AppButton(
                  variant: canRegister || role != null
                      ? AppButtonVariant.secondary
                      : AppButtonVariant.primary,
                  label: l10n.unitActionRaiseComplaint,
                  icon: Icons.report_problem_outlined,
                  onPressed: () {
                    context.push(
                      '/complaint/new?unitId=${unit.productId}&reference=${Uri.encodeComponent(unit.serialNumber)}',
                    );
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

final _unitProvider = FutureProvider.autoDispose
    .family<ProductLookup?, String>((ref, barcode) async {
  final repository = ref.watch(productRegistrationRepositoryProvider);
  final result = await repository.findProductByBarcode(barcode);
  return result.fold(
    onSuccess: (unit) => unit,
    onFailure: (failure) => throw failure,
  );
});

class _ProductHeaderCard extends StatelessWidget {
  const _ProductHeaderCard({required this.unit});

  final ProductLookup unit;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(Spacing.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(Spacing.x3),
                decoration: const BoxDecoration(
                  color: AppColors.primaryTint,
                  borderRadius: AppRadius.cardAll,
                ),
                child: const Icon(
                  Icons.water_drop_rounded,
                  color: AppColors.primary,
                  size: 28,
                ),
              ),
              const SizedBox(width: Spacing.x3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      unit.productName,
                      style: context.textTheme.titleMedium?.copyWith(
                        color: AppColors.ink,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (unit.modelNumber != null &&
                        unit.modelNumber!.isNotEmpty)
                      Text(
                        'Model: ${unit.modelNumber}',
                        style: context.textTheme.bodySmall?.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    const SizedBox(height: Spacing.x2),
                    AppBadge(label: unit.category.name.toUpperCase()),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MachineDetailsCard extends StatelessWidget {
  const _MachineDetailsCard({required this.unit});

  final ProductLookup unit;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    return AppCard(
      padding: const EdgeInsets.all(Spacing.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            l10n.unitSectionMachineTitle,
            style: context.textTheme.titleSmall?.copyWith(
              color: AppColors.ink,
              fontWeight: FontWeight.bold,
            ),
          ),
          const Divider(height: Spacing.x5),
          _DetailRow(
            label: l10n.unitLabelSerialNumber,
            value: unit.serialNumber,
            trailingIcon: Icons.copy_rounded,
            onTrailingTap: () {
              Clipboard.setData(ClipboardData(text: unit.serialNumber));
              AppSnackbar.show(context, l10n.unitSerialCopied);
            },
          ),
          const SizedBox(height: Spacing.x3),
          _DetailRow(
            label: l10n.unitLabelManufacturedAt,
            value:
                '${unit.manufacturedAt.day}/${unit.manufacturedAt.month}/${unit.manufacturedAt.year}',
          ),
        ],
      ),
    );
  }
}

class _WarrantyDetailsCard extends StatelessWidget {
  const _WarrantyDetailsCard({required this.unit});

  final ProductLookup unit;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final reg = unit.registration;
    final defaultMonths = unit.defaultWarrantyMonths ?? 12;

    return AppCard(
      padding: const EdgeInsets.all(Spacing.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: Spacing.x2,
            runSpacing: Spacing.x2,
            alignment: WrapAlignment.spaceBetween,
            children: <Widget>[
              Text(
                l10n.unitSectionWarrantyTitle,
                style: context.textTheme.titleSmall?.copyWith(
                  color: AppColors.ink,
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (reg != null)
                AppBadge(
                  label: reg.isExpired
                      ? l10n.warrantyStatusExpired
                      : l10n.warrantyStatusActive,
                  tone: reg.isExpired
                      ? AppBadgeTone.danger
                      : AppBadgeTone.success,
                )
              else if (unit.status != 'registered')
                AppBadge(
                  label: l10n.warrantyStatusUnactivated,
                  tone: AppBadgeTone.warning,
                ),
            ],
          ),
          const Divider(height: Spacing.x5),
          _DetailRow(
            label: l10n.warrantyLabelStandardCoverage,
            value: '$defaultMonths ${l10n.unitMonths}',
          ),
          if (reg != null) ...<Widget>[
            const SizedBox(height: Spacing.x3),
            _DetailRow(
              label: l10n.warrantyLabelCustomerName,
              value: reg.customerName ?? 'N/A',
            ),
            const SizedBox(height: Spacing.x3),
            _DetailRow(
              label: l10n.warrantyLabelCustomerPhone,
              value: reg.customerPhone ?? 'N/A',
            ),
            const SizedBox(height: Spacing.x3),
            _DetailRow(
              label: l10n.warrantyLabelInstallationDate,
              value:
                  '${reg.installationDate.day}/${reg.installationDate.month}/${reg.installationDate.year}',
            ),
            const SizedBox(height: Spacing.x3),
            _DetailRow(
              label: l10n.warrantyLabelEndDate,
              value:
                  '${reg.warrantyEndDate.day}/${reg.warrantyEndDate.month}/${reg.warrantyEndDate.year}',
            ),
            if (reg.invoiceNumber != null &&
                reg.invoiceNumber!.isNotEmpty) ...<Widget>[
              const SizedBox(height: Spacing.x3),
              _DetailRow(
                label: l10n.warrantyLabelInvoiceNumber,
                value: reg.invoiceNumber!,
              ),
            ],
          ] else if (unit.status != 'registered') ...<Widget>[
            const SizedBox(height: Spacing.x3),
            Text(
              l10n.warrantyUnactivatedHelp,
              style: context.textTheme.bodySmall?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.trailingIcon,
    this.onTrailingTap,
  });

  final String label;
  final String value;
  final IconData? trailingIcon;
  final VoidCallback? onTrailingTap;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(label,
                style: context.textTheme.bodySmall?.copyWith(
                  color: AppColors.textSecondary,
                )),
            Text(
              value,
              style: context.textTheme.bodyMedium?.copyWith(
                color: AppColors.ink,
                fontWeight: FontWeight.bold,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        )),
        if (trailingIcon != null)
          IconButton(
            tooltip: context.l10n.actionCopy,
            onPressed: onTrailingTap,
            icon: Icon(trailingIcon, size: 20, color: AppColors.primary),
          ),
      ],
    );
  }
}

class _UnitDetailSkeleton extends StatelessWidget {
  const _UnitDetailSkeleton();

  @override
  Widget build(BuildContext context) {
    return const AppShimmer(
      child: Padding(
        padding: EdgeInsets.all(Spacing.x4),
        child: Column(
          children: <Widget>[
            AppSkeleton(height: 90, borderRadius: AppRadius.cardAll),
            SizedBox(height: Spacing.x4),
            AppSkeleton(height: 120, borderRadius: AppRadius.cardAll),
            SizedBox(height: Spacing.x4),
            AppSkeleton(height: 160, borderRadius: AppRadius.cardAll),
          ],
        ),
      ),
    );
  }
}
