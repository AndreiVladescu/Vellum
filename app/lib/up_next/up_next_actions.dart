import 'package:material_ui/material_ui.dart';

import '../data/library_repository.dart';
import '../l10n/gen/app_localizations.dart';
import '../snack_bars.dart';

/// Puts books on "Up next" and says so.
Future<void> addToUpNext(
  BuildContext context,
  LibraryRepository repository,
  List<String> bookIds,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = L10n.of(context);
  await repository.upNext.add(bookIds);
  messenger.showSnackBar(
    appSnackBar(content: Text(l10n.upNextAdded(bookIds.length))),
  );
}

/// Takes books off "Up next", with a way to put them back where they were.
Future<void> removeFromUpNext(
  BuildContext context,
  LibraryRepository repository,
  List<String> bookIds,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = L10n.of(context);
  final removed = await repository.upNext.remove(bookIds);
  if (removed.isEmpty) return;
  messenger.showSnackBar(appSnackBar(
    content: Text(l10n.upNextRemoved(removed.length)),
    action: SnackBarAction(
      label: l10n.undo,
      onPressed: () => repository.upNext.putBack(removed),
    ),
  ));
}

/// Sets a book's reading status. Finishing one that was on "Up next" takes it
/// off, which is said here with a way to put it back, as for someone about to
/// read it again. The status itself stays: only the list is undone.
Future<void> setReadingStatus(
  BuildContext context,
  LibraryRepository repository, {
  required String bookId,
  required String title,
  required ReadingStatus status,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = L10n.of(context);
  final leftUpNext = await repository.readingStatus.setStatus(bookId, status);
  if (!leftUpNext) return;
  messenger.showSnackBar(appSnackBar(
    content: Text(l10n.upNextFinished(title)),
    action: SnackBarAction(
      label: l10n.undo,
      onPressed: () => repository.upNext.putBack([bookId]),
    ),
  ));
}
