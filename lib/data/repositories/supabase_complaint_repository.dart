import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/errors/app_failure.dart';
import '../../core/errors/result.dart';
import '../../core/utils/app_logger.dart';
import '../../domain/enums/complaint_category.dart';
import '../../domain/enums/complaint_priority.dart';
import '../../domain/enums/complaint_status.dart';
import '../../domain/models/complaint.dart';
import '../../domain/models/complaint_attachment.dart';
import '../../domain/models/complaint_message.dart';
import '../../domain/models/profile.dart';
import '../../domain/repositories/complaint_repository.dart';
import '../supabase/supabase_providers.dart';

part 'supabase_complaint_repository.g.dart';

/// Supabase implementation of [ComplaintRepository].
class SupabaseComplaintRepository implements ComplaintRepository {
  /// Creates a repository instance.
  SupabaseComplaintRepository(this._client);

  final SupabaseClient _client;

  static const String _tableComplaints = 'complaints';
  static const String _tableMessages = 'complaint_messages';
  static const String _tableAttachments = 'complaint_attachments';
  static const String _bucketAttachments = 'complaint-attachments';

  @override
  Future<Result<List<Complaint>>> fetchUserComplaints() async {
    try {
      final userId = _client.auth.currentUser?.id;
      if (userId == null) {
        return const ResultFailure<List<Complaint>>(
          PermissionFailure(),
        );
      }

      final rows = await _client
          .from(_tableComplaints)
          .select('''
            *,
            product:catalog_view(id,product_code,name,category,model_number,primary_image_path)
          ''')
          .eq('user_id', userId)
          .order('created_at', ascending: false);

      final complaints = rows.map((r) => _parseComplaint(r)).toList();
      return Success<List<Complaint>>(complaints);
    } on Object catch (error, stackTrace) {
      return ResultFailure<List<Complaint>>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<List<Complaint>>> fetchAllComplaints({
    ComplaintStatus? status,
    ComplaintPriority? priority,
    ComplaintCategory? category,
    String? searchQuery,
  }) async {
    try {
      var query = _client.from(_tableComplaints).select('''
            *,
            user_profile:profiles(*),
            product:catalog_view(id,product_code,name,category,model_number,primary_image_path)
          ''');

      if (status != null) {
        query = query.eq('status', status.value);
      }
      if (priority != null) {
        query = query.eq('priority', priority.value);
      }
      if (category != null) {
        query = query.eq('category', category.value);
      }
      final List<Map<String, dynamic>> rows;
      if (searchQuery == null || searchQuery.trim().isEmpty) {
        rows = await query.order('created_at', ascending: false);
      } else {
        final term = '%${searchQuery.trim()}%';
        final fields = 'ticket_number.ilike.$term,subject.ilike.$term,description.ilike.$term';
        Future<List<Map<String, dynamic>>> search() async {
          try {
            return await query.or('$fields,reference_number.ilike.$term')
                .order('created_at', ascending: false);
          } on PostgrestException catch (error) {
            if (error.code != '42703' || !error.message.contains('reference_number')) {
              rethrow;
            }
            return await query.or(fields).order('created_at', ascending: false);
          }
        }
        rows = await search();
      }
      final complaints = rows.map((r) => _parseComplaint(r)).toList();
      return Success<List<Complaint>>(complaints);
    } on Object catch (error, stackTrace) {
      return ResultFailure<List<Complaint>>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<Complaint>> getComplaintById(String complaintId) async {
    try {
      final row = await _client
          .from(_tableComplaints)
          .select('''
            *,
            user_profile:profiles(*),
            product:catalog_view(id,product_code,name,category,model_number,primary_image_path)
          ''')
          .eq('id', complaintId)
          .single();

      final messagesRows = await _client
          .from(_tableMessages)
          .select()
          .eq('complaint_id', complaintId)
          .order('created_at', ascending: true);

      final attachmentsRows = await _client
          .from(_tableAttachments)
          .select()
          .eq('complaint_id', complaintId)
          .order('created_at', ascending: true);

      // sender_id references auth.users. There is no direct PostgREST
      // relationship to profiles. Use only the profiles visible under RLS.
      final senderIds = messagesRows.map((m) => m['sender_id'] as String).toSet();
      final senders = <String, Profile>{};
      if (senderIds.isNotEmpty) {
        final profiles = await _client
            .from('profiles')
            .select()
            .inFilter('id', senderIds.toList());
        for (final profile in profiles) {
          senders[profile['id'] as String] = Profile.fromJson(profile);
        }
      }
      final messages = messagesRows
          .map((m) => ComplaintMessage.fromJson(m)
              .copyWith(senderProfile: senders[m['sender_id']]))
          .toList();

      final attachments = attachmentsRows
          .map((a) => ComplaintAttachment.fromJson(a))
          .toList();

      final complaint = _parseComplaint(row).copyWith(
        messages: messages,
        attachments: attachments,
      );

      return Success<Complaint>(complaint);
    } on Object catch (error, stackTrace) {
      return ResultFailure<Complaint>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<Complaint>> createComplaint({
    required String subject,
    required ComplaintCategory category,
    required String description,
    required ComplaintPriority priority,
    String? productId,
    String? unitId,
    String? referenceNumber,
    List<({String fileName, Uint8List bytes})>? attachmentFiles,
  }) async {
    try {
      final userId = _client.auth.currentUser?.id;
      if (userId == null) {
        return const ResultFailure<Complaint>(
          PermissionFailure(),
        );
      }

      final profile = await _client
          .from('profiles')
          .select('phone')
          .eq('id', userId)
          .single();
      final ticket = <String, dynamic>{
        'user_id': userId,
        'contact_phone': profile['phone'],
        'subject': subject,
        'category': category.value,
        'description': description,
        'priority': priority.value,
        if (productId != null && productId.isNotEmpty) 'product_id': productId,
        if (unitId != null && unitId.isNotEmpty) 'unit_id': unitId,
        if (referenceNumber != null && referenceNumber.isNotEmpty)
          'reference_number': referenceNumber,
      };
      final inserted = await _insertTicket(ticket);
      final complaintId = inserted['id'] as String;

      // Upload attachments if provided
      if (attachmentFiles != null && attachmentFiles.isNotEmpty) {
        for (final (index, file) in attachmentFiles.indexed) {
          // A ticket has its own folder. The slot prevents duplicate filenames
          // from overwriting each other or changing the storage path.
          final extension = RegExp(r'\.[a-zA-Z0-9]{1,8}$')
              .firstMatch(file.fileName)?.group(0)?.toLowerCase() ?? '';
          final storagePath = '$complaintId/photo-$index$extension';
          await _client.storage.from(_bucketAttachments).uploadBinary(
                storagePath,
                file.bytes,
                fileOptions: const FileOptions(upsert: false),
              );

          await _client.from(_tableAttachments).insert({
            'complaint_id': complaintId,
            'storage_path': storagePath,
            'file_name': file.fileName,
            'file_size': file.bytes.length,
          });
        }
      }

      // The form needs the ticket number. A second, unrelated read failure
      // after a successful insert must not prompt a duplicate submission.
      return Success<Complaint>(_parseComplaint(inserted));
    } on Object catch (error, stackTrace) {
      return ResultFailure<Complaint>(_map(error, stackTrace));
    }
  }

  // Preserve dedicated fields on servers that support them. When the bundled
  // schema lacks either field, retain the information in the description.
  // Retry only if PostgREST rejected a column before executing the insert.
  Future<Map<String, dynamic>> _insertTicket(Map<String, dynamic> ticket) async {
    while (true) {
      try {
        return await _client.from(_tableComplaints).insert(ticket).select().single();
      } on PostgrestException catch (error) {
        if (error.code != 'PGRST204') rethrow;
        final missing = const ['unit_id', 'reference_number', 'contact_phone']
            .where((key) => ticket.containsKey(key) && error.message.contains("'$key'"))
            .firstOrNull;
        if (missing == null) rethrow;
        final value = ticket.remove(missing);
        if (missing != 'contact_phone') {
          final label = missing == 'unit_id' ? 'Unit' : 'Reference';
          ticket['description'] = "${ticket['description']}\n$label: $value";
        }
      }
    }
  }

  @override
  Future<Result<Complaint>> updateComplaintStatusAndPriority({
    required String complaintId,
    ComplaintStatus? status,
    ComplaintPriority? priority,
  }) async {
    try {
      final updates = <String, dynamic>{
        'updated_at': DateTime.now().toIso8601String(),
      };
      if (status != null) {
        updates['status'] = status.value;
        if (status == ComplaintStatus.resolved || status == ComplaintStatus.closed) {
          updates['resolved_at'] = DateTime.now().toIso8601String();
        }
      }
      if (priority != null) {
        updates['priority'] = priority.value;
      }

      await _client
          .from(_tableComplaints)
          .update(updates)
          .eq('id', complaintId);

      return await getComplaintById(complaintId);
    } on Object catch (error, stackTrace) {
      return ResultFailure<Complaint>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<ComplaintMessage>> addMessage({
    required String complaintId,
    required String message,
    bool isInternal = false,
  }) async {
    try {
      final userId = _client.auth.currentUser?.id;
      if (userId == null) {
        return const ResultFailure<ComplaintMessage>(
          PermissionFailure(),
        );
      }

      final row = await _client
          .from(_tableMessages)
          .insert({
            'complaint_id': complaintId,
            'sender_id': userId,
            'message': message,
            'is_internal': isInternal,
          })
          .select()
          .single();

      return Success<ComplaintMessage>(ComplaintMessage.fromJson(row));
    } on Object catch (error, stackTrace) {
      return ResultFailure<ComplaintMessage>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<String>> getSignedAttachmentUrl(String storagePath) async {
    try {
      final url = await _client.storage
          .from(_bucketAttachments)
          .createSignedUrl(storagePath, 60 * 60);
      return Success<String>(url);
    } on Object catch (error, stackTrace) {
      return ResultFailure<String>(_map(error, stackTrace));
    }
  }

  Complaint _parseComplaint(Map<String, dynamic> row) {
    final profileJson = row['user_profile'] as Map<String, dynamic>?;
    final productJson = row['product'] as Map<String, dynamic>?;

    return Complaint.fromJson({
      ...row,
      if (profileJson != null) 'user_profile': profileJson,
      if (productJson != null) 'product': productJson,
    });
  }

  AppFailure _map(Object error, StackTrace stackTrace) {
    if (error is SocketException || error is HttpException) {
      return NetworkFailure(cause: error, stackTrace: stackTrace);
    }
    if (error is StorageException) {
      return ServerFailure(cause: error, stackTrace: stackTrace);
    }
    if (error is PostgrestException) {
      if (error.code == '42501') {
        return PermissionFailure(cause: error, stackTrace: stackTrace);
      }
      return ServerFailure(cause: error, stackTrace: stackTrace);
    }
    AppLog.error('Unmapped complaint repository error', error, stackTrace);
    return UnexpectedFailure(cause: error, stackTrace: stackTrace);
  }
}

/// Provider for [ComplaintRepository].
@Riverpod(keepAlive: true)
ComplaintRepository complaintRepository(Ref<ComplaintRepository> ref) =>
    SupabaseComplaintRepository(ref.watch(supabaseClientProvider));
