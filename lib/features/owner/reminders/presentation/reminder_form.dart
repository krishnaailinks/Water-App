import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/extensions/build_context_x.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/app_snackbar.dart';
import '../../../../domain/models/product_lookup.dart';
import '../data/reminder_repository.dart';
import '../domain/replacement_reminder.dart';
import 'reminder_messages.dart';

/// Shares one editor between manual reminders and registered purchases.
Future<bool> showReminderForm(
  BuildContext context, {
  ProductLookup? purchase,
  ReplacementReminder? existing,
  bool filterOnly = false,
  String? initialPart,
}) async {
  if (filterOnly && (purchase?.registration == null || existing != null)) {
    return false;
  }
  final saved = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _ReminderForm(
        purchase: purchase,
        existing: existing,
        filterOnly: filterOnly,
        initialPart: initialPart,
      ),
    ),
  );
  if (saved == true && context.mounted) {
    AppSnackbar.success(context, context.l10n.reminderSaved);
  }
  return saved ?? false;
}

class _ReminderForm extends ConsumerStatefulWidget {
  const _ReminderForm(
      {this.purchase,
      this.existing,
      required this.filterOnly,
      this.initialPart});

  final ProductLookup? purchase;
  final ReplacementReminder? existing;
  final bool filterOnly;
  final String? initialPart;

  @override
  ConsumerState<_ReminderForm> createState() => _ReminderFormState();
}

