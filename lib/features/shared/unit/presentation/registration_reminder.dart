import 'package:flutter/material.dart';

import '../../../../core/extensions/build_context_x.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../domain/enums/user_role.dart';
import '../../../../domain/models/product_lookup.dart';
import '../../../auth/application/session_controller.dart';
import '../../../owner/reminders/presentation/reminder_form.dart';

/// A lookup may reveal that a serial was registered without returning any
/// customer data. Never offer a reminder for a redacted registration.
UserRole? reminderRole(SessionState? session, ProductLookup purchase) {
  if (session is! SessionSignedIn || !session.profile.isApproved) return null;
  final registration = purchase.registration;
  if (registration == null) return null;
  final profile = session.profile;
  if (profile.role == UserRole.owner) return UserRole.owner;
  if (profile.role == UserRole.wholesaler &&
      registration.registeredBy == profile.id) {
    return UserRole.wholesaler;
  }
  return null;
}

class RegistrationReminderButton extends StatelessWidget {
  const RegistrationReminderButton({
    super.key,
    required this.purchase,
    required this.role,
  });

  final ProductLookup purchase;
  final UserRole role;

  @override
  Widget build(BuildContext context) => AppButton(
        label: context.l10n.reminderFilterAction,
        icon: Icons.notifications_active_outlined,
        onPressed: () => showReminderForm(context,
            purchase: purchase,
            filterOnly: role == UserRole.wholesaler,
            initialPart: context.l10n.reminderFilter),
      );
}

/// Registration has already committed. Dismissal, errors or cancellation of
/// this separate operation must never cause another registration attempt.
Future<void> offerRegistrationReminder(
    BuildContext context, ProductLookup purchase, UserRole role) async {
  final l = context.l10n;
  final filterOnly = role == UserRole.wholesaler;
  final schedule = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      scrollable: true,
      icon: Icon(Icons.check_circle_outline_rounded,
          color: context.colors.primary),
      title: Text(l.purchaseSaved),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(purchase.productName, style: context.textTheme.titleMedium),
          Text(purchase.serialNumber, style: context.textTheme.bodySmall),
          const SizedBox(height: Spacing.x3),
          Text(filterOnly ? l.reminderFilterPrompt : l.purchaseReminderPrompt),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog, false),
          child: Text(l.actionClose),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, true),
          child: Text(filterOnly ? l.reminderFilterAction : l.reminderNew),
        ),
      ],
    ),
  );
  if (schedule == true && context.mounted) {
    await showReminderForm(context,
        purchase: purchase,
        filterOnly: filterOnly,
        initialPart: l.reminderFilter);
  }
}
