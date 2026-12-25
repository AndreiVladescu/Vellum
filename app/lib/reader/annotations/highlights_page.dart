import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../book_detail/book_detail_page.dart';
import '../../data/database.dart';
import '../../data/library_repository.dart';
import '../../data/save_export.dart';
import '../../l10n/formats.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../l10n/labels.dart';
import '../../server/connection_store.dart';
import '../../settings/app_settings.dart';
import '../../snack_bars.dart';
import '../../widgets/adaptive.dart';
import '../epub_reader_page.dart';
import '../reader_page.dart';
import 'annotation_locator.dart';
import 'highlight_palette.dart';
import 'library_marks.dart';
import 'markdown_export.dart';

/// Every highlight, note and bookmark in the library on one page, with the
/// private note of each book.
class HighlightsPage extends StatefulWidget {
  const HighlightsPage({
    super.key,
    required this.repository,
    this.settings,
    this.connection,
    this.marks,
  });

  final LibraryRepository repository;
  final AppSettingsStore? settings;
  final ServerConnection? connection;

  /// The marks to show in place of the library's, for tests.
  final Stream<List<LibraryMark>>? marks;

  @override
  State<HighlightsPage> createState() => _HighlightsPageState();
}

class _HighlightsPageState extends State<HighlightsPage> {
  late final Stream<List<LibraryMark>> _marks =
      widget.marks ?? watchLibraryMarks(widget.repository);
  final _search = TextEditingController();

  // Bookmarks start off: they have no words and would bury the rest.
  final Set<MarkKind> _kinds = {
    MarkKind.highlight,
    MarkKind.note,
    MarkKind.privateNote,
  };
  final Set<HighlightColor> _colours = {};
  bool _byBook = false;

  List<LibraryMark> _all = const [];
  List<LibraryMark> _shown = const [];

  /// [_shown] with a heading (a `String`) before each book when by book.
  List<Object> _rows = const [];
  Object? _rowsFor;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Filters once per change of the marks or of the filters, not once per
  /// build: the keyboard coming up rebuilds the page many times over.
  void _refresh(List<LibraryMark> all) {
    final key = (
      identityHashCode(all),
      _search.text,
      _byBook,
      Object.hashAllUnordered(_kinds),
      Object.hashAllUnordered(_colours),
    );
    if (key == _rowsFor) return;
    _rowsFor = key;
    _all = all;
    _shown = filterMarks(
      all,
      kinds: _kinds,
      colours: _colours,
      query: _search.text,
      byBook: _byBook,
    );
    if (!_byBook) {
      _rows = _shown;
      return;
    }
    String? book;
    _rows = [
      for (final m in _shown) ...[
        if (m.bookId != book && (book = m.bookId).isNotEmpty) m.title,
        m,
      ],
    ];
  }

  /// What is shown, as Markdown: a section per book, in the order on screen.
  Future<String> _markdown() async {
    final l10n = L10n.of(context);
    final shown = _shown;
    final db = widget.repository.db;
    final books = {
      for (final b in await db.select(db.books).get()) b.id: b,
    };
    final order = <String>{for (final m in shown) m.bookId};
    final byBook = <String, List<Annotation>>{};
    final privateNotes = <String, String>{};
    final authors = <String, List<String>>{};
    for (final m in shown) {
      authors[m.bookId] = m.authors;
      final annotation = m.annotation;
      if (annotation == null) {
        privateNotes[m.bookId] = m.note!;
      } else {
        (byBook[m.bookId] ??= []).add(annotation);
      }
    }
    return MarkdownExport.forLibrary(
      l10n: l10n,
      books: [for (final id in order) ?books[id]],
      byBook: byBook,
      authorsByBook: authors,
      privateNotes: privateNotes,
    );
  }

  void _say(ScaffoldMessengerState messenger, String message) =>
      messenger.showSnackBar(appSnackBar(content: Text(message)));

