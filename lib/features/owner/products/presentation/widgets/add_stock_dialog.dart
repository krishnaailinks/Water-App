import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../../core/extensions/build_context_x.dart';
import '../../../../../core/theme/app_colors.dart';
import '../../../../../core/theme/app_spacing.dart';
import '../../../../../core/widgets/app_button.dart';
import '../../../../../core/widgets/app_search_field.dart';
import '../../../../../domain/enums/product_sort.dart';
import '../../../../../domain/models/product.dart';
import '../../../../../domain/models/product_query.dart';
import '../../../labels/data/label_pdf_builder.dart';
import '../../../print_labels/presentation/print_labels_page.dart'
    show productQrLabelsProvider;
import '../../application/add_stock.dart';
import '../../application/product_detail_controller.dart';
import '../../application/product_list_controller.dart';
import 'product_created_sheet.dart' show productLabelOutputProvider;

class AddStockDialog extends ConsumerStatefulWidget {
  const AddStockDialog({super.key});

  static String title(BuildContext context) =>
      Localizations.localeOf(context).languageCode == 'gu'
          ? 'નવો સ્ટોક ઉમેરો'
          : 'Add new stock';

  static Future<void> show(BuildContext context) => showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const AddStockDialog(),
      );

  @override
  ConsumerState<AddStockDialog> createState() => _AddStockDialogState();
}

class _AddStockDialogState extends ConsumerState<AddStockDialog> {
  final _search = TextEditingController();
  final _batch = TextEditingController();
  final _units = TextEditingController();
  final _form = GlobalKey<FormState>();
  Timer? _debounce;
  ProductQuery _query = const ProductQuery(sort: ProductSort.name, pageSize: 5);
  Product? _product;
  StockAddition? _request;
  StockReceipt? _receipt;
  bool _busy = false;
  String? _error;

