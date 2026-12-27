import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/extensions/build_context_x.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/utils/formatters.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../../core/widgets/app_search_field.dart';
import '../../../../data/repositories/dealer_prices.dart';
import '../../../auth/application/session_controller.dart';
import 'widgets/catalogue_image.dart';

/// A private, online-only list with no links to customer sharing or quotations.
class DealerPricesScreen extends ConsumerStatefulWidget {
  const DealerPricesScreen({required this.dealer, super.key});

  final DealerIdentity dealer;

  @override
  ConsumerState<DealerPricesScreen> createState() => _DealerPricesScreenState();
}

class _DealerPricesScreenState extends ConsumerState<DealerPricesScreen> {
  final _search = TextEditingController();
  String _term = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final session = ref.watch(sessionControllerProvider);
    if (session.isLoading ||
        approvedDealer(session.asData?.value) != widget.dealer) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.accountTitle)),
        body: AppEmptyState(
          icon: Icons.lock_outline_rounded,
          title: l10n.loginTitle,
          message: l10n.privatePricesUnavailable,
        ),
      );
    }
    final provider = dealerPricesProvider(widget.dealer);
    final prices = ref.watch(provider);
    void reload() => ref.invalidate(provider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.dealerMyPrices),
        actions: [
          IconButton(
            onPressed: prices.isLoading ? null : reload,
            icon: const Icon(Icons.refresh_rounded),
            tooltip: l10n.actionRefresh,
          ),
        ],
      ),
      body: SafeArea(
        // Keep search reachable with large type or a landscape keyboard.
        child: CustomScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(Spacing.x4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.lock_outline_rounded,
                            color: AppColors.primary, size: 20),
                        const SizedBox(width: Spacing.x2),
                        Expanded(
                          child: Text(
                            l10n.privateWholesalePrices,
                            style: context.textTheme.titleMedium,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: Spacing.x1),
                    Text(l10n.privatePricesHint,
                        style: context.textTheme.bodySmall?.copyWith(
                          color: AppColors.textSecondary,
                        )),
                    const SizedBox(height: Spacing.x3),
                    AppSearchField(
                      controller: _search,
                      hint: l10n.catalogueSearchHint,
                      clearTooltip: l10n.actionClear,
                      onChanged: (value) =>
                          setState(() => _term = value.trim().toLowerCase()),
                    ),
                  ],
                ),
              ),
            ),
            prices.when(
              skipLoadingOnRefresh: false,
              loading: () => const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (_, __) => SliverFillRemaining(
                hasScrollBody: false,
                child: AppEmptyState(
                  icon: Icons.cloud_off_outlined,
                  title: l10n.dealerMyPrices,
                  message: l10n.privatePricesLoadError,
                  actionLabel: l10n.actionRetry,
                  onAction: reload,
                ),
              ),
              data: _list,
            ),
          ],
        ),
      ),
    );
  }

  Widget _list(List<DealerPrice> prices) {
    final l10n = context.l10n;
    final results = prices.where((p) {
      return p.code.toLowerCase().contains(_term) ||
          p.name.toLowerCase().contains(_term) ||
          (p.model?.toLowerCase().contains(_term) ?? false);
    }).toList();
    if (results.isEmpty) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: AppEmptyState(
          icon: Icons.search_off_rounded,
          title: prices.isEmpty
              ? l10n.catalogueEmptyTitle
              : l10n.catalogueNoResultsTitle,
          message: prices.isEmpty
              ? l10n.catalogueEmptyBody
              : l10n.catalogueNoResultsBody,
        ),
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(Spacing.x4, 0, Spacing.x4, Spacing.x4),
      sliver: SliverList.separated(
        itemCount: results.length,
        separatorBuilder: (_, __) => const SizedBox(height: Spacing.x2),
        itemBuilder: (context, index) => _PriceCard(
          key: ValueKey(results[index].code),
          item: results[index],
        ),
      ),
    );
  }
}

class _PriceCard extends StatelessWidget {
  const _PriceCard({required this.item, super.key});

  final DealerPrice item;

  @override
  Widget build(BuildContext context) {
    final model = item.model?.trim() ?? '';
    final path = item.primaryImagePath?.trim() ?? '';
    return MergeSemantics(
      child: AppCard(
        padding: const EdgeInsets.all(Spacing.x3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            ExcludeSemantics(
              child: ClipRRect(
                borderRadius: AppRadius.controlAll,
                child: SizedBox(
                  width: 80,
                  height: 72,
                  child: CatalogueImage(
                    storagePath: path.isEmpty ? null : path,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
            const SizedBox(width: Spacing.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name, style: context.textTheme.titleSmall),
                  const SizedBox(height: Spacing.x1),
                  Text(
                    [item.code, if (model.isNotEmpty) model].join(' · '),
                    style: context.textTheme.bodySmall
                        ?.copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: Spacing.x2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      AppFormat.rupees(item.price),
                      maxLines: 1,
                      style: context.textTheme.titleMedium?.copyWith(
                        color: AppColors.primaryDark,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
