/// India has a fixed UTC offset. The returned UTC object's components are
/// used only as wall time for pickers and labels, never as the send instant.
DateTime indiaClock(DateTime instant) => instant.toUtc().add(_indiaOffset);

const _indiaOffset = Duration(hours: 5, minutes: 30);

/// An installation date is a calendar day. Clamp the 29th–31st to the
/// target month's last day instead of rolling into the following month.
DateTime replacementDay(DateTime installation, int months) {
  final last = DateTime(installation.year, installation.month + months + 1, 0);
  return DateTime(last.year, last.month, installation.day.clamp(1, last.day));
}

DateTime indiaSendInstant(DateTime day, int hour, int minute) =>
    DateTime.utc(day.year, day.month, day.day, hour, minute)
        .subtract(_indiaOffset);

/// Accept phone numbers pasted from the registration or from a contact.
String? whatsappMobile(String input) {
  final digits = input.replaceAll(RegExp(r'[\s()\-]'), '');
  final national =
      RegExp(r'^(?:\+?91|0)?([6-9]\d{9})$').firstMatch(digits)?.group(1);
  return national == null ? null : '+91$national';
}

bool validReminderText(String value) =>
    value.trim().isNotEmpty &&
    value.trim().runes.length <= 100 &&
    !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);

enum ReminderStatus { pending, sending, sent, failed, cancelled, unknown }

class ReplacementReminder {
  const ReplacementReminder({
    this.id,
    this.registrationId,
    required this.customerName,
    required this.phone,
    required this.product,
    required this.part,
    required this.scheduledAt,
    required this.optIn,
    this.status = ReminderStatus.pending,
  });

  final String? id;
  final String? registrationId;
  final String customerName;
  final String phone;
  final String product;
  final String part;
  final DateTime scheduledAt;
  final bool optIn;
  final ReminderStatus status;

  factory ReplacementReminder.fromJson(Map<String, dynamic> json) =>
      ReplacementReminder(
        id: json['id'] as String,
        registrationId: json['registration_id'] as String?,
        customerName: json['customer_name'] as String,
        phone: json['phone_e164'] as String,
        product: json['product_name'] as String,
        part: json['part_name'] as String,
        scheduledAt: DateTime.parse(json['scheduled_at'] as String).toUtc(),
        optIn: json['opt_in'] == true,
        status: ReminderStatus.values.asNameMap()[json['status']] ??
            ReminderStatus.unknown,
      );

  bool matches(String query) {
    final search = query.trim().toLowerCase();
    return search.isEmpty ||
        [customerName, phone, product, part]
            .any((field) => field.toLowerCase().contains(search)) ||
        whatsappMobile(query) == phone;
  }

  bool overdue(DateTime now) =>
      status == ReminderStatus.pending &&
      scheduledAt.add(const Duration(minutes: 5)).isBefore(now);

  Map<String, dynamic> toSaveParams({required DateTime now}) {
    final mobile = whatsappMobile(phone);
    if (status != ReminderStatus.pending ||
        !optIn ||
        mobile == null ||
        !scheduledAt.isAfter(now) ||
        ![customerName, product, part].every(validReminderText)) {
      throw const FormatException('Invalid reminder');
    }
    return {
      'p_id': id,
      'p_registration_id': registrationId,
      'p_customer_name': customerName.trim(),
      'p_phone_e164': mobile,
      'p_product_name': product.trim(),
      'p_part_name': part.trim(),
      'p_scheduled_at': scheduledAt.toUtc().toIso8601String(),
      'p_opt_in': optIn,
    };
  }
}