  Future<void> _copyShown() async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: await _markdown()));
      _say(messenger, l10n.annotationsCopied);
    } catch (_) {
      // Android refuses a very large clipboard.
      _say(messenger, l10n.highlightsTooMuchToCopy);
    }
  }

  Future<void> _exportShown() async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await saveExport(
        messenger,
        l10n,
        bytes: utf8.encode(await _markdown()),
        fileName: 'vellum-highlights.md', // i18n-ignore: file name
        typeLabel: 'Markdown', // i18n-ignore: format name
        extension: 'md',
        mimeType: 'text/markdown',
      );
    } catch (e) {
      _say(messenger, l10n.exportFailed('$e'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return StreamBuilder<List<LibraryMark>>(
      stream: _marks,
      builder: (context, snapshot) {
        _refresh(snapshot.data ?? _all);
        final empty = _shown.isEmpty;
        return Scaffold(
          appBar: AppBar(
            title: Text(l10n.highlightsTitle),
            actions: [
              PopupMenuButton<bool>(
                icon: const Icon(Icons.sort),
                tooltip: l10n.highlightsOrder,
                initialValue: _byBook,
                onSelected: (v) => setState(() => _byBook = v),
                itemBuilder: (context) => [
                  PopupMenuItem(value: false, child: Text(l10n.highlightsNewest)),
                  PopupMenuItem(value: true, child: Text(l10n.highlightsByBook)),
                ],
              ),
              PopupMenuButton<VoidCallback>(
                enabled: !empty,
                onSelected: (run) => run(),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: _copyShown,
                    child: Text(l10n.highlightsCopyShown),
                  ),
                  PopupMenuItem(
                    value: _exportShown,
                    child: Text(exportsByShareSheet
                        ? l10n.highlightsShareShown
                        : l10n.highlightsExportShown),
                  ),
                ],
              ),
            ],
          ),
          body: !snapshot.hasData
              ? const SizedBox.expand()
              : CustomScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    SliverPadding(
                      // The system bar is only below the list, not here.
                      padding: readableInsets(context,
                              const EdgeInsets.fromLTRB(16, 8, 16, 0)) -
                          EdgeInsets.only(
                              bottom: MediaQuery.viewPaddingOf(context).bottom),
                      sliver: SliverToBoxAdapter(child: _filters(context)),
                    ),
                    if (empty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              _all.isEmpty
                                  ? l10n.highlightsEmpty
                                  : l10n.highlightsNoMatch,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: readableInsets(
                            context, const EdgeInsets.only(bottom: 16)),
                        sliver: SliverList.builder(
                          itemCount: _rows.length,
                          itemBuilder: (context, i) => switch (_rows[i]) {
                            final String title => _BookHeading(title),
                            final LibraryMark mark => _MarkTile(
                                key: ValueKey(mark.id),
                                mark: mark,
                                showTitle: !_byBook,
                                onOpen: () => openMark(
                                  context,
                                  widget.repository,
                                  mark,
                                  settings: widget.settings,
                                  connection: widget.connection,
                                ),
                                onOpenBook: () => _openBookPage(
                                  context,
                                  widget.repository,
                                  mark.bookId,
                                  settings: widget.settings,
                                  connection: widget.connection,
                                ),
                              ),
                            _ => const SizedBox.shrink(),
                          },
                        ),
                      ),
                  ],
                ),
        );
      },
    );
  }

  Widget _filters(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    String kindLabel(MarkKind k) => switch (k) {
          MarkKind.highlight => l10n.highlightsKindHighlights,
          MarkKind.note => l10n.highlightsKindNotes,
          MarkKind.bookmark => l10n.highlightsKindBookmarks,
          MarkKind.privateNote => l10n.highlightsKindPrivate,
        };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: l10n.highlightsSearch,
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _search.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: l10n.clearSearchAndFilters,
                    onPressed: () => setState(_search.clear),
                  ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final kind in MarkKind.values)
              FilterChip(
                label: Text(kindLabel(kind)),
                selected: _kinds.contains(kind),
                onSelected: (on) => setState(
                    () => on ? _kinds.add(kind) : _kinds.remove(kind)),
              ),
          ],
        ),
        Wrap(
          spacing: 4,
          children: [
            for (final colour in HighlightColor.values)
              _ColourDot(
                colour: colour,
                selected: _colours.contains(colour),
                onTap: () => setState(() => _colours.contains(colour)
                    ? _colours.remove(colour)
                    : _colours.add(colour)),
              ),
          ],
        ),
        Text(l10n.highlightsCount(_shown.length), style: muted),
        Text(l10n.notesPrivate, style: muted),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _ColourDot extends StatelessWidget {
  const _ColourDot({
    required this.colour,
    required this.selected,
    required this.onTap,
  });

  final HighlightColor colour;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      child: IconButton(
        tooltip: l10n.highlightsColour(colour.labelOf(l10n)),
        onPressed: onTap,
        icon: Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: colour.color,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? scheme.onSurface : scheme.outlineVariant,
              width: selected ? 3 : 1,
            ),
          ),
          child: selected
              ? const Icon(Icons.check, size: 16, color: Colors.black)
              : null,
        ),
      ),
    );
  }
}

class _BookHeading extends StatelessWidget {
  const _BookHeading(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
      );
}

class _MarkTile extends StatelessWidget {
  const _MarkTile({
    super.key,
    required this.mark,
    required this.showTitle,
    required this.onOpen,
    required this.onOpenBook,
  });

  final LibraryMark mark;
  final bool showTitle;
  final VoidCallback onOpen;
  final VoidCallback onOpenBook;

  String _what(L10n l10n) => switch (mark.kind) {
        MarkKind.highlight => l10n.annotationKindHighlight,
        MarkKind.note => l10n.annotationKindNote,
        MarkKind.bookmark => l10n.annotationKindBookmark,
        MarkKind.privateNote => l10n.highlightsPrivateNote,
      };

