import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/external_open.dart';
import '../data/library_repository.dart';
import '../l10n/gen/app_localizations.dart';
import '../snack_bars.dart';
import 'csv_export.dart';

/// Which books an export can be of. [selected] and [shown] are null when
/// there is nothing to narrow to.
class CsvExportScope {
  const CsvExportScope({this.selected, this.shown});

  final Set<String>? selected;
  final Set<String>? shown;
}

typedef _Choice = ({Set<String>? ids, bool trash, bool notes});

/// Asks what to export, then saves it (desktop) or shares it (phone).
Future<void> exportCsv(
  BuildContext context,
  LibraryRepository repository, {
  CsvExportScope scope = const CsvExportScope(),
}) async {
  final choice = await showDialog<_Choice>(
    context: context,
    builder: (_) => CsvExportDialog(scope: scope),
  );
  if (choice == null || !context.mounted) return;
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    final bytes = await CsvExport.build(
      repository,
      ids: choice.ids,
      includeTrash: choice.trash,
      includePrivateNotes: choice.notes,
    );
    await saveTextExport(
      messenger,
      l10n,
      bytes: bytes,
      fileName: 'vellum-books.csv', // i18n-ignore: file name
      typeLabel: 'CSV', // i18n-ignore: format name
      extension: 'csv',
      mimeType: 'text/csv',
    );
  } catch (e) {
    messenger.showSnackBar(appSnackBar(content: Text(l10n.exportFailed('$e'))));
  }
}

/// A file the app made, handed over the way backups are: a save dialog on
/// desktop, the share sheet on a phone, which has no save dialog.
Future<void> saveTextExport(
  ScaffoldMessengerState messenger,
  L10n l10n, {
  required List<int> bytes,
  required String fileName,
  required String typeLabel,
  required String extension,
  required String mimeType,
}) async {
  if (defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS) {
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

enum _Which { all, selected, shown }

class CsvExportDialog extends StatefulWidget {
  const CsvExportDialog({super.key, required this.scope});

  final CsvExportScope scope;

  @override
  State<CsvExportDialog> createState() => _CsvExportDialogState();
}

class _CsvExportDialogState extends State<CsvExportDialog> {
  late _Which _which =
      widget.scope.selected != null ? _Which.selected : _Which.all;
  bool _trash = false;
  bool _notes = false;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final scope = widget.scope;
    final narrower = scope.selected != null || scope.shown != null;
    return AlertDialog(
      title: Text(l10n.exportTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.exportBody),
          const SizedBox(height: 8),
          if (narrower)
            RadioGroup<_Which>(
              groupValue: _which,
              onChanged: (v) => setState(() => _which = v!),
              child: Column(
                children: [
                  RadioListTile(
                    value: _Which.all,
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.exportAll),
                  ),
                  if (scope.selected case final ids?)
                    RadioListTile(
                      value: _Which.selected,
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.exportSelected(ids.length)),
                    ),
                  if (scope.shown case final ids?)
                    RadioListTile(
                      value: _Which.shown,
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.exportShown(ids.length)),
                    ),
                ],
              ),
            ),
          CheckboxListTile(
            value: _notes,
            onChanged: (v) => setState(() => _notes = v!),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(l10n.exportNotes),
          ),
          // A selection or a filtered shelf never holds trashed books.
          if (_which == _Which.all)
            CheckboxListTile(
              value: _trash,
              onChanged: (v) => setState(() => _trash = v!),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(l10n.exportTrash),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop<_Choice>(context, (
            ids: switch (_which) {
              _Which.all => null,
              _Which.selected => scope.selected,
              _Which.shown => scope.shown,
            },
            trash: _which == _Which.all && _trash,
            notes: _notes,
          )),
          child: Text(l10n.exportAction),
        ),
      ],
    );
  }
}
