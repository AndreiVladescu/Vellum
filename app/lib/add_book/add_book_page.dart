import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../data/book_file_validation.dart';
import '../data/library_repository.dart';
import '../data/metadata.dart';
import '../l10n/gen/app_localizations.dart';
import '../settings/app_settings.dart';
import '../widgets/page_insets.dart';
import 'cover/cover_text.dart';
import 'cover/scan_cover.dart';
import 'isbn.dart';

/// Add a book: search the online catalogues and pick an edition, or create one
/// yourself (for a PDF no library has) — optionally attaching the file.
class AddBookPage extends StatefulWidget {
  const AddBookPage({
    super.key,
    required this.repository,
    this.settings,
    this.initialFilePath,
    this.shelfId,
    this.isbn13,
    this.initialCover,
    this.wanted = false,
    this.onAdded,
    this.covers = const CoverScanner(),
  });

  final LibraryRepository repository;
  /// Null from the scanner, which has none; only the genre preference is read.
  final AppSettingsStore? settings;

  /// The shelf that was open when this was reached, if any. A book added from
  /// a shelf joins it — the whole point of having walked to that shelf first.
  /// Null on "All", and null for a file shared from another app, where nobody
  /// was looking at a shelf when it arrived.
  final String? shelfId;

  /// A file to attach as soon as the page opens, from an "open with" or share
  /// (plan 5 #20). Goes through the same [_AddBookPageState._acceptFile] as a
  /// picked or dropped file, so a shared book is validated by content like any
  /// other and seeds the title from its name.
  final String? initialFilePath;

  /// The barcode of the copy in the reader's hand, when the scanner read one
  /// that no catalogue knows. Whatever is added keeps it, so scanning the same
  /// book again finds it.
  final String? isbn13;

  /// What was read off a photographed cover: fills the form and searches.
  final CoverText? initialCover;

  /// Adds to the wishlist instead of the library.
  final bool wanted;

  /// Called with the new book's id and title, before the page closes.
  final void Function(String bookId, String title)? onAdded;

  final CoverScanner covers;

  @override
  State<AddBookPage> createState() => _AddBookPageState();
}

class _AddBookPageState extends State<AddBookPage> {
  final _queryController = TextEditingController();
  // Optional details used only when creating a book by hand (online lookup
  // sometimes finds nothing). Author is its own field — not the subtitle.
  final _authorController = TextEditingController();
  final _yearController = TextEditingController();
  List<BookSearchResult>? _results;
  bool _searching = false;
  String? _addingWorkKey;
  String? _error;
  String _lastQuery = '';

  String? _filePath;
  String? _fileName;
  bool _dragging = false;

  bool _canReadCovers = false;
  bool _readingCover = false;

  /// Set once the form was filled in from a cover: words read off a picture
  /// are worth a second look.
  bool _fromCover = false;

  /// Sentinel for the busy indicator while creating a custom book.
  static const _customKey = '__custom__';

  bool get _busy => _addingWorkKey != null;

