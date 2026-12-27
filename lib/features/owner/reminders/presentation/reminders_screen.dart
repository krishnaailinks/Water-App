import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/extensions/build_context_x.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/app_badge.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/app_empty_state.dart';
import '../../../../core/widgets/app_snackbar.dart';
import '../data/reminder_repository.dart';
import '../domain/replacement_reminder.dart';
import 'reminder_form.dart';
import 'reminder_messages.dart';

enum _Group { all, upcoming, attention, history }

class RemindersScreen extends ConsumerStatefulWidget {
  const RemindersScreen({super.key});

  @override
  ConsumerState<RemindersScreen> createState() => _RemindersScreenState();
}

class _RemindersScreenState extends ConsumerState<RemindersScreen> {
  final _search = TextEditingController();
  _Group _group = _Group.all;
  bool _busy = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _refresh() => ref.invalidate(remindersProvider);

  Future<void> _edit([ReplacementReminder? reminder]) async {
    final saved = await showReminderForm(context, existing: reminder);
    if (mounted && saved) {
      setState(() {
        _group = _Group.all;
        _search.clear();
      });
    }
  }

  Future<void> _cancel(ReplacementReminder reminder) async {
    final l = context.l10n;
    bool all = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (_, update) => AlertDialog(
          scrollable: true,
          title: Text(l.reminderCancelTitle),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${reminder.customerName} · ${reminder.phone}'),
              Text('${reminder.product} · ${reminder.part}'),
              Text(_formatSchedule(context, reminder)),
              CheckboxListTile(
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                title: Text(l.reminderCancelAll),
                value: all,
                onChanged: (value) => update(() => all = value == true),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(l.reminderKeep)),
            TextButton(
              onPressed: () => Navigator.pop(dialog, true),
              style:
                  TextButton.styleFrom(foregroundColor: context.colors.error),
              child:
                  Text(all ? l.reminderCancelAllConfirm : l.reminderCancelOne),
            ),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _busy = true);
    try {
      final repo = ref.read(reminderRepositoryProvider);
      if (all) {
        final count = await repo.cancelForPhone(reminder.phone);
        if (mounted) {
          if (count == 0) {
            AppSnackbar.error(context, l.reminderChanged);
          } else {
            AppSnackbar.success(context, '${l.reminderCancelDone} ($count)');
          }
        }
      } else {
        await repo.cancel(reminder.id!);
        if (mounted) AppSnackbar.success(context, l.reminderCancelOneDone);
      }
    } on Object catch (error) {
      if (mounted) {
        AppSnackbar.error(
            context, reminderError(context, error, writing: true));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _refresh();
      }
    }
  }

