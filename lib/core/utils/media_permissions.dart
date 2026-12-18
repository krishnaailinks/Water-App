import 'package:permission_handler/permission_handler.dart';

import 'app_logger.dart';

/// Which media source the user picked in the chooser sheet.
enum MediaSource {
  /// Take a new photograph.
  camera,

  /// Pick from the device gallery.
  gallery,
}

/// Outcome of asking for access to a media source.
enum MediaPermissionResult {
  /// Access is available; proceed.
  granted,

  /// The user said no this time. Asking again later is reasonable.
  denied,

  /// The user said no permanently, or the OS blocks the prompt. The only way
  /// forward is the system settings screen.
  permanentlyDenied,
}

/// Camera permission is shared by QR scanning and photo capture. Gallery
/// picks receive a grant for one image from the system picker.
abstract final class MediaPermissions {
  static Future<MediaPermissionResult>? _cameraRequest;

  /// Requests access for [source] and reports what happened.
  static Future<MediaPermissionResult> request(MediaSource source) {
    if (source == MediaSource.gallery) {
      return Future.value(MediaPermissionResult.granted);
    }

    // Android can resume the activity before the permission result arrives.
    // Share the pending request. Never cache the user's choice across resumes.
    return _cameraRequest ??= _requestCamera().whenComplete(() {
      _cameraRequest = null;
    });
  }

  static Future<MediaPermissionResult> _requestCamera() async {
    final status = await Permission.camera.request();

    if (status.isGranted || status.isLimited) {
      return MediaPermissionResult.granted;
    }
    if (status.isPermanentlyDenied || status.isRestricted) {
      return MediaPermissionResult.permanentlyDenied;
    }
    return MediaPermissionResult.denied;
  }

  /// Opens the system settings page for this app.
  ///
  /// Returns false if the settings screen could not be opened, so the caller
  /// can say so rather than appearing to do nothing.
  static Future<bool> openSettings() async {
    try {
      return await openAppSettings();
    } on Object catch (error, stackTrace) {
      AppLog.warn('Could not open app settings', error, stackTrace);
      return false;
    }
  }
}
