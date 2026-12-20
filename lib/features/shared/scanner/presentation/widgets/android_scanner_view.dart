import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';

import '../../../../../core/extensions/build_context_x.dart';
import '../../../../../core/widgets/app_empty_state.dart';
import 'scanner_overlay.dart';

/// CameraX reports the centers in the displayed preview's coordinate system.
/// A nearby shelf label should never trigger a stock movement. Accept a single
/// distinct label whose center is inside the guide, even when its edges extend
/// beyond the guide.
Set<String> labelsInGuide(Object? raw, Size size) {
  final labels = <String>{};
  if (raw is! List || size.isEmpty) return labels;
  final guide = ScannerOverlay.windowFor(size);
  for (final row in raw) {
    if (row case [final String code, final num x, final num y]) {
      final point = Offset(x * size.width, y * size.height);
      if (guide.contains(point) && code.trim().isNotEmpty) {
        labels.add(code.trim());
      }
    }
  }
  return labels;
}

/// Android hosts the actual camera view. Flutter draws only controls and the
/// guide, without creating or resizing a scanner texture.
class AndroidScannerView extends StatefulWidget {
  const AndroidScannerView({
    super.key,
    required this.onCode,
    required this.onRetry,
    required this.resolving,
    required this.showStatus,
  });

  final ValueChanged<String> onCode;
  final VoidCallback onRetry;
  final bool resolving;
  final bool showStatus;

  @override
  State<AndroidScannerView> createState() => _AndroidScannerViewState();
}

class _AndroidScannerViewState extends State<AndroidScannerView> {
  static const viewType = 'maruti/live-camera';
  MethodChannel? _channel;
  Timer? _watchdog;
  bool _streaming = false, _frame = false, _flip = false;
  bool _flash = false, _torch = false, _multiple = false;
  String? _error;
  String? _firstFailure;
  bool get _backup => _firstFailure != null;
  Size _size = Size.zero;

  @override
  void initState() {
    super.initState();
    _watch();
  }

  void _watch() {
    _watchdog?.cancel();
    _watchdog = Timer(const Duration(seconds: 12), () {
      if (!mounted || _error != null) return;
      _fail(_channel == null
          ? 'view'
          : !_streaming
              ? 'preview'
              : 'frames');
    });
  }

  void _fail(String reason) {
    if (!mounted || _error != null) return;
    _close();
    // The replacement has a new native view and channel. It opens the lens
    // independently, so a failed reader cannot leave the viewfinder stuck.
    if (!_backup && reason != 'permission') {
      setState(() {
        _firstFailure = reason;
        _streaming = _frame = _flash = _flip = _torch = _multiple = false;
      });
      _watch();
      return;
    }
    setState(
        () => _error = _backup ? '$_firstFailure / backup-$reason' : reason);
  }

