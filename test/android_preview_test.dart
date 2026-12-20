import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:maruti_water/features/auth/application/session_controller.dart';
import 'package:maruti_water/features/shared/scanner/application/scanner_controller.dart';
import 'package:maruti_water/features/shared/scanner/presentation/scanner_screen.dart';
import 'package:maruti_water/features/shared/scanner/presentation/widgets/android_scanner_view.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:permission_handler/permission_handler.dart';

const _label = 'MWS-COM-001013-Q-001';
const _permission = MethodChannel('flutter.baseflow.com/permissions/methods');
const _gallery = MethodChannel('dev.steenbakker.mobile_scanner/scanner/method');

class _CameraIntent extends ImagePickerPlatform {
  final sources = <ImageSource>[];
  @override
  Future<XFile?> getImageFromSource(
      {required ImageSource source,
      ImagePickerOptions options = const ImagePickerOptions()}) async {
    sources.add(source);
    return XFile('phone-camera.jpg');
  }
}

class _Session extends SessionController {
  @override
  Future<SessionState> build() async => const SessionSignedOut();
}

void main() {
  var general = false;
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> calls;
  late List<String> modes;
  late List<MethodChannel> views;
  late _CameraIntent picker;
  late GoRouter router;
  final original = ImagePickerPlatform.instance;

  setUp(() {
    general = false;
    views = [];
    calls = [];
    modes = [];
    picker = _CameraIntent();
    ImagePickerPlatform.instance = picker;
    messenger.setMockMethodCallHandler(
        _permission,
        (call) async =>
            {Permission.camera.value: PermissionStatus.granted.index});
    messenger.setMockMethodCallHandler(SystemChannels.platform_views,
        (call) async {
      if (call.method == 'create') {
        expect(call.arguments['hybrid'], true);
        expect(call.arguments['viewType'], 'maruti/live-camera');
        modes.add(const StandardMessageCodec().decodeMessage(
                ByteData.sublistView(call.arguments['params'] as Uint8List))
            as String);
        final channel =
            MethodChannel("maruti/live-camera/${call.arguments['id']}");
        views.add(channel);
        messenger.setMockMethodCallHandler(channel, (op) async {
          calls.add(op.method);
          return null;
        });
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_gallery, (call) async {
      calls.add(call.method);
      expect(call.method, 'analyzeImage');
      return {
        'data': [
          {'rawValue': _label, 'format': 256}
        ]
      };
    });
    router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: Text('Existing warranty'))),
      GoRoute(
          path: '/scan',
          builder: (_, __) => ScannerScreen(
              mode: general ? ScanMode.general : ScanMode.warrantyClaim,
              productRoute: (code) => code)),
    ]);
  });

  tearDown(() {
    router.dispose();
    ImagePickerPlatform.instance = original;
    for (final channel in [
      SystemChannels.platform_views,
      _permission,
      _gallery,
      ...views
    ]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  Future<void> open(WidgetTester tester, List<String?> result) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        nativeScannerProvider.overrideWithValue(true),
        sessionControllerProvider.overrideWith(_Session.new)
      ],
      child: MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ));
    await tester.pumpAndSettle();
    router.push<String>('/scan').then(result.add);
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 110));
    }
    expect(calls, ['start']);
    expect(views, hasLength(1));
  }

  Future<void> event(String name, [Object? value]) async {
    await messenger.handlePlatformMessage(
        views.last.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(name, value)),
        (_) {});
  }

  testWidgets(
      'Scan a product tab recovers from a bind failure and receives frames',
      (tester) async {
    general = true;
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester, []);
    expect(find.text('Scan a product'), findsOneWidget);
    await event('failure', 'bind-NullPointerException');
    await tester.pump();
    expect(find.text('Phone camera'), findsOneWidget);
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(calls, ['start', 'stop', 'start']);
    await event('streaming');
    await event('frame');
    await tester.pump(const Duration(seconds: 14));
    expect(find.byType(AndroidScannerView), findsOneWidget);
    expect(modes, ['standard', 'compat']);
    expect(find.text('Backup scanner active'), findsOneWidget);
    expect(find.textContaining('[preview]'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('code centers use the visible view in portrait and landscape', () {
    for (final size in [const Size(360, 600), const Size(700, 290)]) {
      expect(
          labelsInGuide([
            ['other', .01, .01],
            ['far edge', .99, .6],
            [_label, .5, .42],
            [_label, .5, .42],
            ['bad', double.nan, .38],
            ['malformed'],
          ], size),
          {_label});
    }
  });

  testWidgets(
      'Android waits for the first frame and returns one unambiguous label',
      (tester) async {
    final result = <String?>[];
    await open(tester, result);
    const label = [_label, .5, .42];
    await event('labels', [label]);
    await event('streaming');
    await event('labels', [label]);
    await event('frame');
    await event('labels', [
      label,
      ['other', .48, .42]
    ]);
    await tester.pump();
    expect(result, isEmpty);
    await event('labels', [label]);
    await event('labels', [label]);
    await tester.pumpAndSettle();
    expect(result, [_label]);
    expect(calls, ['start', 'stop']);
    expect(find.text('Existing warranty'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'preview timeout releases camera and phone camera returns a label to the existing form',
      (tester) async {
    final result = <String?>[];
    await open(tester, result);
    await tester.pump(const Duration(seconds: 13));
    await tester.pump();
    await tester.pump();
    expect(modes, ['standard', 'compat']);
    await event('failure', 'busy');
    await tester.pump();
    expect(find.textContaining('[preview / backup-busy]'), findsOneWidget);
    expect(calls, ['start', 'stop', 'start', 'stop']);
    await tester.tap(find.byIcon(Icons.add_a_photo_outlined));
    await tester.pumpAndSettle();
    expect(picker.sources, [ImageSource.camera]);
    expect(calls, ['start', 'stop', 'start', 'stop', 'analyzeImage']);
    expect(result, [_label]);
    expect(find.text('Existing warranty'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'returning to foreground releases old preview and rebinds a fresh view',
      (tester) async {
    await open(tester, []);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    for (int i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(calls, ['start', 'stop', 'start']);
    expect(views, hasLength(2));
    await event('streaming');
    await tester.pump(const Duration(seconds: 13));
    await tester.pump();
    await tester.pump();
    expect(modes, ['standard', 'standard', 'compat']);
    await event('failure', 'frames');
    await tester.pump();
    expect(find.textContaining('[frames / backup-frames]'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('backup scanner accepts one code after ML Kit startup fails',
      (tester) async {
    final result = <String?>[];
    await open(tester, result);
    await event('failure', 'reader-NullPointerException');
    for (int i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect(modes, ['standard', 'compat']);
    await event('frame');
    await event('streaming');
    await event('labels', [
      [_label, .5, .42]
    ]);
    await tester.pumpAndSettle();
    expect(result, [_label]);
    expect(calls, ['start', 'stop', 'start', 'stop']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('permission refusal never switches camera backends',
      (tester) async {
    await open(tester, []);
    await event('failure', 'permission');
    await tester.pump();
    expect(modes, ['standard']);
    expect(find.textContaining('[permission]'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    for (int i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(modes, ['standard', 'standard']);
    await tester.pumpWidget(const SizedBox());
  });
}
