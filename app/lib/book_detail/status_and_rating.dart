import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/library_repository.dart';
import '../l10n/formats.dart';
import '../l10n/gen/app_localizations.dart';
import '../l10n/labels.dart';
import '../up_next/up_next_actions.dart';

/// Reading status and rating (plan 5 #18).
///
/// Both are the reader's own judgement, so both are one tap and neither is ever
/// set behind their back: the only automatic transition in the app is
/// unread → reading when a book is opened, and "finished" is *offered* near the
/// end rather than assumed (see [ReadingStatusService]).
class StatusAndRating extends StatelessWidget {
  const StatusAndRating({
    super.key,
    required this.book,
    required this.repository,
  });

  final Book book;
  final LibraryRepository repository;

  void _setStatus(BuildContext context, ReadingStatus status) =>
      setReadingStatus(context, repository,
          bookId: book.id, title: book.title, status: status);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = L10n.of(context);
    final status = ReadingStatus.parse(book.status);
    final wanted = WishlistService.isWanted(book);
    final offerFinish =
        !wanted && ReadingStatusService.shouldOfferFinished(book);
    final finishedAt = book.finishedAt;
    final quiet =
        theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // A Wrap so the stars and the date drop to lines of their own when
        // they don't fit.
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          children: [
            PopupMenuButton<ReadingStatus>(
              tooltip: l10n.detailReadingStatus,
              onSelected: (choice) => _setStatus(context, choice),
              itemBuilder: (context) => [
                // Owned states only; "wanted" is offered separately below,
                // because it is about ownership rather than reading
                // (plan 5 #21a).
                for (final option in ReadingStatus.ownedStates)
                  PopupMenuItem(
                    value: option,
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(option.labelOf(l10n)),
                      subtitle: Text(option.descriptionOf(l10n)),
                      trailing:
                          option == status ? const Icon(Icons.check) : null,
                    ),
                  ),
              ],
              child: Chip(
                backgroundColor: Colors.transparent,
                labelStyle: theme.textTheme.labelLarge
                    ?.copyWith(color: scheme.onSurface),
                avatar: Icon(Icons.bookmark_border,
                    size: 18, color: scheme.onSurface),
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: Text(status.labelOf(l10n))),
                    const SizedBox(width: 4),
                    Icon(Icons.expand_more,
                        size: 18, color: scheme.onSurfaceVariant),
                  ],
                ),
              ),
            ),
            // The stars keep together, and wrap among themselves only when
            // not even five of them fit.
            Wrap(
              children: [
                // Five taps, not a slider: a rating is a choice among five,
                // and a slider invites precision the scale doesn't have.
                for (var star = 1; star <= 5; star++)
                  IconButton(
                    // 44 wide rather than 48, so the five read as one row.
                    constraints:
                        const BoxConstraints(minWidth: 44, minHeight: 44),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    tooltip: l10n.detailRatingStars(star),
                    color: scheme.primary,
                    icon: Icon(
                      (book.rating ?? 0) >= star
                          ? Icons.star
                          : Icons.star_border,
                      size: 22,
                    ),
                    // Tapping the current rating clears it — otherwise a
                    // mis-tapped rating can never be taken back.
                    onPressed: () => repository.readingStatus.setRating(
                      book.id,
                      book.rating == star ? null : star,
                    ),
                  ),
              ],
            ),
            if (finishedAt != null)
              Text(
                book.readCount > 1
                    ? l10n.detailFinishedOnTimes(
                        l10n.formatDate(finishedAt), book.readCount)
                    : l10n.detailFinishedOn(l10n.formatDate(finishedAt)),
                style: quiet,
              ),
            // How far in, for a book under way. The Read button only has room
            // to say "Resume".
            if (status != ReadingStatus.finished &&
                book.readingProgress != null)
              _Progress(book: book, repository: repository, style: quiet),
          ],
        ),
        if (offerFinish)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: FilledButton.tonalIcon(
              onPressed: () => _setStatus(context, ReadingStatus.finished),
              icon: const Icon(Icons.check),
              label: Text(l10n.detailMarkFinished),
            ),
          ),
        // A wanted book says so plainly, and offers the one transition that
        // matters (plan 5 #21a). Attaching a file or adding a copy does this
        // by itself — this is for the physical book you bought and haven't
        // catalogued yet.
        if (wanted)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  l10n.detailWishlistNote,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: scheme.tertiary),
                ),
                FilledButton.tonalIcon(
                  onPressed: () => repository.wishlist.markOwned(book.id),
                  icon: const Icon(Icons.library_add_check_outlined),
                  label: Text(l10n.detailIOwnThisNow),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// "42% read, page 214". Needs the book's files only to know whether the
/// position counts pages or chapters.
class _Progress extends StatelessWidget {
  const _Progress({required this.book, required this.repository, this.style});

  final Book book;
  final LibraryRepository repository;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<BookFile>>(
      stream: repository.watchFilesOf(book.id),
      builder: (context, snapshot) {
        final files = snapshot.data;
        if (files == null) return const SizedBox.shrink();
        return Text(
          L10n.of(context).detailProgress(
            (book.readingProgress! * 100).round(),
            readingUnitForFormats([for (final f in files) f.format]),
            book.lastReadPage ?? 0,
          ),
          style: style,
        );
      },
    );
  }
}