  void _close() {
    _watchdog?.cancel();
    final channel = _channel;
    _channel = null;
    if (channel == null) return;
    channel.setMethodCallHandler(null);
    // Native disposal may already have happened when switching routes.
    unawaited(channel.invokeMethod<void>('stop').catchError((Object _) {}));
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  Future<void> _invoke(String action) async {
    final channel = _channel;
    if (channel == null) return;
    try {
      await channel.invokeMethod<void>(action);
    } on Object {
      if (_channel == channel) _fail(action);
    }
  }

  void _created(int id) {
    if (!mounted || _error != null) return;
    final channel = MethodChannel('$viewType/$id');
    _channel = channel;
    channel.setMethodCallHandler((call) async {
      if (!mounted || channel != _channel) return;
      switch (call.method) {
        case 'failure':
          _fail(call.arguments as String? ?? 'camera');
        case 'controls':
          final controls = call.arguments as Map;
          setState(() {
            _flip = controls['flip'] == true;
            _flash = controls['flash'] == true;
            _torch = controls['on'] == true;
          });
        case 'streaming':
          setState(() => _streaming = true);
        case 'frame':
          setState(() => _frame = true);
        case 'labels':
          if (!_streaming || !_frame || widget.resolving) return;
          final labels = labelsInGuide(call.arguments, _size);
          if ((labels.length > 1) != _multiple) {
            setState(() => _multiple = labels.length > 1);
          }
          if (labels.length == 1) widget.onCode(labels.single);
      }
      if (_streaming && _frame) _watchdog?.cancel();
    });
    unawaited(_invoke('start'));
  }

  Widget _platformView() {
    final backup = _backup;
    return PlatformViewLink(
      key: ValueKey(backup),
      viewType: viewType,
      surfaceFactory: (_, controller) => AndroidViewSurface(
        controller: controller as AndroidViewController,
        gestureRecognizers: const {},
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      ),
      onCreatePlatformView: (params) {
        final view = PlatformViewsService.initExpensiveAndroidView(
          id: params.id,
          viewType: viewType,
          creationParams: backup ? 'compat' : 'standard',
          creationParamsCodec: const StandardMessageCodec(),
          layoutDirection: TextDirection.ltr,
          onFocus: () => params.onFocusChanged(true),
        )
          ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
          ..addOnPlatformViewCreatedListener((id) {
            if (backup == _backup) _created(id);
          });
        unawaited(view.create().catchError((Object _) {
          if (backup == _backup) _fail('view');
        }));
        return view;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final gu = Localizations.localeOf(context).languageCode == 'gu';
    if (_error != null) {
      return AppEmptyState(
        title: l10n.scanCameraFailed,
        icon: Icons.videocam_off_outlined,
        message: gu
            ? 'ફોનના કૅમેરાથી કોડનો ફોટો લો અથવા ફરી પ્રયત્ન કરો. [$_error]'
            : 'Use Phone camera below to take a picture of the code, or retry. [$_error]',
        actionLabel: l10n.actionRetry,
        onAction: widget.onRetry,
      );
    }
    return LayoutBuilder(builder: (_, box) {
      _size = box.biggest;
      final guide = ScannerOverlay.windowFor(_size);
      final status = !_streaming
          ? (_backup
              ? (gu ? 'બીજો સ્કૅનર શરૂ થાય છે' : 'Opening backup scanner')
              : (gu ? 'કૅમેરા શરૂ થાય છે' : 'Opening camera'))
          : !_frame
              ? (gu ? 'કોડ રીડર શરૂ થાય છે' : 'Starting reader')
              : _backup
                  ? (gu ? 'બીજો સ્કૅનર ચાલુ છે' : 'Backup scanner active')
                  : (gu
                      ? 'કૅમેરા અને રીડર ચાલુ છે'
                      : 'Camera and reader active');
      return Stack(fit: StackFit.expand, children: [
        _platformView(),
        ScannerOverlay(window: guide),
        if (widget.showStatus || _backup || !_streaming || !_frame)
          Positioned(
              top: 10,
              left: 12,
              right: 65,
              child: Align(
                  alignment: Alignment.centerLeft,
                  child: DecoratedBox(
                      decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(12)),
                      child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          child: Text(status,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 12)))))),
        Positioned(
            top: 6,
            right: 8,
            child: Column(children: [
              if (_flash)
                IconButton.filledTonal(
                    icon: Icon(_torch
                        ? Icons.flashlight_on_rounded
                        : Icons.flashlight_off_rounded),
                    tooltip: _torch ? l10n.scanTorchOff : l10n.scanTorchOn,
                    onPressed: () => _invoke('torch')),
              if (_flip)
                IconButton.filledTonal(
                    icon: const Icon(Icons.cameraswitch_rounded),
                    tooltip: l10n.scanFlipCamera,
                    onPressed: () {
                      setState(() {
                        _frame = false;
                        _torch = false;
                      });
                      _watch();
                      unawaited(_invoke('flip'));
                    }),
            ])),
        Positioned(
            top: guide.bottom + 8,
            left: 12,
            right: 12,
            child: IgnorePointer(
                child: Text(
                    widget.resolving
                        ? l10n.scanSearching
                        : _multiple
                            ? l10n.scanMultipleQrFound
                            : l10n.scanHint,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: Colors.white,
                        shadows: [Shadow(blurRadius: 4)])))),
      ]);
    });
  }
}