  String? _where(L10n l10n) {
    final page = mark.annotation?.page;
    final chapter = mark.annotation?.chapter;
    if (page != null) return l10n.annotationsPage(page);
    if (chapter != null) return l10n.annotationsChapter(chapter + 1);
    return null;
  }

  /// The words and where they come from, for copying and sharing.
  String _asText(L10n l10n) => [
        mark.quote,
        mark.note,
        ['— ${mark.title}', ?_where(l10n)].join(', '), // i18n-ignore
      ].nonNulls.join('\n\n');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final text = theme.textTheme.bodyMedium;
    final quote = mark.quote;
    final note = mark.note;
    final colour = mark.colour;
    return InkWell(
      onTap: onOpen,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    if (quote != null)
                      Text(
                        quote,
                        maxLines: 6,
                        overflow: TextOverflow.ellipsis,
                        style: text?.copyWith(
                          height: 1.45,
                          backgroundColor:
                              colour?.color.withValues(alpha: 0.4),
                        ),
                      ),
                    if (note != null)
                      Text(note,
                          maxLines: 6,
                          overflow: TextOverflow.ellipsis,
                          style: text),
                    Text(
                      [
                        _what(l10n),
                        ?_where(l10n),
                        if (showTitle) mark.title,
                        l10n.formatDate(mark.date),
                      ].join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            PopupMenuButton<String>(
              onSelected: (choice) async {
                switch (choice) {
                  case 'copy':
                    await Clipboard.setData(
                        ClipboardData(text: _asText(l10n)));
                  case 'share':
                    await SharePlus.instance
                        .share(ShareParams(text: _asText(l10n)));
                  case 'book':
                    onOpenBook();
                }
              },
              itemBuilder: (context) => [
                if (quote != null || note != null) ...[
                  PopupMenuItem(
                      value: 'copy', child: Text(l10n.annotationsCopyText)),
                  if (exportsByShareSheet)
                    PopupMenuItem(
                        value: 'share', child: Text(l10n.highlightsShare)),
                ],
                PopupMenuItem(
                    value: 'book', child: Text(l10n.highlightsBookPage)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _openBookPage(
  BuildContext context,
  LibraryRepository repository,
  String bookId, {
  AppSettingsStore? settings,
  ServerConnection? connection,
}) async {
  final navigator = Navigator.of(context);
  final book = await repository.watchBook(bookId).first;
  if (book == null) return;
  await navigator.push(MaterialPageRoute<void>(
    builder: (_) => BookDetailPage(
      book: book,
      repository: repository,
      settings: settings,
      connection: connection,
    ),
  ));
}

/// Which reader a mark is read in, and where in it. Null for a mark that names
/// no place: a private note.
({String format, int? page, AnnotationLocator? at})? placeOfMark(
    LibraryMark mark) {
  final annotation = mark.annotation;
  if (annotation == null) return null;
  final locator = AnnotationLocator.decode(annotation.locator);
  final chapter = annotation.chapter;
  return switch (locator) {
    PdfPageLocator(:final page) || PdfTextLocator(:final page) => (
        format: 'pdf',
        page: page,
        at: locator
      ),
    EpubScrollLocator() || EpubTextLocator() => (
        format: 'epub',
        page: null,
        at: locator
      ),
    null when annotation.page != null => (
        format: 'pdf',
        page: annotation.page,
        at: null
      ),
    null when chapter != null => (
        format: 'epub',
        page: null,
        at: EpubScrollLocator(chapter: chapter, fraction: 0)
      ),
    null => null,
  };
}

/// Opens the book at the mark. A private note, which has no place, opens the
/// book's page, where it is written.
Future<void> openMark(
  BuildContext context,
  LibraryRepository repository,
  LibraryMark mark, {
  AppSettingsStore? settings,
  ServerConnection? connection,
}) async {
  final place = placeOfMark(mark);
  if (place == null) {
    return _openBookPage(context, repository, mark.bookId,
        settings: settings, connection: connection);
  }
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final l10n = L10n.of(context);
  final book = await repository.watchBook(mark.bookId).first;
  if (book == null) return;
  final file = (await repository.watchFilesOf(book.id).first)
      .where((f) => f.format == place.format)
      .firstOrNull;
  if (file == null || !repository.fileOf(file).existsSync()) {
    messenger.showSnackBar(appSnackBar(
      content: Text(l10n.highlightsNoFile(place.format.toUpperCase())),
    ));
    return;
  }
  await navigator.push(MaterialPageRoute<void>(
    builder: (_) => place.format == 'pdf'
        ? ReaderPage(
            book: book,
            file: repository.fileOf(file),
            bookFile: file,
            repository: repository,
            initialPage: place.page,
          )
        : EpubReaderPage(
            book: book,
            file: repository.fileOf(file),
            bookFile: file,
            repository: repository,
            openAt: place.at,
          ),
  ));
}
