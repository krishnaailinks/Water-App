import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../extensions/build_context_x.dart';
import '../theme/app_spacing.dart';
import '../utils/app_logger.dart';
import '../utils/media_permissions.dart';
import 'app_confirm_dialog.dart';
import 'app_snackbar.dart';

/// Shares the Android capture and gallery flow between products and tickets.
abstract final class PhotoPicker {
  // image_picker can only handle one pending Android activity result.
  static bool _busy = false;

  static Future<XFile?> choose(BuildContext context,
      {int? imageQuality, MediaSource? initialSource}) async {
    if (_busy) return null;
    _busy = true;
    final l10n = context.l10n;
    try {
      final source = initialSource ??
          await showModalBottomSheet<MediaSource>(
            context: context,
            builder: (sheetContext) => SafeArea(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(Spacing.x5),
                      child: Text(
                        l10n.chooseSourceTitle,
                        style: sheetContext.textTheme.titleMedium,
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.photo_camera_outlined),
                      title: Text(l10n.sourceCamera),
                      onTap: () =>
                          Navigator.pop(sheetContext, MediaSource.camera),
                    ),
                    ListTile(
                      leading: const Icon(Icons.photo_library_outlined),
                      title: Text(l10n.sourceGallery),
                      onTap: () =>
                          Navigator.pop(sheetContext, MediaSource.gallery),
                    ),
                    const SizedBox(height: Spacing.x3),
                  ],
                ),
              ),
            ),
          );
      if (source == null || !context.mounted) return null;
      final permission = await MediaPermissions.request(source);
      if (!context.mounted) return null;
      switch (permission) {
        case MediaPermissionResult.permanentlyDenied:
          final open = await AppConfirmDialog.show(
            context,
            title: l10n.permissionCameraTitle,
            message: l10n.permissionCameraBody,
            confirmLabel: l10n.permissionOpenSettings,
          );
          if (open && context.mounted) {
            final launched = await MediaPermissions.openSettings();
            if (!launched && context.mounted) {
              AppSnackbar.error(context, l10n.permissionSettingsFailed);
            }
          }
          return null;
        case MediaPermissionResult.denied:
          AppSnackbar.error(context, l10n.permissionCameraTitle);
          return null;
        case MediaPermissionResult.granted:
          return await ImagePicker().pickImage(
            source: source == MediaSource.camera
                ? ImageSource.camera
                : ImageSource.gallery,
            maxWidth: 3000,
            maxHeight: 3000,
            imageQuality: imageQuality,
          );
      }
    } on Object catch (error, stackTrace) {
      AppLog.warn('Image selection failed', error, stackTrace);
      if (context.mounted) {
        final unavailable =
            error is PlatformException && error.code == 'no_available_camera';
        AppSnackbar.error(
          context,
          unavailable ? l10n.scanCameraFailed : l10n.errorGenericTitle,
        );
      }
      return null;
    } finally {
      _busy = false;
    }
  }
}