  Widget _list(List<ReplacementReminder> rows) {
    final l = context.l10n;
    if (rows.isEmpty) {
      return AppEmptyState(
        icon: Icons.notifications_none_outlined,
        title: l.reminderEmpty,
        message: l.reminderEmptyHint,
      );
    }
    final now = DateTime.now();
    final filtered = rows.where((row) {
      if (!row.matches(_search.text)) return false;
      return switch (_group) {
        _Group.all => true,
        _Group.upcoming => row.status == ReminderStatus.pending ||
            row.status == ReminderStatus.sending,
        _Group.attention => row.status == ReminderStatus.failed ||
            row.status == ReminderStatus.unknown ||
            row.overdue(now),
        _Group.history => row.status == ReminderStatus.sent ||
            row.status == ReminderStatus.cancelled,
      };
    }).toList();
    return Column(
      children: [
        Padding(
          padding:
              const EdgeInsets.fromLTRB(Spacing.x4, Spacing.x4, Spacing.x4, 0),
          child: TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: l.reminderSearch,
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: l.actionClear,
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(_search.clear),
                    ),
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(
              horizontal: Spacing.x4, vertical: Spacing.x2),
          child: Row(
            children: [
              for (final group in _Group.values)
                Padding(
                  padding: const EdgeInsets.only(right: Spacing.x2),
                  child: ChoiceChip(
                    selected: _group == group,
                    label: Text(switch (group) {
                      _Group.all => l.directorySegmentAll,
                      _Group.upcoming => l.reminderActive,
                      _Group.attention => l.reminderAttention,
                      _Group.history => l.reminderHistory,
                    }),
                    onSelected: (_) => setState(() => _group = group),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? AppEmptyState(
                  icon: Icons.search_off,
                  title: l.reminderNoMatch,
                  message: l.reminderNoMatchHint)
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(
                      Spacing.x4, 0, Spacing.x4, Spacing.x10 * 3),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) =>
                      const SizedBox(height: Spacing.x3),
                  itemBuilder: (_, index) {
                    final row = filtered[index];
                    final (label, tone) = switch (row.status) {
                      ReminderStatus.pending when row.overdue(now) => (
                          l.reminderLate,
                          AppBadgeTone.warning
                        ),
                      ReminderStatus.pending => (
                          l.reminderPending,
                          AppBadgeTone.info
                        ),
                      ReminderStatus.sending => (
                          l.reminderSending,
                          AppBadgeTone.info
                        ),
                      ReminderStatus.sent => (
                          l.reminderSent,
                          AppBadgeTone.success
                        ),
                      ReminderStatus.failed => (
                          l.reminderFailed,
                          AppBadgeTone.danger
                        ),
                      ReminderStatus.cancelled => (
                          l.reminderCancelled,
                          AppBadgeTone.neutral
                        ),
                      ReminderStatus.unknown => (
                          l.reminderUnknown,
                          AppBadgeTone.warning
                        ),
                    };
                    return AppCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AppBadge(label: label, tone: tone),
                          const SizedBox(height: Spacing.x2),
                          Text('${row.product} · ${row.part}',
                              style: context.textTheme.titleMedium),
                          Text('${row.customerName} · ${row.phone}'),
                          const SizedBox(height: Spacing.x2),
                          Text(_formatSchedule(context, row),
                              style: context.textTheme.labelLarge),
                          if (row.status == ReminderStatus.unknown)
                            Text(l.reminderCheck,
                                style: context.textTheme.bodySmall),
                          if (row.status == ReminderStatus.pending)
                            Wrap(
                              children: [
                                TextButton.icon(
                                  icon: const Icon(Icons.edit_outlined),
                                  onPressed: _busy ? null : () => _edit(row),
                                  label: Text(l.actionEdit),
                                ),
                                TextButton.icon(
                                  icon: const Icon(
                                      Icons.notifications_off_outlined),
                                  style: TextButton.styleFrom(
                                      foregroundColor: context.colors.error),
                                  onPressed: _busy ? null : () => _cancel(row),
                                  label: Text(l.actionCancel),
                                ),
                              ],
                            ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final reminders = ref.watch(remindersProvider);
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l.remindersTitle),
        actions: [
          IconButton(
            tooltip: l.actionRefresh,
            icon: const Icon(Icons.refresh),
            onPressed: _busy ? null : _refresh,
          ),
        ],
      ),
      body: SafeArea(
        child: reminders.when(
          skipLoadingOnRefresh: false,
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => AppEmptyState(
            icon: Icons.cloud_off_outlined,
            title: l.errorGenericTitle,
            message: reminderError(context, error),
            actionLabel: l.actionRetry,
            onAction: _refresh,
          ),
          data: _list,
        ),
      ),
      floatingActionButton: reminders.hasValue && !reminders.hasError
          ? FloatingActionButton.extended(
              onPressed: _busy ? null : () => _edit(),
              icon: const Icon(Icons.add),
              label: Text(l.reminderNew),
            )
          : null,
    );
  }
}

String _formatSchedule(BuildContext context, ReplacementReminder reminder) {
  final clock = indiaClock(reminder.scheduledAt);
  final day = MaterialLocalizations.of(context).formatShortDate(clock);
  final time = TimeOfDay.fromDateTime(clock).format(context);
  return '$day · $time IST';
}
