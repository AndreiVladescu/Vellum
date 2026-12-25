import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/gen/app_localizations.dart';
import 'cover_reader.dart';

/// Gets a picture of a book and reads what is printed on it. The screens take
/// one as a parameter, so a test can hand them a cover without a camera.
class CoverScanner {
  const CoverScanner();

  /// Whether this device can read text in a picture at all. The buttons are
  /// only shown where it can.
  Future<bool> available() => coverReaderAvailable();

  /// Asks for a picture and reads it. Null when the reader backed out or the
  /// picture could not be had, in which case they have been told.
  ///
  /// [onReading] is called once there is a picture: reading takes a second or
  /// two, and the screen behind should say so.
  Future<CoverText?> scan(BuildContext context, {VoidCallback? onReading}) async {
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    try {
      final source = await _askSource(context);
      if (source == null) return null;
      final shot = await ImagePicker().pickImage(
        source: source,
        // Enough for the small print of an ISBN, and no more to work through.
        maxWidth: 2400,
        maxHeight: 2400,
        imageQuality: 92,
      );
      if (shot == null) return null;
      onReading?.call();
      try {
        return readCoverText(await readPicture(shot.path));
      } finally {
        // The camera's picture was only for reading. One the reader chose from
        // a folder is their own file, and stays.
        if (source == ImageSource.camera) await _discard(shot.path);
      }
    } on Exception catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.coverScanFailed('$e'))),
      );
      return null;
    }
  }

  Future<void> _discard(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // In the cache folder; the system clears it.
    }
  }

  /// Camera or gallery on a phone. A computer has only files.
  Future<ImageSource?> _askSource(BuildContext context) async {
    if (!Platform.isAndroid && !Platform.isIOS) return ImageSource.gallery;
    return showModalBottomSheet<ImageSource>(
      context: context,
      builder: (sheetContext) {
        final l10n = L10n.of(sheetContext);
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_camera_outlined),
                title: Text(l10n.copyPhotosTake),
                onTap: () => Navigator.of(sheetContext).pop(ImageSource.camera),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: Text(l10n.copyPhotosChoose),
                onTap: () => Navigator.of(sheetContext).pop(ImageSource.gallery),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Text(
                  l10n.coverScanHint,
                  style: Theme.of(sheetContext).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