  @override
  void initState() {
    super.initState();
    final shared = widget.initialFilePath;
    if (shared != null) {
      final name = shared.split(RegExp(r'[/\\]')).last;
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _acceptFile(shared, name));
    }
    final cover = widget.initialCover;
    if (cover != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _useCover(cover));
    }
    unawaited(widget.covers.available().then((can) {
      if (mounted && can) setState(() => _canReadCovers = true);
    }));
  }

  @override
  void dispose() {
    _queryController.dispose();
    _authorController.dispose();
    _yearController.dispose();
    super.dispose();
  }

  Future<void> _acceptFile(String path, String name) async {
    final kind = await classifyBookFile(path);
    if (!kind.isBook) {
      setState(() => _error = L10n.of(context).addBookOnlyPdfEpub);
      return;
    }
    setState(() {
      _filePath = path;
      _fileName = name;
      _error = null;
      // Seed the title from the filename when the user hasn't typed one.
      if (_queryController.text.trim().isEmpty) {
        _queryController.text = _titleFromFilename(name);
      }
    });
  }

  /// The filename without its extension, as a starting title.
  static String _titleFromFilename(String name) {
    final dot = name.lastIndexOf('.');
    return (dot > 0 ? name.substring(0, dot) : name).trim();
  }

  Future<void> _pickFile() async {
    // The group name shows in the system file dialog, so it is user-facing —
    // read before the await, like every other lookup that spans one.
    final group = XTypeGroup(
      label: L10n.of(context).bookFilesTypeGroup,
      extensions: const ['pdf', 'epub'],
    );
    final picked = await openFile(acceptedTypeGroups: [group]);
    if (picked != null) await _acceptFile(picked.path, picked.name);
  }

  Future<void> _search() async {
    final query = _queryController.text.trim();
    // An author alone is a search too.
    final author = _authorController.text.trim();
    if (query.isEmpty && author.isEmpty) return;
    await _runSearch(
      query.isEmpty ? author : query,
      (metadata) => query.isEmpty
          ? metadata.search(author)
          : metadata.search(query, author: author),
    );
  }

  /// Takes a picture of the cover and fills the form in from it.
  Future<void> _readCover() async {
    final cover = await widget.covers.scan(
      context,
      onReading: () {
        if (mounted) setState(() => _readingCover = true);
      },
    );
    if (!mounted) return;
    setState(() => _readingCover = false);
    if (cover != null) await _useCover(cover);
  }

  Future<void> _useCover(CoverText cover) async {
    final isbn = cover.isbn13;
    if (cover.title.isEmpty && cover.author.isEmpty && isbn == null) {
      setState(() => _error = L10n.of(context).coverNothingRead);
      return;
    }
    setState(() {
      _fromCover = true;
      _queryController.text = cover.title.isEmpty ? (isbn ?? '') : cover.title;
      _authorController.text = cover.author;
    });
    await _runSearch(_queryController.text, (metadata) async {
      // A number printed on it says which edition this is; the words do not.
      if (isbn != null) {
        final exact = await metadata.lookupByIsbn(isbn);
        if (exact != null) return [exact];
      }
      return metadata.searchByCover(
        title: cover.title,
        author: cover.author,
        printed: cover.lines,
      );
    });
  }

  Future<void> _runSearch(
    String query,
    Future<List<BookSearchResult>> Function(MetadataService) ask,
  ) async {
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final results = await ask(widget.repository.metadata);
      if (!mounted) return;
      setState(() {
        _results = results;
        _lastQuery = query;
      });
    } catch (e) {
      if (!mounted) return;
      final l10n = L10n.of(context);
      setState(() => _error = e is CataloguesUnreachable
          ? l10n.cataloguesUnreachable
          : l10n.addBookSearchFailed('$e'));
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _add(BookSearchResult result) async {
    setState(() => _addingWorkKey = result.workKey);
    try {
      final isbn = widget.isbn13;
      final chosen = isbn == null ? result : result.withIsbn(isbn);
      final genres = widget.settings?.importOpenLibraryGenres ?? false;
      final id = widget.wanted
          ? await widget.repository.wishlist
              .addFromSearch(chosen, importGenres: genres)
          : await widget.repository
              .addFromSearch(chosen, importGenres: genres);
      if (_filePath != null) await widget.repository.attachFile(id, _filePath!);
      await _joinOpenShelf(id);
      widget.onAdded?.call(id, result.title);
      if (!mounted) return;
      Navigator.of(context).pop(result.title);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _addingWorkKey = null;
        _error = L10n.of(context).addBookCouldNotAdd(result.title, '$e');
      });
    }
  }

  /// Puts the new book on the shelf that was open, when there was one.
  Future<void> _joinOpenShelf(String bookId) async {
    final shelfId = widget.shelfId;
    // A wanted book is not yet anywhere to be put on a shelf.
    if (shelfId == null || widget.wanted) return;
    await widget.repository.addToShelf(bookId, shelfId);
  }

  /// Creates a bare custom book from the typed title, attaching the picked file
  /// and — for a PDF — using its first page as the cover.
  Future<void> _create() async {
    final title = _queryController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = L10n.of(context).addBookEnterTitle);
      return;
    }
    setState(() {
      _addingWorkKey = _customKey;
      _error = null;
    });
    try {
      final authors = _authorController.text
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      final year = int.tryParse(_yearController.text.trim());
      final id = widget.wanted
          ? await widget.repository.wishlist.add(
              title: title,
              author: authors.firstOrNull,
              publishedYear: year,
              isbn: widget.isbn13,
            )
          : await widget.repository.createCustomBook(
              title: title,
              author: authors.firstOrNull,
              publishedYear: year,
              isbn: widget.isbn13,
            );
      if (authors.length > 1) await widget.repository.setAuthors(id, authors);
      if (_filePath != null) {
        // attachFile auto-generates a first-page cover for a PDF.
        await widget.repository.attachFile(id, _filePath!);
      }
      await _joinOpenShelf(id);
      widget.onAdded?.call(id, title);
      if (!mounted) return;
      Navigator.of(context).pop(title);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _addingWorkKey = null;
        _error = L10n.of(context).addBookCouldNotCreate(title, '$e');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.addBookTitle)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: TextField(
              controller: _queryController,
              // The keyboard would cover the results of a cover just read.
              autofocus: widget.initialCover == null,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                hintText: l10n.addBookSearchHint,
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
                suffixIcon: _searching
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : null,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Row(
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _authorController,
                    decoration: InputDecoration(
                      hintText: l10n.addBookAuthorHint,
                      prefixIcon: const Icon(Icons.person_outline),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _yearController,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      hintText: l10n.addBookYearHint,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(
            alignment: AlignmentDirectional.centerStart,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            // Wraps on a narrow phone.
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                if (_canReadCovers)
                  FilledButton.tonalIcon(
                    onPressed: _busy || _readingCover ? null : _readCover,
                    icon: _readingCover
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.photo_camera_outlined),
                    label: Text(
                        _readingCover ? l10n.coverReading : l10n.coverRead),
                  ),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _search,
                  icon: const Icon(Icons.search),
                  label: Text(l10n.search),
                ),
                FilledButton.icon(
                  onPressed: _busy ? null : _create,
                  icon: _addingWorkKey == _customKey
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add),
                  label: Text(l10n.createBook),
                ),
              ],
            ),
          ),
          if (!widget.wanted)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: _fileDropPane(theme),
            ),
          if (widget.isbn13 case final isbn?)
            _note(theme, Icons.qr_code_2_outlined,
                l10n.addBookKeepsIsbn(formatIsbn13(isbn))),
          if (_fromCover) _note(theme, Icons.info_outline, l10n.coverCheck),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          Expanded(child: _buildResults()),
        ],
      ),
    );
  }

  Widget _note(ThemeData theme, IconData icon, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Row(
          children: [
            Icon(icon, size: 18, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
          ],
        ),
      );

  /// Touch platforms can't drag-and-drop; the pane is tap-to-pick there.
  bool _isTouch(ThemeData theme) =>
      theme.platform == TargetPlatform.android ||
      theme.platform == TargetPlatform.iOS ||
      theme.platform == TargetPlatform.fuchsia;

  Widget _fileDropPane(ThemeData theme) {
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        if (details.files.isNotEmpty) {
          final f = details.files.first;
          _acceptFile(f.path, f.name);
        }
      },
      child: InkWell(
        onTap: _pickFile,
        child: Container(
          height: 76,
          decoration: BoxDecoration(
            border: Border.all(
              color: _dragging ? theme.colorScheme.primary : theme.dividerColor,
              width: _dragging ? 2.5 : 1,
            ),
            borderRadius: BorderRadius.circular(10),
            color: _dragging
                ? theme.colorScheme.primary.withValues(alpha: 0.06)
                : null,
          ),
          child: Center(
            child: Text(
              _fileName == null
                  ? (_isTouch(theme)
                      ? L10n.of(context).addBookAttachTouch
                      : L10n.of(context).addBookAttachDesktop)
                  : L10n.of(context).addBookAttached(_fileName!),
              style: theme.textTheme.bodyMedium,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResults() {
    final results = _results;
    if (results == null) {
      return Builder(
        builder: (context) => Center(
          child: Text(L10n.of(context).addBookPrompt),
        ),
      );
    }
    if (results.isEmpty) {
      return Center(
        child: Text(L10n.of(context).addBookNoResults(_lastQuery)),
      );
    }
    return ListView.builder(
      padding: pageInsets(context, EdgeInsets.zero),
      itemCount: results.length,
      itemBuilder: (context, i) {
        final r = results[i];
        final adding = _addingWorkKey == r.workKey;
        return ListTile(
          leading: SizedBox(
            width: 40,
            height: 56,
            child: r.thumbnailUrl == null
                ? const Icon(Icons.menu_book_outlined)
                : Image.network(
                    r.thumbnailUrl.toString(),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        const Icon(Icons.menu_book_outlined),
                  ),
          ),
          title: Text(r.title),
          subtitle: Text(
            [
              r.authorLine,
              if (r.firstPublishYear != null) '${r.firstPublishYear}',
              // Editions of one book are told apart by who printed them.
              ?r.publisher,
            ].join(' · '),
          ),
          trailing: adding
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.add),
          enabled: !_busy,
          onTap: () => _add(r),
        );
      },
    );
  }
}