  bool get _gu => Localizations.localeOf(context).languageCode == 'gu';

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _batch.dispose();
    _units.dispose();
    super.dispose();
  }

  void _filter(String value) {
    _debounce?.cancel();
    setState(() {
      _debounce = Timer(searchDebounce, () {
        setState(() {
          _debounce = null;
          _query = _query.copyWith(searchTerm: value.trim(), page: 0);
        });
      });
    });
  }

  void _choose(Product? product) {
    FocusScope.of(context).unfocus();
    setState(() {
      _product = product;
      _batch.text = product?.productCode ?? '';
      _units.clear();
      _error = null;
      _request = null;
    });
  }

  void _edit(String _) => setState(() {
        final previous = _request;
        if (previous != null &&
            (previous.quantity != StockAddition.validQuantity(_units.text) ||
                previous.batch != _batch.text.trim())) {
          _error = null;
          _request = null;
        }
      });

  Future<void> _save() async {
    if (_busy || _receipt != null || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final product = _product!;
    final request = _request ??= StockAddition(
      productId: product.id,
      batch: _batch.text.trim(),
      quantity: StockAddition.validQuantity(_units.text)!,
    );
    setState(() {
      _busy = true;
      _error = null;
    });

    late StockReceipt receipt;
    try {
      receipt = await ref.read(addStockProvider)(request);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (error) {
          PostgrestException(code: '42501') => _gu
              ? 'સ્ટોક ઉમેરવા માલિકના ખાતાથી લૉગ ઇન કરો.'
              : 'Sign in as the owner to add stock.',
          PostgrestException(code: '23505') => _gu
              ? 'આ લેબલ કોડ વપરાયેલો છે. બીજો બૅચ કોડ પસંદ કરો.'
              : 'This label code is in use. Choose another batch code.',
          _ => _gu
              ? 'સ્ટોક ઉમેરાયો છે કે નહીં તેની ખાતરી થઈ નથી. વિગતો બદલ્યા વગર ફરી પ્રયાસ કરો.'
              : 'Stock update unconfirmed. Retry without changing the details to avoid adding it twice.',
        };
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _receipt = receipt;
      _busy = false;
    });
    // Reload failures are separate from the confirmed stock transaction.
    ref.invalidate(productListControllerProvider);
    ref.invalidate(productDetailControllerProvider(product.id));
    ref.invalidate(productQrLabelsProvider(product.id));
  }

  Future<void> _print() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Print the server-issued strings only. Printing never allocates labels.
      final output = ref.read(productLabelOutputProvider);
      await output.printLabels(
          LabelJobItem(product: _product!, serialNumbers: _receipt!.labels));
    } catch (_) {
      if (mounted) _error = context.l10n.labelsGenerateFailed;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final product = _product;
    final receipt = _receipt;
    return PopScope(
      canPop: !_busy,
      child: Dialog(
        insetPadding: const EdgeInsets.all(Spacing.x4),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Spacing.x5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                    receipt == null
                        ? AddStockDialog.title(context)
                        : _gu
                            ? 'સ્ટોક ઉમેરાઈ ગયો'
                            : 'Stock added',
                    style: context.textTheme.titleLarge),
                const SizedBox(height: Spacing.x4),
                if (product == null)
                  _picker()
                else if (receipt == null)
                  _entry(product)
                else
                  _confirmation(product, receipt),
                if (_error != null) ...[
                  const SizedBox(height: Spacing.x3),
                  Text(_error!,
                      style: const TextStyle(color: AppColors.danger)),
                ],
                const SizedBox(height: Spacing.x4),
                if (receipt != null)
                  AppButton(
                      label: context.l10n.actionPrintLabels,
                      icon: Icons.print_outlined,
                      onPressed: _print,
                      isLoading: _busy)
                else if (product != null)
                  AppButton(
                      label: _error != null
                          ? context.l10n.actionRetry
                          : _gu
                              ? 'સ્ટોક ઉમેરો'
                              : 'Add stock',
                      onPressed: _save,
                      isLoading: _busy),
                TextButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  child: Text(receipt == null
                      ? context.l10n.actionCancel
                      : context.l10n.actionDone),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _picker() {
    final candidates = stockCandidatesProvider(_query);
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSearchField(
          controller: _search,
          hint: l10n.searchProductsHint,
          clearTooltip: l10n.actionClear,
          onChanged: _filter,
        ),
        const SizedBox(height: Spacing.x2),
        if (_debounce != null)
          const LinearProgressIndicator()
        else
          ref.watch(candidates).when(
                loading: () => const LinearProgressIndicator(),
                error: (_, __) => Column(children: [
                  Text(l10n.errorServerTitle),
                  TextButton(
                      onPressed: () => ref.invalidate(candidates),
                      child: Text(l10n.actionRetry)),
                ]),
                data: (page) => Column(children: [
                  if (page.items.isEmpty) Text(l10n.productsNoResultsTitle),
                  for (final p in page.items)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(p.name),
                      subtitle: Text(p.productCode),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _choose(p),
                    ),
                  if (_query.page > 0 || page.hasMore)
                    Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.chevron_left_rounded),
                            tooltip: MaterialLocalizations.of(context)
                                .previousPageTooltip,
                            onPressed: _query.page == 0
                                ? null
                                : () => setState(() => _query =
                                    _query.copyWith(page: _query.page - 1)),
                          ),
                          Text('${_query.page + 1}'),
                          IconButton(
                            icon: const Icon(Icons.chevron_right_rounded),
                            tooltip: MaterialLocalizations.of(context)
                                .nextPageTooltip,
                            onPressed: !page.hasMore
                                ? null
                                : () => setState(() => _query =
                                    _query.copyWith(page: _query.page + 1)),
                          ),
                        ]),
                ]),
              ),
      ],
    );
  }

  Widget _entry(Product product) {
    final qty = StockAddition.validQuantity(_units.text);
    final current = product.stockQuantity ?? 0;
    return Form(
      key: _form,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(product.name),
          subtitle: Text(product.productCode),
          trailing: TextButton(
            onPressed: _busy ? null : () => _choose(null),
            child: Text(_gu ? 'બદલો' : 'Change'),
          ),
        ),
        const SizedBox(height: Spacing.x3),
        TextFormField(
          controller: _batch,
          enabled: !_busy,
          textCapitalization: TextCapitalization.characters,
          decoration:
              InputDecoration(labelText: _gu ? 'બૅચ કોડ' : 'Batch code'),
          onChanged: _edit,
          validator: (value) =>
              StockAddition.validBatch(value ?? '', product.productCode)
                  ? null
                  : _gu
                      ? 'માન્ય બૅચ કોડ દાખલ કરો.'
                      : 'Enter a valid batch code.',
        ),
        const SizedBox(height: Spacing.x4),
        TextFormField(
          controller: _units,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: _gu ? 'ઉમેરવાના નંગ' : 'Quantity to add',
            hintText: '1–1000',
          ),
          onChanged: _edit,
          validator: (value) => StockAddition.validQuantity(value ?? '') != null
              ? null
              : _gu
                  ? '૧ થી ૧૦૦૦ સુધીના નંગ દાખલ કરો.'
                  : 'Enter 1 to 1,000 units.',
        ),
        const SizedBox(height: Spacing.x4),
        Container(
          padding: const EdgeInsets.all(Spacing.x3),
          decoration: BoxDecoration(
              color: AppColors.primaryTint,
              borderRadius: BorderRadius.circular(12)),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_gu ? 'હાલનો સ્ટોક · $current' : 'Current stock · $current'),
            if (qty != null)
              Text('$current + $qty = ${current + qty}',
                  style: context.textTheme.titleMedium
                      ?.copyWith(color: AppColors.primaryDark)),
          ]),
        ),
        const SizedBox(height: Spacing.x2),
        Text(
            _gu
                ? 'અગાઉનાં લેબલ અને પ્રોડક્ટ કોડ બદલાશે નહીં.'
                : 'Existing labels and the product code stay the same.',
            style: context.textTheme.bodySmall),
      ]),
    );
  }

  Widget _confirmation(Product product, StockReceipt receipt) {
    final labels = receipt.labels;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(product.name, style: context.textTheme.titleMedium),
        const SizedBox(height: Spacing.x2),
        Text(_gu
            ? 'ઉમેરેલા નંગ · ${labels.length}'
            : 'Units added · ${labels.length}'),
        Text(_gu
            ? 'કુલ સ્ટોક · ${receipt.stock}'
            : 'New stock · ${receipt.stock}'),
        const Divider(height: Spacing.x6),
        Text(_gu ? 'નવાં QR લેબલ' : 'New QR labels',
            style: context.textTheme.labelLarge),
        const SizedBox(height: Spacing.x1),
        SelectableText(labels.first, style: context.textTheme.titleSmall),
        if (labels.length > 1) ...[
          Text(_gu ? 'થી' : 'to'),
          SelectableText(labels.last, style: context.textTheme.titleSmall),
        ],
      ],
    );
  }
}
