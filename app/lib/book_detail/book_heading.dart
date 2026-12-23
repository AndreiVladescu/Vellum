import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/library_repository.dart';
import '../l10n/gen/app_localizations.dart';
import '../server/connection_store.dart';
import '../settings/app_settings.dart';
import '../shelf/author_page.dart';
import 'genres_section.dart';
import 'status_and_rating.dart';

/// Who the book is: title, author, status and rating, description and genres.
class BookHeading extends StatelessWidget {
  const BookHeading({
    super.key,
    required this.book,
    required this.repository,
    required this.titleSize,
    this.settings,
    this.connection,
    this.onGenreTap,
    this.descriptionLines,
  });

  final Book book;
  final LibraryRepository repository;
  final AppSettingsStore? settings;
  final ServerConnection? connection;
  final void Function(String genre)? onGenreTap;

  /// The title's size in a window with room to spare. A long title, or a large
  /// text setting, makes it smaller; see [_titleStyle].
  final double titleSize;

  /// Lines of description to show before "Show all of it"; null shows it all.
  final int? descriptionLines;

  TextStyle? _titleStyle(BuildContext context) {
    final base = Theme.of(context).textTheme.headlineLarge;
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final size = book.title.length > 60 ? titleSize * 0.7 : titleSize;
    // The title is large already, so a large text setting mostly leaves it
    // alone rather than doubling it into one word a line.
    return base?.copyWith(fontSize: math.max(size / scale, 24), height: 1.1);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subtitle = book.subtitle;
    final description = book.description;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(book.title, style: _titleStyle(context)),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 6),
          Text(subtitle, style: theme.textTheme.titleMedium),
        ],
        _Authors(
          bookId: book.id,
          repository: repository,
          settings: settings,
          connection: connection,
        ),
        const SizedBox(height: 8),
        StatusAndRating(book: book, repository: repository),
        if (description != null) ...[
          const SizedBox(height: 12),
          _Description(description, maxLines: descriptionLines),
        ],
        const SizedBox(height: 12),
        GenresSection(
          repository: repository,
          bookId: book.id,
          onGenreTap: onGenreTap,
        ),
      ],
    );
  }
}

/// The authors, each name a way to everything else of theirs.
class _Authors extends StatelessWidget {
  const _Authors({
    required this.bookId,
    required this.repository,
    this.settings,
    this.connection,
  });

  final String bookId;
  final LibraryRepository repository;
  final AppSettingsStore? settings;
  final ServerConnection? connection;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.titleMedium
        ?.copyWith(fontSize: 18, fontWeight: FontWeight.w400);
    return FutureBuilder<BookDetails>(
      future: repository.detailsFor(bookId),
      builder: (context, snapshot) {
        // Hold the line's place until the names are here, so the page doesn't
        // jump when they arrive.
        if (!snapshot.hasData) return const SizedBox(height: 44);
        final authors = snapshot.data!.authors;
        return Wrap(
          children: [
            for (final (i, name) in authors.indexed)
              InkWell(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => AuthorPage(
                      author: name,
                      repository: repository,
                      settings: settings,
                      connection: connection,
                    ),
                  ),
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10, right: 6),
                    child: Text(
                      // The comma belongs to the name before it, so a wrapped
                      // list never starts a line with one.
                      i < authors.length - 1 ? '$name,' : name,
                      style: style?.copyWith(color: theme.colorScheme.primary),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// The description, cut after [maxLines] with a button for the whole of it.
///
/// Beside the jacket it is cut because the wall grows with its text, and a
/// long blurb would leave the book standing a screen below its own title.
class _Description extends StatelessWidget {
  const _Description(this.text, {this.maxLines});

  final String text;
  final int? maxLines;

  void _showAll(BuildContext context) => showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(L10n.of(dialogContext).detailAbout),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(child: Text(text)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(
                MaterialLocalizations.of(dialogContext).closeButtonLabel,
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.6);
    final lines = maxLines;
    return ConstrainedBox(
      // About 60 characters a line, past which the eye loses its place.
      constraints: BoxConstraints(
        maxWidth: 540 * MediaQuery.textScalerOf(context).scale(16) / 16,
      ),
      child: lines == null
          ? Text(text, style: style)
          : LayoutBuilder(
              builder: (context, constraints) {
                // Laid out once off screen, only to learn whether it is cut.
                final painter = TextPainter(
                  text: TextSpan(
                    text: text,
                    style: DefaultTextStyle.of(context).style.merge(style),
                  ),
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                  maxLines: lines,
                )..layout(maxWidth: constraints.maxWidth);
                final cut = painter.didExceedMaxLines;
                painter.dispose();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      text,
                      style: style,
                      maxLines: lines,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (cut)
                      TextButton(
                        onPressed: () => _showAll(context),
                        child: Text(L10n.of(context).detailShowAll),
                      ),
                  ],
                );
              },
            ),
    );
  }
}
