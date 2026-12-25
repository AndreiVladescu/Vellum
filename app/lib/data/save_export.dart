import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../l10n/gen/app_localizations.dart';
import '../snack_bars.dart';
import 'external_open.dart';

/// A phone has no save dialog; a file leaves through the share sheet.
bool get exportsByShareSheet =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// A file the app made, handed over the way backups are: a save dialog on
/// desktop, the share sheet on a phone.
Future<void> saveExport(
  ScaffoldMessengerState messenger,
  L10n l10n, {
  required List<int> bytes,
  required String fileName,
  required String typeLabel,
  required String extension,
  required String mimeType,
}) async {
  if (exportsByShareSheet) {
    final file = File(p.join((await getTemporaryDirectory()).path, fileName));
    await file.writeAsBytes(bytes);
    await openOrShare(file, mimeType: mimeType);
    return;
  }
  final location = await getSaveLocation(
    suggestedName: fileName,
    acceptedTypeGroups: [
      XTypeGroup(label: typeLabel, extensions: [extension]),
    ],
  );
  if (location == null) return;
  await File(location.path).writeAsBytes(bytes);
  messenger.showSnackBar(
    appSnackBar(content: Text(l10n.exportSaved(location.path))),
  );
}
