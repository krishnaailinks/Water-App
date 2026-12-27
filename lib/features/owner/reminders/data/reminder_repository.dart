import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../data/supabase/supabase_providers.dart';
import '../domain/replacement_reminder.dart';

final reminderRepositoryProvider = Provider.autoDispose(
  (ref) => ReminderRepository(ref.watch(supabaseClientProvider)),
);

/// No customer details are written to the local/offline catalogue cache.
final remindersProvider = FutureProvider.autoDispose(
  (ref) => ref.watch(reminderRepositoryProvider).list(),
);

enum ReminderIssue {
  duplicate,
  changed,
  missingRegistration,
  notEnabled,
  invalid,
  denied,
  unavailable;

  static ReminderIssue from(Object error) {
    if (error is FormatException) return invalid;
    if (error is! PostgrestException) return unavailable;
    return switch (error.code) {
      '23505' => duplicate,
      'P0002' => changed,
      '23503' => missingRegistration,
      'PGRST202' || 'PGRST205' || '42P01' || '42883' => notEnabled,
      '22023' || '23514' => invalid,
      '42501' => denied,
      _ => unavailable,
    };
  }
}

class ReminderRepository {
  const ReminderRepository(this._client);
  final SupabaseClient _client;

  Future<List<ReplacementReminder>> list() async {
    // PostgREST caps a single response. Page by immutable ID to avoid
    // dropping a later appointment when a scheduled date changes mid-read.
    final reminders = <ReplacementReminder>[];
    const pageSize = 200;
    while (true) {
      var query = _client.from('replacement_reminders').select(
            'id,registration_id,customer_name,phone_e164,product_name,'
            'part_name,scheduled_at,opt_in,status',
          );
      if (reminders.isNotEmpty) {
        query = query.gt('id', reminders.last.id!);
      }
      final page = await query.order('id', ascending: true).limit(pageSize);
      reminders.addAll(page.map(ReplacementReminder.fromJson));
      if (page.length < pageSize) break;
    }
    // Show upcoming appointments first, then history newest first.
    reminders.sort((a, b) {
      final activeA = a.status == ReminderStatus.pending ||
          a.status == ReminderStatus.sending;
      final activeB = b.status == ReminderStatus.pending ||
          b.status == ReminderStatus.sending;
      if (activeA != activeB) return activeA ? -1 : 1;
      return activeA
          ? a.scheduledAt.compareTo(b.scheduledAt)
          : b.scheduledAt.compareTo(a.scheduledAt);
    });
    return reminders;
  }

  Future<String> save(ReplacementReminder reminder) async {
    final params = reminder.toSaveParams(now: DateTime.now());
    return await _client.rpc<String>('save_replacement_reminder',
        params: params);
  }

  /// The server verifies the purchase and fixes the recipient and part.
  /// No wholesaler needs read or update access to the owner's queue.
  Future<String> scheduleFilter(
      ReplacementReminder reminder, String productId) async {
    if (reminder.registrationId == null ||
        reminder.id != null ||
        productId.isEmpty ||
        reminder.part != 'Filter') {
      throw const FormatException('Invalid filter registration');
    }
    final params = reminder.toSaveParams(now: DateTime.now())
      ..remove('p_id')
      ..remove('p_part_name')
      ..['p_product_id'] = productId;
    return await _client.rpc<String>('schedule_registration_filter',
        params: params);
  }

  Future<void> cancel(String id) async {
    await _client.rpc('cancel_replacement_reminder', params: {'p_id': id});
  }

  Future<int> cancelForPhone(String phone) async {
    final mobile = whatsappMobile(phone);
    if (mobile == null) throw const FormatException('Invalid mobile');
    return await _client.rpc<int>(
      'cancel_phone_reminders',
      params: {'p_phone_e164': mobile},
    );
  }
}
