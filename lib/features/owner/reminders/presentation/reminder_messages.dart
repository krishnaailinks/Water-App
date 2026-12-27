import 'package:flutter/material.dart';

import '../../../../core/extensions/build_context_x.dart';
import '../data/reminder_repository.dart';

/// Never display database exceptions, provider diagnostics or raw requests.
String reminderError(BuildContext context, Object error,
    {bool writing = false, bool filterOnly = false}) {
  final l = context.l10n;
  return switch (ReminderIssue.from(error)) {
    ReminderIssue.duplicate =>
      filterOnly ? l.reminderFilterDuplicate : l.reminderDuplicate,
    ReminderIssue.changed => l.reminderChanged,
    ReminderIssue.missingRegistration => l.reminderMissingRegistration,
    ReminderIssue.notEnabled => l.reminderNotEnabled,
    ReminderIssue.invalid => l.reminderInvalid,
    ReminderIssue.denied =>
      filterOnly ? l.reminderFilterDenied : l.reminderOwnerOnly,
    ReminderIssue.unavailable when filterOnly => l.reminderFilterUnavailable,
    ReminderIssue.unavailable =>
      writing ? l.reminderSaveError : l.errorServerBody,
  };
}
