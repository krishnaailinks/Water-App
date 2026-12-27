import 'package:flutter/material.dart';

import '../../../../../core/errors/result.dart';
import '../../../../../domain/repositories/product_registration_repository.dart';
import '../../../../../domain/repositories/unit_label_resolver.dart';

bool _gu(BuildContext context) =>
    Localizations.localeOf(context).languageCode == 'gu';

String unitInputHelp(BuildContext context) => _gu(context)
    ? 'QR સ્કૅન કરો અથવા આખો સિરિયલ નંબર, પ્રોડક્ટ કોડ કે છેલ્લા અંક (જેમ કે 001) લખો.'
    : 'Scan the QR or enter the full serial, product code or last digits (e.g. 001).';

String unitInputLabel(BuildContext context) =>
    _gu(context) ? 'સિરિયલ નંબર અથવા કોડ' : 'Serial number or code';

/// The caller must check its request ID again after the sheet closes.
/// A null success means the user dismissed the picker or changed the field.
Future<Result<String?>> resolveUnitInput(
  BuildContext context,
  ProductRegistrationRepository repository,
  String input, {
  required bool Function() isCurrent,
}) async {
  final code = input.trim().toUpperCase();
  if (repository is! UnitLabelResolver) return Success(code);
  final lookup =
      await (repository as UnitLabelResolver).resolveUnitLabels(code);
  if (!context.mounted || !isCurrent()) return const Success(null);
  if (lookup.failureOrNull case final failure?) return ResultFailure(failure);
  final labels = lookup.valueOrNull!;
  // If there are no allocated labels, keep legacy exact lookups available.
  if (labels.isEmpty) return Success(code);
  for (final label in labels) {
    if (label.serial == code) return Success(label.serial);
  }
  if (labels.length == 1 && labels.single.productCode.toUpperCase() != code) {
    return Success(labels.single.serial);
  }
  FocusScope.of(context).unfocus();
  final serial = await showModalBottomSheet<String>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (_) => _LabelPicker(labels: labels),
  );
  return Success(serial);
}

class _LabelPicker extends StatefulWidget {
  const _LabelPicker({required this.labels});

  final List<UnitLabel> labels;

  @override
  State<_LabelPicker> createState() => _LabelPickerState();
}

class _LabelPickerState extends State<_LabelPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final gu = _gu(context);
    final labels = widget.labels
        .where((label) => [label.serial, label.productName, label.productCode]
            .any((value) => value.toLowerCase().contains(_query)))
        .toList();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .88,
        child: SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 8, 8),
              child: Row(children: [
                Expanded(
                    child: Text(gu ? 'યુનિટ પસંદ કરો' : 'Choose a unit',
                        style: Theme.of(context).textTheme.titleLarge)),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  tooltip: gu ? 'કોડ બદલો' : 'Change code',
                  icon: const Icon(Icons.close),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                onChanged: (s) =>
                    setState(() => _query = s.trim().toLowerCase()),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  labelText: gu
                      ? 'નામ, કોડ કે સિરિયલથી શોધો'
                      : 'Filter by name, code or serial',
                ),
              ),
            ),
            if (widget.labels.length >= 100)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(gu
                    ? 'પહેલાં 100 પરિણામો છે. બાકીનાં માટે પાછા જઈ આખો સિરિયલ નંબર લખો.'
                    : 'Showing the first 100 matches. Go back and enter a longer code for other units.'),
              ),
            Expanded(
              child: labels.isEmpty
                  ? Center(
                      child: Text(
                          gu ? 'કોઈ મેળ મળ્યો નથી' : 'No matches in this list'))
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      itemCount: labels.length,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, index) {
                        final label = labels[index];
                        return ListTile(
                          title: Text(label.serial),
                          subtitle: Text([
                            label.productName,
                            label.productCode,
                            if (label.registered)
                              gu ? 'નોંધાયેલ' : 'Already registered',
                          ].join(' · ')),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.pop(context, label.serial),
                        );
                      },
                    ),
            ),
          ]),
        ),
      ),
    );
  }
}
