import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:maruti_water/features/dev/preview_client.dart';
import 'package:maruti_water/main_camera_test.dart' show CameraTestApp;

void main() {
  testWidgets('offline test opens without Supabase and supports a small phone',
      (tester) async {
    tester.view.physicalSize = const Size(320, 580);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const CameraTestApp());
    await tester.pumpAndSettle();
    expect(find.text('Scan QR or barcode'), findsOneWidget);
    expect(find.text('Take or select a photo'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -360));
    await tester.pumpAndSettle();
    expect(find.text('Open read-only app'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('camera denial keeps the offline test and back button usable',
      (tester) async {
    const channel = MethodChannel('flutter.baseflow.com/permissions/methods');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            {Permission.camera.value: PermissionStatus.denied.index});
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    tester.view.physicalSize = const Size(320, 538);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const CameraTestApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Scan QR or barcode'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
    expect(find.byIcon(Icons.photo_camera_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Scan QR or barcode'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('preview sends only allowed reads and local account sessions', () async {
    final sent = <String>[];
    final backend = Uri.parse('https://example.invalid');
    final client = PreviewClient(MockClient((request) async {
      sent.add(request.url.path);
      return http.Response('{}', 200);
    }), backend);
    addTearDown(client.close);
    await client.get(backend.resolve('/rest/v1/catalog_view?select=*'));
    await client
        .post(backend.resolve('/rest/v1/rpc/lookup_product_by_barcode'));
    await client.post(backend.resolve('/auth/v1/token?grant_type=password'));
    await client.post(backend.resolve('/auth/v1/logout?scope=local'));
    expect(sent, [
      '/rest/v1/catalog_view',
      '/rest/v1/rpc/lookup_product_by_barcode',
      '/auth/v1/token',
      '/auth/v1/logout',
    ]);
    for (final path in [
      '/rest/v1/rpc/record_product_scan_dispatch',
      '/rest/v1/rpc/allocate_product_qr_labels',
      '/rest/v1/products',
      '/rest/v1/scan_events',
      '/rest/v1/unit_registrations',
      '/rest/v1/complaints',
      '/storage/v1/object/product-images/x.jpg',
      '/storage/v1/object/upload/sign/images/a',
      '/auth/v1/signup',
      '/auth/v1/logout?scope=global',
      '/auth/v1/user',
      'https://other.invalid/rest/v1/products',
    ]) {
      for (final method in ['POST', 'PATCH', 'PUT', 'DELETE']) {
        await expectLater(
            Future.sync(
                () => client.send(http.Request(method, backend.resolve(path)))),
            throwsA(isA<http.ClientException>()),
            reason: '$method $path');
      }
    }
    await expectLater(
        client
            .get(backend.resolve('/rest/v1/rpc/record_product_scan_dispatch')),
        throwsA(isA<http.ClientException>()));
    expect(sent.length, 4);
  });
}
