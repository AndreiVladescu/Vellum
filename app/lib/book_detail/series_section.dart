import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/library_repository.dart';
import '../l10n/formats.dart';
import '../l10n/gen/app_localizations.dart';
import 'detail_parts.dart';

/// Where this book sits in its series, and what's missing (plan 5 #17).
///
/// The gap list is the most useful thing the feature can say: not "book 2 of 5"
/// but "you're missing 2". Tapping *Set series…* edits the membership; the field
/// autocompletes over series the library already knows, so a typo doesn't create
/// a second "Dune".
class SeriesSection extends StatefulWidget {
  const SeriesSection({super.key, required this.book, required this.repository});

  final Book book;
  final LibraryRepository repository;

  @override
  State<SeriesSection> createState() => _SeriesSectionState();
}

class _SeriesSectionState extends State<SeriesSection> {
  /// Held in state, not recomputed in `build`: the gap list changes when a
  /// *sibling* is wished for or bought, which never touches this book's row —
  /// so nothing else would tell this section to look again.
  late Future<SeriesPlace?> _place = _load();

  Book get book => widget.book;
  LibraryRepository get repository => widget.repository;

  Future<SeriesPlace?> _load() => repository.seriesService.placeOf(book);

  // A block, not `=>`: setState refuses a callback that returns a Future.
  void _reload() => setState(() {
        _place = _load();
      });

  Future<void> _edit(BuildContext context) async {
    final names = await repository.seriesService.watchNames().first;
    final current = await repository.seriesService.nameOf(book.id) ?? '';
    if (!context.mounted) return;
    final nameController = TextEditingController(text: current);
    final indexController = TextEditingController(
      text: book.seriesIndex == null
          ? ''
          // Trim a trailing .0 so "2" doesn't come back as "2.0".
          : (book.seriesIndex! % 1 == 0
              ? book.seriesIndex!.toInt().toString()
              : book.seriesIndex!.toString()),
    );
    // Whether Save was pressed on a volume that isn't a number.
    var unreadable = false;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(L10n.of(dialogContext).seriesEditTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Autocomplete<String>(
                initialValue: TextEditingValue(text: current),
                optionsBuilder: (value) {
                  final q = value.text.trim().toLowerCase();
                  if (q.isEmpty) return names;
                  return names
                      .where((n) => n.toLowerCase().contains(q))
                      .toList();
                },
                onSelected: (value) => nameController.text = value,
                fieldViewBuilder:
                    (context, controller, focusNode, onFieldSubmitted) {
                  controller.addListener(
                      () => nameController.text = controller.text);
                  return TextField(
                    controller: controller,
                    focusNode: focusNode,
                    decoration: InputDecoration(
                      labelText: L10n.of(context).seriesNameLabel,
                      helperText: L10n.of(context).seriesNameHelper,
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: indexController,
                onChanged: (_) {
                  if (unreadable) setDialogState(() => unreadable = false);
                },
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: L10n.of(dialogContext).seriesVolumeLabel,
                  helperText: L10n.of(dialogContext).seriesVolumeHelper,
                  errorText: unreadable
                      ? L10n.of(dialogContext).numberUnreadable
                      : null,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(L10n.of(dialogContext).cancel),
            ),
            FilledButton(
              onPressed: () {
                // Left empty is an answer: a companion has no number.
                if (indexController.text.trim().isNotEmpty &&
                    parseDecimal(indexController.text) == null) {
                  setDialogState(() => unreadable = true);
                  return;
                }
                Navigator.pop(dialogContext, true);
              },
              child: Text(L10n.of(dialogContext).save),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;
    await repository.seriesService.setSeries(
      book.id,
      nameController.text,
      parseDecimal(indexController.text),
    );
    if (mounted) _reload();
  }

  /// Puts a missing volume on the wishlist, carrying this book's author across
  /// — a series is usually one author's, and typing it again is busywork.
  Future<void> _wishVolume(
    BuildContext context,
    SeriesPlace place,
    int volume,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    final details = await repository.detailsFor(book.id);
    await repository.wishlist.addSeriesGap(
      seriesName: place.name,
      volume: volume,
      author: details.authors.firstOrNull,
      title: l10n.wishlistGapTitle(place.name, volume),
      note: l10n.wishlistGapNote(volume, place.name),
    );
    messenger.showSnackBar(SnackBar(
      content: Text(l10n.seriesVolumeWished(place.name, volume)),
    ));
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return FutureBuilder<SeriesPlace?>(
      future: _place,
      builder: (context, snapshot) {
        final place = snapshot.data;
        if (place == null) {
          return SectionHeading(
            l10n.seriesEditTitle,
            action: TextButton.icon(
              onPressed: () => _edit(context),
              icon: const Icon(Icons.format_list_numbered, size: 20),
              label: Text(l10n.seriesSet),
            ),
          );
        }
        final index = place.index;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeading(
              l10n.seriesEditTitle,
              action: IconButton(
                icon: const Icon(Icons.edit_outlined, size: 20),
                tooltip: l10n.seriesEditTooltip,
                onPressed: () => _edit(context),
              ),
            ),
            Text(
              index == null
                  ? place.name
                  : l10n.seriesPosition(
                      place.name,
                      '${index % 1 == 0 ? index.toInt() : index}',
                      place.owned.length),
              style: theme.textTheme.bodyMedium,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            if (place.hasGaps) ...[
              const SizedBox(height: 4),
              Text(
                l10n.seriesMissingVolumes(place.gaps.join(', ')),
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.tertiary),
              ),
              // The gap list's natural next question — "so get it" — answered
              // where it's asked (plan 5 #17 feeding #21a). Volumes already
              // wished for drop out of `openGaps`, so tapping one doesn't
              // leave a chip that would add a duplicate.
              if (place.openGaps.isNotEmpty)
                Wrap(
                  spacing: 6,
                  children: [
                    for (final volume in place.openGaps)
                      ActionChip(
                        avatar:
                            const Icon(Icons.bookmark_add_outlined, size: 16),
                        label: Text(l10n.seriesWantVolume(volume)),
                        onPressed: () => _wishVolume(context, place, volume),
                      ),
                  ],
                ),
            ],
          ],
        );
      },
    );
  }
}
