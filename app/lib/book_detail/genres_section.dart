import 'package:material_ui/material_ui.dart';

import '../data/library_repository.dart';
import '../widgets/page_insets.dart';
import '../l10n/gen/app_localizations.dart';

/// Editable genre ("tag") chips for a book. Each genre is removable (the ✕),
/// tapping one filters the shelf by it, and "Add" at the end opens a
/// sheet to attach an existing or brand-new genre. Reactive: the chips follow
/// [LibraryRepository.watchGenresOf], so add/remove shows instantly.
class GenresSection extends StatelessWidget {
  const GenresSection({
    super.key,
    required this.repository,
    required this.bookId,
    this.onGenreTap,
  });

  final LibraryRepository repository;
  final String bookId;

  /// Tapping a genre chip closes the book page and filters the shelf by it.
  final void Function(String genre)? onGenreTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder<List<String>>(
      stream: repository.watchGenresOf(bookId),
      initialData: const [],
      builder: (context, snapshot) {
        final genres = snapshot.data ?? const [];
        return Wrap(
          // No gap between rows: a chip is 48 tall to the finger and only
          // looks smaller, so the rows already stand apart.
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final genre in genres)
              InputChip(
                label: Text(genre),
                backgroundColor: Colors.transparent,
                labelStyle: theme.textTheme.labelLarge
                    ?.copyWith(color: theme.colorScheme.onSurface),
                // Tap to filter the shelf by this genre…
                onPressed: onGenreTap == null
                    ? null
                    : () {
                        Navigator.of(context).pop();
                        onGenreTap!(genre);
                      },
                // …and the ✕ removes it from the book.
                onDeleted: () => repository.removeGenre(bookId, genre),
              ),
            Tooltip(
              message: L10n.of(context).genresAddTitle,
              child: TextButton.icon(
                onPressed: () => _openAddSheet(context),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                icon: const Icon(Icons.add, size: 20),
                label: Text(L10n.of(context).genresAdd),
              ),
            ),
          ],
        );
      },
    );
  }

  void _openAddSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _AddGenreSheet(repository: repository, bookId: bookId),
    );
  }
}

/// Bottom sheet to add genres to a book: type a new one (Enter to add), or tap
/// a suggestion drawn from genres already used elsewhere in the library. Stays
/// open so several can be added in a row.
class _AddGenreSheet extends StatefulWidget {
  const _AddGenreSheet({required this.repository, required this.bookId});

  final LibraryRepository repository;
  final String bookId;

  @override
  State<_AddGenreSheet> createState() => _AddGenreSheetState();
}

class _AddGenreSheetState extends State<_AddGenreSheet> {
  final _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _add(String name) async {
    if (name.trim().isEmpty) return;
    await widget.repository.addGenre(widget.bookId, name);
    _controller.clear();
    if (mounted) setState(() => _query = '');
  }

  @override
  Widget build(BuildContext context) {
    final bottom = sheetBottomInset(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Everything but Done scrolls: a big library has more genres than
          // fit, least of all over a phone's keyboard.
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(L10n.of(context).genresAddTitle, style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _controller,
                    autofocus: true,
                    textCapitalization: TextCapitalization.words,
                    decoration: InputDecoration(
                      hintText: L10n.of(context).genresAddHint,
                      prefixIcon: const Icon(Icons.sell_outlined),
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() => _query = v),
                    onSubmitted: _add,
                  ),
                  const SizedBox(height: 12),
                  // Suggestions: existing genres the book doesn't already have,
                  // narrowed by what's typed, so you reuse tags instead of duplicating.
                  StreamBuilder<List<String>>(
                    stream: widget.repository.watchAllGenreNames(),
                    initialData: const [],
                    builder: (context, allSnap) {
                      return StreamBuilder<List<String>>(
                        stream: widget.repository.watchGenresOf(widget.bookId),
                        initialData: const [],
                        builder: (context, mineSnap) {
                          final mine = (mineSnap.data ?? const []).toSet();
                          final q = _query.trim().toLowerCase();
                          final suggestions = [
                            for (final g in allSnap.data ?? const [])
                              if (!mine.contains(g) &&
                                  (q.isEmpty || g.toLowerCase().contains(q)))
                                g,
                          ];
                          if (suggestions.isEmpty) return const SizedBox.shrink();
                          return Align(
                            alignment: Alignment.centerLeft,
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final g in suggestions)
                                  ActionChip(
                                    label: Text(g),
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () => _add(g),
                                  ),
                              ],
                            ),
                          );
                        },
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(L10n.of(context).genresDone),
            ),
          ),
        ],
      ),
    );
  }
}