class _ReminderFormState extends ConsumerState<_ReminderForm> {
  final _form = GlobalKey<FormState>();
  final _scheduleKey = GlobalKey();
  final _consentKey = GlobalKey();
  late final TextEditingController _name, _phone, _product, _part;
  DateTime? _day;
  TimeOfDay? _time;
  bool _consent = false;
  bool _attempted = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final current = widget.existing;
    final registration = widget.purchase?.registration;
    _name = TextEditingController(
        text: current?.customerName ?? registration?.customerName);
    _phone = TextEditingController(
        text: current?.phone ?? registration?.customerPhone);
    _product = TextEditingController(
        text: current?.product ?? widget.purchase?.productName);
    _part = TextEditingController(
        text:
            widget.filterOnly ? 'Filter' : current?.part ?? widget.initialPart);
    if (current != null) {
      final clock = indiaClock(current.scheduledAt);
      _day = DateTime(clock.year, clock.month, clock.day);
      _time = TimeOfDay.fromDateTime(clock);
    }
    // Reconfirm for each edit, especially after a change of recipient.
  }

  @override
  void dispose() {
    for (final controller in [_name, _phone, _product, _part]) {
      controller.dispose();
    }
    super.dispose();
  }

  DateTime? get _sendAt {
    final day = _day;
    final time = _time;
    if (day == null || time == null) return null;
    return indiaSendInstant(day, time.hour, time.minute);
  }

  Future<void> _pickDate() async {
    FocusScope.of(context).unfocus();
    final now = indiaClock(DateTime.now());
    final today = DateTime(now.year, now.month, now.day);
    final last = DateTime(now.year + 10, now.month, now.day);
    final day = _day;
    final picked = await showDatePicker(
      context: context,
      firstDate: today,
      currentDate: today,
      lastDate: last,
      initialDate: day != null && !day.isBefore(today) && !day.isAfter(last)
          ? day
          : today,
    );
    if (mounted && picked != null && picked != _day) {
      setState(() {
        _day = picked;
        _consent = false;
      });
    }
  }

  Future<void> _pickTime() async {
    FocusScope.of(context).unfocus();
    final picked = await showTimePicker(
      context: context,
      initialTime: _time ?? const TimeOfDay(hour: 10, minute: 0),
    );
    if (mounted && picked != null && picked != _time) {
      setState(() {
        _time = picked;
        _consent = false;
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _attempted = true;
      _error = null;
    });
    final invalid = _form.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      await Scrollable.ensureVisible(invalid.first.context, alignment: 0.25);
      return;
    }
    final sendAt = _sendAt;
    final invalidTime = sendAt == null || !sendAt.isAfter(DateTime.now());
    if (invalidTime || !_consent) {
      final section = invalidTime ? _scheduleKey : _consentKey;
      await WidgetsBinding.instance.endOfFrame;
      final target = section.currentContext;
      if (mounted && target != null) {
        await Scrollable.ensureVisible(target, alignment: 0.5);
      }
      return;
    }
    setState(() => _saving = true);
    try {
      final reminder = ReplacementReminder(
        id: widget.existing?.id,
        registrationId: widget.existing?.registrationId ??
            widget.purchase?.registration?.id,
        customerName: _name.text.trim(),
        phone: _phone.text,
        product: _product.text.trim(),
        part: _part.text.trim(),
        scheduledAt: sendAt,
        optIn: _consent,
      );
      final repo = ref.read(reminderRepositoryProvider);
      if (widget.filterOnly) {
        await repo.scheduleFilter(reminder, widget.purchase!.productId);
      } else {
        await repo.save(reminder);
      }
      if (!mounted) return;
      ref.invalidate(remindersProvider);
      Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (!mounted) return;
      ref.invalidate(remindersProvider);
      setState(() {
        _saving = false;
        _error = reminderError(context, error,
            writing: true, filterOnly: widget.filterOnly);
      });
    }
  }

  bool get _linked =>
      widget.purchase?.registration != null ||
      widget.existing?.registrationId != null;

  Widget _presets(DateTime? installation) {
    final l = context.l10n;
    final now = DateTime.now();
    final start = installation ?? indiaClock(now);
    final choices = <int, DateTime>{
      for (final months in const [1, 2, 3, 6, 12, 24])
        months: replacementDay(start, months)
    }..removeWhere((_, day) => !indiaSendInstant(day, 10, 0).isAfter(now));
    if (choices.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
            installation == null
                ? l.reminderFromToday
                : l.reminderAfterInstallation,
            style: context.textTheme.labelLarge),
        const SizedBox(height: Spacing.x1),
        Wrap(
          spacing: Spacing.x2,
          children: [
            for (final choice in choices.entries)
              ChoiceChip(
                label: Text(choice.key == 24
                    ? l.reminderTwoYears
                    : l.reminderPreset(choice.key)),
                selected: _day == choice.value &&
                    _time == const TimeOfDay(hour: 10, minute: 0),
                showCheckmark: false,
                onSelected: (_) => setState(() {
                  _day = choice.value;
                  _time = const TimeOfDay(hour: 10, minute: 0);
                  _consent = false;
                }),
              ),
          ],
        ),
        const Divider(height: Spacing.x5),
      ],
    );
  }

  Widget _field(TextEditingController controller, String label, IconData icon) {
    final isPhone = controller == _phone;
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(bottom: Spacing.x4),
      child: TextFormField(
        controller: controller,
        readOnly: _linked && (controller == _name || isPhone),
        keyboardType: isPhone ? TextInputType.phone : TextInputType.text,
        textInputAction:
            controller == _part ? TextInputAction.done : TextInputAction.next,
        decoration: InputDecoration(
          prefixIcon: Icon(icon),
          labelText: label,
          hintText: isPhone ? l.hintPhone : null,
          errorMaxLines: 3,
        ),
        onChanged: (_) {
          if (_consent) setState(() => _consent = false);
        },
        validator: (value) {
          if (value == null || value.trim().isEmpty)
            return l.validationRequired(label);
          if (isPhone) {
            return whatsappMobile(value) == null ? l.reminderPhoneError : null;
          }
          return validReminderText(value) ? null : l.reminderTextError;
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final material = MaterialLocalizations.of(context);
    final editing = widget.existing != null;
    final purchase = widget.purchase;
    final errorStyle =
        context.textTheme.bodySmall?.copyWith(color: context.colors.error);
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
            title: Text(widget.filterOnly
                ? l.reminderFilterTitle
                : editing
                    ? l.reminderEdit
                    : l.reminderNew)),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: AbsorbPointer(
                absorbing: _saving,
                child: SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.all(Spacing.x4),
                  child: Form(
                    key: _form,
                    autovalidateMode: _attempted
                        ? AutovalidateMode.onUserInteraction
                        : AutovalidateMode.disabled,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (purchase != null) ...[
                          AppCard(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(Icons.water_drop_outlined,
                                    color: context.colors.primary),
                                const SizedBox(width: Spacing.x3),
                                Expanded(
                                    child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (widget.filterOnly)
                                      Text(_product.text,
                                          style: context.textTheme.titleMedium),
                                    Text(purchase.serialNumber,
                                        style: context.textTheme.labelLarge),
                                    if (widget.filterOnly) ...[
                                      const Divider(height: Spacing.x5),
                                      Text(_name.text,
                                          style: context.textTheme.bodyLarge),
                                      Text(_phone.text),
                                    ],
                                  ],
                                )),
                              ],
                            ),
                          ),
                          const SizedBox(height: Spacing.x4),
                        ],
                        if (!widget.filterOnly) ...[
                          _field(_name, l.warrantyLabelCustomerName,
                              Icons.person_outline),
                          _field(
                              _phone, l.reminderMobile, Icons.phone_outlined),
                          if (_linked)
                            Padding(
                              padding:
                                  const EdgeInsets.only(bottom: Spacing.x4),
                              child: Text(l.reminderContactHelp,
                                  style: context.textTheme.bodySmall),
                            ),
                          _field(_product, l.fieldProductName,
                              Icons.water_drop_outlined),
                          _field(_part, l.reminderPart, Icons.build_outlined),
                          Wrap(
                            spacing: Spacing.x2,
                            children: [
                              for (final label in [
                                l.reminderFilter,
                                l.reminderNozzle
                              ])
                                ActionChip(
                                  label: Text(label),
                                  onPressed: () => setState(() {
                                    _part.text = label;
                                    _consent = false;
                                  }),
                                ),
                            ],
                          ),
                          const SizedBox(height: Spacing.x4),
                        ],
                        AppCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(l.reminderSchedule,
                                  style: context.textTheme.titleMedium),
                              Text(l.reminderTimeZone,
                                  style: context.textTheme.bodySmall),
                              const SizedBox(height: Spacing.x3),
                              _presets(
                                  purchase?.registration?.installationDate),
                              Wrap(
                                key: _scheduleKey,
                                spacing: Spacing.x2,
                                children: [
                                  TextButton.icon(
                                    onPressed: _pickDate,
                                    icon: const Icon(
                                        Icons.calendar_today_outlined),
                                    label: Text(_day == null
                                        ? l.reminderDate
                                        : material.formatShortDate(_day!)),
                                  ),
                                  TextButton.icon(
                                    onPressed: _pickTime,
                                    icon: const Icon(Icons.schedule),
                                    label: Text(_time?.format(context) ??
                                        l.reminderTime),
                                  ),
                                ],
                              ),
                              if (_attempted &&
                                  _sendAt?.isAfter(DateTime.now()) != true)
                                Semantics(
                                    liveRegion: true,
                                    child: Text(l.reminderFuture,
                                        style: errorStyle)),
                              const SizedBox(height: Spacing.x2),
                              Text(l.reminderAutomation,
                                  style: context.textTheme.bodySmall?.copyWith(
                                      color: context.colors.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        CheckboxListTile(
                          key: _consentKey,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _consent,
                          title: Text(l.reminderConsent,
                              style: context.textTheme.bodyMedium),
                          onChanged: (value) =>
                              setState(() => _consent = value == true),
                        ),
                        if (_attempted && !_consent)
                          Semantics(
                              liveRegion: true,
                              child: Text(l.reminderConsentError,
                                  style: errorStyle)),
                        if (_error != null)
                          Semantics(
                              liveRegion: true,
                              child: Text(_error!, style: errorStyle)),
                        const SizedBox(height: Spacing.x3),
                        AppButton(
                          label: editing ? l.actionSave : l.reminderSave,
                          icon: Icons.notifications_active_outlined,
                          isLoading: _saving,
                          onPressed: _save,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
