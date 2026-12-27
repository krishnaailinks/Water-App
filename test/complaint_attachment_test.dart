import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/data/repositories/supabase_complaint_repository.dart';
import 'package:maruti_water/domain/enums/complaint_category.dart';
import 'package:maruti_water/domain/enums/complaint_priority.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  late SupabaseClient client;
  late SupabaseComplaintRepository repository;
  late List<http.Request> requests;
  late bool allowInsert;

  setUp(() async {
    requests = [];
    allowInsert = true;
    final api = MockClient((request) async {
      http.Response response(String body, int status) =>
          http.Response(body, status, request: request);
      requests.add(request);
      final path = request.url.path;
      if (path == '/rest/v1/profiles') {
        return response('{"phone":"12345"}', 200);
      }
      if (path == '/rest/v1/complaints' && request.method == 'POST') {
        if (!allowInsert) {
          return response('{"code":"42501","message":"denied"}', 403);
        }
        final ticket = jsonDecode(request.body) as Map<String, dynamic>;
        for (final field in ['unit_id', 'reference_number']) {
          if (ticket.containsKey(field)) {
            return response(
                jsonEncode({
                  'code': 'PGRST204',
                  'message':
                      "Could not find the '$field' column of 'complaints' in the schema cache"
                }),
                400);
          }
        }
        return response(
            jsonEncode({
              ...ticket,
              'id': 'ticket1',
              'ticket_number': 'T1',
              'status': 'open',
              'created_at': '2026-01-01',
              'updated_at': '2026-01-01',
            }),
            201);
      }
      if (path.startsWith('/storage/v1/object/complaint-attachments/')) {
        return response(jsonEncode({'Key': path}), 200);
      }
      if (path == '/rest/v1/complaint_attachments') {
        return response('', 201);
      }
      throw StateError('Unexpected request: $path');
    });
    client = SupabaseClient('https://example.invalid', 'test', httpClient: api);
    await client.auth.recoverSession(jsonEncode({
      'access_token': 'test',
      'token_type': 'bearer',
      'user': {'id': 'user1'},
    }));
    repository = SupabaseComplaintRepository(client);
  });

  tearDown(() async {
    await client.dispose();
  });

  test('submits same-name images under separate keys in the schema bucket',
      () async {
    final result = await repository.createComplaint(
      subject: 'Leak',
      description: 'Valve',
      category: ComplaintCategory.productIssue,
      priority: ComplaintPriority.medium,
      referenceNumber: 'Ref123',
      unitId: 'unit1',
      attachmentFiles: [
        for (final byte in [1, 2])
          (fileName: 'Camera.jpg', bytes: Uint8List.fromList([byte])),
      ],
    );
    expect(result.isSuccess, isTrue,
        reason: result.failureOrNull?.cause.toString());
    final ticket = result.valueOrNull!;
    expect(ticket.ticketNumber, 'T1');
    expect(ticket.description, contains('Ref123'));
    expect(ticket.description, contains('unit1'));
    final insert =
        requests.lastWhere((r) => r.url.path == '/rest/v1/complaints');
    expect(jsonDecode(insert.body)['contact_phone'], '12345');
    final files = requests.where((r) => r.url.path.startsWith('/storage/'));
    expect(files.map((r) => r.url.path), [
      '/storage/v1/object/complaint-attachments/ticket1/photo-0.jpg',
      '/storage/v1/object/complaint-attachments/ticket1/photo-1.jpg',
    ]);
    expect(files.any((r) => r.headers['x-upsert'] == 'true'), isFalse);
    final metadata =
        requests.where((r) => r.url.path == '/rest/v1/complaint_attachments');
    expect(metadata.map((r) => jsonDecode(r.body)['storage_path']),
        ['ticket1/photo-0.jpg', 'ticket1/photo-1.jpg']);
  });

  test('a refused insert is never retried as a schema mismatch', () async {
    allowInsert = false;
    final result = await repository.createComplaint(
      subject: 'Filter',
      description: 'Replacement',
      category: ComplaintCategory.technicalIssue,
      priority: ComplaintPriority.low,
      referenceNumber: 'Ref123',
    );
    expect(result.isSuccess, isFalse);
    expect(requests.where((request) => request.method == 'POST'), hasLength(1));
  });
}
