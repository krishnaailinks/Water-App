import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:maruti_water/core/utils/media_permissions.dart';
import 'package:maruti_water/core/widgets/photo_picker.dart';
import 'package:maruti_water/l10n/generated/app_localizations.dart';
import 'package:permission_handler/permission_handler.dart';

class _ImagePicker extends ImagePickerPlatform {
  final calls = <ImageSource>[];
  bool unavailable = false;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    calls.add(source);
    if (unavailable) throw PlatformException(code: 'no_available_camera');
    return XFile('photo.jpg');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter.baseflow.com/permissions/methods');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final originalPicker = ImagePickerPlatform.instance;
  late _ImagePicker picker;
  late PermissionStatus permission;
  late int requests;

  setUp(() {
    picker = _ImagePicker();
    ImagePickerPlatform.instance = picker;
    requests = 0;
    permission = PermissionStatus.granted;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'requestPermissions');
      expect(call.arguments, [Permission.camera.value]);
      requests++;
      return {Permission.camera.value: permission.index};
    });
  });

  tearDown(() {
    ImagePickerPlatform.instance = originalPicker;
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> choose(WidgetTester tester, String label) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => PhotoPicker.choose(context),
            child: const Text('Choose'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Choose'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  test('overlapping requests share one prompt and later calls recheck access',
      () async {
    final answers = await Future.wait([
      MediaPermissions.request(MediaSource.camera),
      MediaPermissions.request(MediaSource.camera),
    ]);
    expect(requests, 1);
    expect(answers, everyElement(MediaPermissionResult.granted));
    permission = PermissionStatus.denied;
    expect(await MediaPermissions.request(MediaSource.camera),
        MediaPermissionResult.denied);
    expect(requests, 2);
  });

  testWidgets('gallery skips camera permission', (tester) async {
    await choose(tester, 'Choose from gallery');
    expect(requests, 0);
    expect(picker.calls, [ImageSource.gallery]);
  });

  testWidgets('camera uses the native camera after a grant', (tester) async {
    await choose(tester, 'Take a photo');
    expect(requests, 1);
    expect(picker.calls, [ImageSource.camera]);
  });

  testWidgets('permanent denial offers settings and never launches capture',
      (tester) async {
    permission = PermissionStatus.permanentlyDenied;
    await choose(tester, 'Take a photo');
    expect(find.text('Open settings'), findsOneWidget);
    expect(picker.calls, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('camera launch failure leaves gallery available', (tester) async {
    picker.unavailable = true;
    await choose(tester, 'Take a photo');
    expect(find.text('The camera could not be started'), findsOneWidget);
    picker.unavailable = false;
    await choose(tester, 'Choose from gallery');
    expect(picker.calls, [ImageSource.camera, ImageSource.gallery]);
    expect(requests, 1);
  });
}
