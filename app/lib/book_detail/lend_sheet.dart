import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/library_repository.dart';
import 'copy_photos.dart';
import 'physical_copies_section.dart';
import '../l10n/gen/app_localizations.dart';

/// A bottom-sheet "mini menu" for lending, reachable straight from the book's
/// app bar so lending doesn't require scrolling to the Physical-copies section.
///
/// It uses the same per-copy loan model: each physical copy can be lent to one
/// borrower at a time and returned later (history is kept). A book with no
/// physical copy on record gets a one-tap "add a copy and lend it" path.
class LendSheet extends StatelessWidget {
  const LendSheet({super.key, required this.book, required this.repository});

  final Book book;
  final LibraryRepository repository;

  /// Creates a placeholder physical copy, then lends it — the smooth path for a
  /// book that isn't tracked on paper yet. No-ops if the borrower prompt is
  /// cancelled, so it never leaves an empty copy behind.
  Future<void> _addCopyAndLend(BuildContext context) async {
    final l10n = L10n.of(context);
    final details = await promptBorrower(context);
    if (details == null) return;
    final copyId = await repository.addPhysicalCopy(book.id);
    await repository.lendCopy(
      copyId,
      details.borrower,
      dueAt: details.dueAt,
      contact: details.contact,
      remind: details.remind,
    );
    if (details.photograph && context.mounted) {
      await addCopyPhoto(context, repository, copyId,
          caption: l10n.lendSheetPhotoCaption(details.borrower));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return SafeArea(
      child: StreamBuilder<List<PhysicalCopy>>(
        stream: repository.watchCopiesOf(book.id),
        builder: (context, snapshot) {
          final copies = snapshot.data ?? const <PhysicalCopy>[];
          return SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.lendSheetTitle(book.title),
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  if (copies.isEmpty)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.add),
                      title: Text(l10n.lendSheetLendCopy),
                      subtitle: Text(l10n.lendSheetNoCopy),
                      onTap: () => _addCopyAndLend(context),
                    )
                  else
                    for (final c in copies)
                      PhysicalCopyTile(copy: c, repository: repository),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
