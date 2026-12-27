import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:maruti_water/core/utils/product_code.dart';
import 'package:maruti_water/features/shared/scanner/application/scanner_controller.dart';
import 'package:maruti_water/features/shared/scanner/presentation/scanner_screen.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

const _camera = MethodChannel('dev.steenbakker.mobile_scanner/scanner/method');
const _events = MethodChannel('dev.steenbakker.mobile_scanner/scanner/event');
const _permissions = MethodChannel('flutter.baseflow.com/permissions/methods');

class _Picker extends ImagePickerPlatform {
  final result = Completer<XFile?>();

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) =>
      result.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> calls;
  late PermissionStatus permission;
  late int requests;
  Completer<void>? startGate;
  bool failStart = false;
  setUp(() {
    calls = [];
    permission = PermissionStatus.granted;
    requests = 0;
    startGate = null;
    failStart = false;
    messenger.setMockMethodCallHandler(_permissions, (call) async {
      if (call.method == 'requestPermissions') {
        requests++;
        return {Permission.camera.value: permission.index};
      }
      if (call.method == 'checkPermissionStatus') return permission.index;
      throw UnsupportedError(call.method);
    });
    messenger.setMockMethodCallHandler(_events, (_) async => null);
    messenger.setMockMethodCallHandler(_camera, (call) async {
      if (call.method == 'state') return 1;
      if (call.method == 'updateScanWindow') return null;
      calls.add(call.method);
      if (call.method == 'start') {
        await startGate?.future;
        if (failStart) throw PlatformException(code: 'camera_unavailable');
        return {
          'textureId': 1,
          'numberOfCameras': 2,
          'currentTorchState': 0,
          'size': {'width': 720.0, 'height': 1280.0},
        };
      }
      return null;
    });
  });

  test('manual and camera codes include allocated serial suffixes', () {
    for (final code in [
      'MWS-SN-DOM-001001-K',
      'MWS-COM-001013-Q-001',
      'RO/2-ABC'
    ]) {
      expect(code.length, lessThanOrEqualTo(ProductCode.maxInputLength));
      expect(ProductCode.normalise(code.toLowerCase()), code);
    }
  });

  test('a serial prefix cannot bypass the label length or character guards',
      () {
    expect(ProductCode.normalise('MWS-SN-${'0' * 56}'), isNull);
    expect(ProductCode.normalise('MWS-SN-A?bad=1'), isNull);
    expect(ProductCode.normalise('MWS-SN-'), isNull);
  });

  testWidgets('pending camera start is stopped before foreground restart',
      (tester) async {
    final container = ProviderContainer();
    container.listen(scannerControllerProvider, (_, __) {});
    final scanner = container.read(scannerControllerProvider.notifier);
    final owner = Object();
    startGate = Completer<void>();
    unawaited(scanner.startCamera(owner));
    await tester.pump();
    expect(calls, ['start']);
    unawaited(scanner.stopCamera(owner));
    unawaited(scanner.startCamera(owner));
    unawaited(scanner.startCamera(owner));
    startGate!.complete();
    await tester.pump();
    expect(calls, ['start', 'stop', 'start']);
    final next = Object();
    await scanner.startCamera(next);
    await scanner.stopCamera(owner);
    expect(scanner.ownsCamera(next), isTrue);
    expect(calls.last, 'start');
    await scanner.stopCamera(next);
    container.dispose();
    await tester.pump();
    expect(calls.last, 'stop');
  });

  testWidgets(
      'return from settings rechecks permission without forcing a second prompt',
      (tester) async {
    final container = ProviderContainer();
    container.listen(scannerControllerProvider, (_, __) {});
    final scanner = container.read(scannerControllerProvider.notifier);
    final owner = Object();
    permission = PermissionStatus.permanentlyDenied;
    await scanner.startCamera(owner);
    await scanner.stopCamera(owner);
    await scanner.startCamera(owner);
    expect(requests, 1);
    expect(calls, isEmpty);
    expect(container.read(scannerControllerProvider).permission,
        ScannerPermission.permanentlyDenied);
    permission = PermissionStatus.granted;
    await scanner.stopCamera(owner);
    await scanner.startCamera(owner);
    expect(calls, ['start']);
    container.dispose();
    await tester.pump();
    expect(calls.last, 'stop');
  });

  testWidgets('a failed native start can be retried', (tester) async {
    final container = ProviderContainer();
    container.listen(scannerControllerProvider, (_, __) {});
    final scanner = container.read(scannerControllerProvider.notifier);
    final owner = Object();
    failStart = true;
    await scanner.startCamera(owner);
    expect(container.read(scannerControllerProvider).permission,
        ScannerPermission.failed);
    failStart = false;
    await scanner.startCamera(owner, retry: true);
    expect(container.read(scannerControllerProvider).camera?.value.isRunning,
        isTrue);
    container.dispose();
    await tester.pump();
  });

  testWidgets('inactive tabs never start or retain the shared camera',
      (tester) async {
    final visible = ValueNotifier<bool>(false);
    addTearDown(visible.dispose);
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ValueListenableBuilder<bool>(
          valueListenable: visible,
          builder: (_, enabled, child) =>
              TickerMode(enabled: enabled, child: child!),
          child: ScannerScreen(
              mode: ScanMode.warrantyClaim, productRoute: (code) => code),
        ),
      ),
    ));
    await tester.pump();
    expect(calls, isEmpty);
    expect(requests, 0);
    for (final enabled in [true, false, true]) {
      visible.value = enabled;
      await tester.pump();
      await tester.pump();
      expect(
          find.byType(MobileScanner), enabled ? findsOneWidget : findsNothing);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(calls, ['start', 'stop', 'start', 'stop']);
  });

  testWidgets(
      'a denied registration scan offers a photo and returns to the form',
      (tester) async {
    permission = PermissionStatus.denied;
    tester.view.physicalSize = const Size(320, 538);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: Text('Registration'))),
      GoRoute(
          path: '/scan',
          builder: (_, __) => ScannerScreen(
              mode: ScanMode.registerProduct, productRoute: (code) => code)),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp.router(
      routerConfig: router,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
    )));
    await tester.pumpAndSettle();
    final result = router.push<String>('/scan');
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(calls, isEmpty);
    expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
    expect(find.byIcon(Icons.photo_camera_outlined), findsOneWidget);
    expect(find.byIcon(Icons.add_a_photo_outlined), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Registration'), findsOneWidget);
    expect(await result, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'gallery resume is deferred, then a serial returns once to the original form',
      (tester) async {
    final originalPicker = ImagePickerPlatform.instance;
    final picker = _Picker();
    ImagePickerPlatform.instance = picker;
    addTearDown(() => ImagePickerPlatform.instance = originalPicker);
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: Text('Original form'))),
      GoRoute(
          path: '/scan',
          builder: (_, __) => ScannerScreen(
              mode: ScanMode.registerProduct, productRoute: (code) => code)),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp.router(
      routerConfig: router,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
    )));
    await tester.pumpAndSettle();
    final serial = router.push<String>('/scan');
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(MobileScanner), findsOneWidget);
    expect(calls, ['start']);
    await tester.tap(find.byIcon(Icons.photo_library_outlined));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(calls, ['start', 'stop']);
    picker.result.complete(XFile('/example/empty.jpg'));
    await tester.pump();
    await tester.pump();
    expect(calls, ['start', 'stop', 'analyzeImage', 'start']);
    expect(find.byType(MobileScanner), findsOneWidget);
    const code = 'MWS-COM-001013-Q-001';
    for (var i = 0; i < 2; i++) {
      await messenger.handlePlatformMessage(
          _events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            'name': 'barcode',
            'data': [
              {'rawValue': code, 'format': 256}
            ],
          }),
          (_) {});
    }
    await tester.pumpAndSettle();
    expect(find.text('Original form'), findsOneWidget);
    expect(await serial, code);
    expect(calls, ['start', 'stop', 'analyzeImage', 'start', 'stop']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
