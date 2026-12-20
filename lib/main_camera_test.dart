import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show appFlavor;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker_android/image_picker_android.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

import 'core/config/env.dart';
import 'core/theme/app_theme.dart';
import 'core/widgets/photo_picker.dart';
import 'features/dev/preview_client.dart';
import 'features/shared/scanner/presentation/scanner_screen.dart';
import 'l10n/generated/app_localizations.dart';
import 'main.dart' show startApp;

/// Standalone test entry point. Never selected by the Play build.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (appFlavor != 'dev' || Env.flavor != 'dev') {
    throw StateError('Only the dev flavor may run the camera test.');
  }
  final picker = ImagePickerPlatform.instance;
  if (picker is ImagePickerAndroid) picker.useAndroidPhotoPicker = true;
  runApp(const CameraTestApp());
}

class CameraTestApp extends StatefulWidget {
  const CameraTestApp({super.key});

  @override
  State<CameraTestApp> createState() => _CameraTestAppState();
}

class _CameraTestAppState extends State<CameraTestApp> {
  late final _router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, __) => const _CameraChecks()),
    GoRoute(
        path: '/scan',
        builder: (context, _) => ScannerScreen(
              productRoute: (_) => '/',
              mode: ScanMode.readLabel,
              onClose: () => context.pop(),
            )),
  ]);

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ProviderScope(
          child: MaterialApp.router(
        routerConfig: _router,
        theme: AppTheme.light,
        debugShowCheckedModeBanner: false,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ));
}

class _CameraChecks extends StatefulWidget {
  const _CameraChecks();
  @override
  State<_CameraChecks> createState() => _CameraChecksState();
}

class _CameraChecksState extends State<_CameraChecks> {
  String? _code;
  String? _photoPath;
  bool _opening = false;
  bool _failed = false;

  Future<void> _scan() async {
    final code = await context.push<String>('/scan');
    if (mounted && code != null) setState(() => _code = code);
  }

  Future<void> _photo() async {
    final photo = await PhotoPicker.choose(context, imageQuality: 80);
    if (mounted && photo != null) setState(() => _photoPath = photo.path);
  }

  Future<void> _preview() async {
    setState(() {
      _opening = true;
      _failed = false;
    });
    try {
      await startApp(
          httpClient: PreviewClient(http.Client(), Uri.parse(Env.supabaseUrl)));
    } catch (_) {
      if (mounted) {
        setState(() {
          _opening = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final gu = Localizations.localeOf(context).languageCode == 'gu';
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Maruti Water Test 2')),
      body: SafeArea(
          child: ListView(
        padding: const EdgeInsets.all(22),
        children: [
          Text(gu ? 'કૅમેરાની તપાસ' : 'Camera check',
              style: theme.textTheme.headlineMedium),
          const SizedBox(height: 8),
          Text(gu
              ? 'કૅમેરાની મંજૂરી આપો અને કોડ સ્કૅન કરો. સ્ક્રીન કાળી રહે તો ફોનના કૅમેરાથી કોડનો ફોટો લો. બંને તપાસ ઑફલાઇન ચાલે છે.'
              : 'Allow the camera, then scan a label. If the live preview stays black, tap Phone camera and take a picture of the code. Both checks work offline.'),
          const SizedBox(height: 24),
          FilledButton.icon(
              onPressed: _opening ? null : _scan,
              icon: const Icon(Icons.qr_code_scanner),
              label:
                  Text(gu ? 'QR કે બારકોડ સ્કૅન કરો' : 'Scan QR or barcode')),
          if (_code != null)
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child:
                    SelectableText(_code!, style: theme.textTheme.titleLarge)),
          const SizedBox(height: 12),
          OutlinedButton.icon(
              onPressed: _opening ? null : _photo,
              icon: const Icon(Icons.photo_camera_outlined),
              label: Text(
                  gu ? 'ફોટો લો અથવા પસંદ કરો' : 'Take or select a photo')),
          if (_photoPath != null) ...[
            const SizedBox(height: 12),
            ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.file(File(_photoPath!),
                    cacheWidth: 720,
                    height: 220,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => Text(
                        gu ? 'ફોટો ખૂલ્યો નહીં' : 'Could not display photo.'))),
          ],
          const Divider(height: 52),
          Text(gu ? 'ઍપની તપાસ' : 'App preview',
              style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(gu
              ? 'અહીં લાઇવ ડેટા જોઈ શકાશે. ફેરફાર, અપલોડ અને સ્ટૉકની કપાત બંધ છે. કૅમેરાની તપાસ માટે ઍપ બંધ કરીને ફરી ખોલો.'
              : 'Uses live data. Saving changes, uploading and stock deductions are blocked. Close and reopen the app to return to this screen.'),
          const SizedBox(height: 12),
          OutlinedButton(
              onPressed: _opening ? null : _preview,
              child:
                  Text(gu ? 'ફક્ત જોવા માટે ઍપ ખોલો' : 'Open read-only app')),
          if (_opening) const LinearProgressIndicator(),
          if (_failed)
            Text(gu
                ? 'ઍપ ફરી ખોલીને પ્રયાસ કરો.'
                : 'Reopen the app and try again.'),
        ],
      )),
    );
  }
}
