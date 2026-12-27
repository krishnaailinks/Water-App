import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/data/repositories/supabase_dealer_repository.dart';
import 'package:maruti_water/data/repositories/supabase_product_image_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

SupabaseClient _mock(
    List<http.Request> calls, (int, Object?) Function(String path) reply) {
  final client = SupabaseClient('https://repository.invalid', 'test',
      httpClient: MockClient((request) async {
    calls.add(request);
    final (status, value) = reply(request.url.path);
    return http.Response(value == null ? '' : jsonEncode(value), status,
        request: request, headers: {'content-type': 'application/json'});
  }));
  addTearDown(client.dispose);
  return client;
}

void main() {
  const copy = '/storage/v1/object/copy';
  const save = '/rest/v1/rpc/set_product_images';
  const bucket = '/storage/v1/object/product-images';
  const source = 'tmp/owner/session/new.jpg';
  const target = 'products/p1/new.jpg';
  const existing = 'products/p1/existing.jpg';
  const gallery = [
    (storagePath: source, isPrimary: true, isTemporary: true),
    (storagePath: existing, isPrimary: false, isTemporary: false),
  ];

  for (final fail in [false, true]) {
    test(
        'replace photos via one RPC and clean temporary files only on success (fail=$fail)',
        () async {
      final calls = <http.Request>[];
      final repo = SupabaseProductImageRepository(_mock(
          calls,
          (path) => switch (path) {
                copy => (200, {'Key': 'product-images/$target'}),
                save when fail => (
                    403,
                    {'message': 'blocked', 'code': '42501'}
                  ),
                save => (204, null),
                bucket => (200, []),
                _ => (400, {'message': 'Unexpected endpoint'}),
              }));
      final result = await repo.commitDraftImages('p1', gallery);
      expect(result.isSuccess, !fail);
      // Exact sequence rules out any direct product_images metadata deletion.
      expect(calls.map((r) => '${r.method} ${r.url.path}'), [
        'POST $copy',
        'POST $save',
        if (!fail) 'DELETE $bucket',
      ]);
      expect(jsonDecode(calls.first.body), {
        'bucketId': 'product-images',
        'sourceKey': source,
        'destinationKey': target,
      });
      expect(jsonDecode(calls[1].body), {
        'p_product_id': 'p1',
        'p_images': [
          {'storage_path': target, 'is_primary': true},
          {'storage_path': existing, 'is_primary': false},
        ],
      });
      if (!fail)
        expect(jsonDecode(calls.last.body), {
          'prefixes': [source]
        });
    });
  }

  test('copy retry verifies an existing destination before changing metadata',
      () async {
    final calls = <http.Request>[];
    final repo = SupabaseProductImageRepository(_mock(
        calls,
        (path) => switch (path) {
              copy => (
                  409,
                  {
                    'statusCode': '409',
                    'message': 'exists',
                    'error': 'Duplicate'
                  }
                ),
              '$bucket/$target' => (200, null),
              save => (204, null),
              bucket => (200, []),
              _ => (400, {'message': 'Unexpected endpoint'}),
            }));
    expect((await repo.commitDraftImages('p1', gallery)).isSuccess, isTrue);
    expect(calls.map((r) => '${r.method} ${r.url.path}'), [
      'POST $copy',
      'HEAD $bucket/$target',
      'POST $save',
      'DELETE $bucket',
    ]);
  });

  test('dealer counts and activity parse current RPC result shapes and keys',
      () async {
    final calls = <http.Request>[];
    const time = '2026-12-20T12:34:56Z';
    final repo = SupabaseDealerRepository(_mock(
        calls,
        (path) => switch (path) {
              '/rest/v1/rpc/dealer_counts' => (
                  200,
                  [
                    {
                      'pending_count': 1,
                      'wholesaler_count': 2,
                      'retailer_count': 3,
                      'suspended_count': 4
                    }
                  ]
                ),
              '/rest/v1/rpc/dealer_activity' => (
                  200,
                  {'total_scans': 12, 'last_scan_at': time}
                ),
              '/rest/v1/rpc/recent_dealer_activity' => (
                  200,
                  [
                    {
                      'user_id': 'd1',
                      'firm_name': 'Test Firm',
                      'full_name': 'Dealer',
                      'activity_type': 'scan',
                      'last_activity': time
                    }
                  ]
                ),
              _ => (400, {'message': 'Unexpected endpoint'}),
            }));
    final counts = (await repo.counts()).valueOrNull!;
    expect([
      counts.pending,
      counts.wholesalers,
      counts.retailers,
      counts.suspended
    ], [
      1,
      2,
      3,
      4
    ]);
    final stats = (await repo.activity('d1')).valueOrNull!;
    expect(stats.totalScans, 12);
    expect(stats.lastActive, DateTime.parse(time));
    final entry = (await repo.recentActivity(limit: 5)).valueOrNull!.single;
    expect([entry.id, entry.firmName, entry.fullName, entry.action],
        ['d1', 'Test Firm', 'Dealer', 'dealer.scan']);
    expect(entry.createdAt, DateTime.parse(time));
    expect(jsonDecode(calls[1].body), {'p_user': 'd1'});
    expect(jsonDecode(calls[2].body), {'p_limit': 5});
  });
}
