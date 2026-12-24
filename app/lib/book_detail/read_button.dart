import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../audio/audio_formats.dart';
import '../data/database.dart';
import '../data/external_open.dart';
import '../data/library_repository.dart';
import '../reader/epub_book.dart';
import '../reader/epub_reader_page.dart';
import '../reader/reader_page.dart';
import '../l10n/gen/app_localizations.dart';

/// The primary Read / Resume action for a book's digital files, with "open in
/// another app" beside it. Opens the PDF reader when the book has a PDF, else
/// the EPUB reader.
///
/// The label is one word, for the bar; where the reader is in the book,
/// or why there is nothing to open, is the tooltip.
class ReadButton extends StatelessWidget {
  const ReadButton({super.key, required this.book, required this.repository});

  final Book book;
  final LibraryRepository repository;

  /// If another device is further ahead, ask whether to resume there (plan 5
  /// #5). No feature flag needed: the cache of other devices' positions is only
  /// ever filled while the user has opted in, and switching the option off
  /// clears it — so with the feature off there is nothing to offer and this
  /// costs one empty query.
  ///
  /// Returns whether a jump was accepted, once it has been written. [book] is
  /// the book at the place of the file being opened. Never adopts a remote position silently: two devices disagreeing
  /// about where you are is exactly the case where guessing is worse than
  /// asking.
  Future<bool> _maybeOfferJump(
      BuildContext context, Book book, String localUnit) async {
    final positions = repository.readingPositions;
    final remotes = await positions.watchRemotePositions(book.id).first;
    final offer = positions.offerFor(
      book: book,
      remotes: remotes,
      localUnit: localUnit,
    );
    if (offer == null || !context.mounted) return false;

    final here = book.lastReadPage;
    final jump = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(L10n.of(dialogContext).readResumeTitle),
        content: Text(here == null
            ? L10n.of(dialogContext).readResumeBodyNever(offer.unit, offer.page,
                offer.deviceLabel, (offer.progress * 100).round())
            : L10n.of(dialogContext).readResumeBodyAt(
                offer.unit,
                offer.page,
                offer.deviceLabel,
                (offer.progress * 100).round(),
                here,
                ((book.readingProgress ?? 0) * 100).round())),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(here == null
                ? L10n.of(dialogContext).readStartHere
                : L10n.of(dialogContext).readStayAt(localUnit, here)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(L10n.of(dialogContext).readGoTo(localUnit, offer.page)),
          ),
        ],
      ),
    );
    if (jump != true) return false;
    await positions.applyOffer(book.id, offer);
    return true;
  }

  /// How many chapters an EPUB has, or 0 if it cannot be read.
  ///
  /// Opened here rather than taken from the book row because `pageCount` is the
  /// *paper* book's length — a number from a catalogue, and nothing to do with
  /// how this file is divided.
  static Future<int> _chapterCount(File file) async {
    try {
      final epub = await EpubBook.open(file);
      return epub.chapters.length;
    } catch (_) {
      // A file that will not open has no offer to make; the reader itself
      // says so a moment later.
      return 0;
    }
  }

  /// Opens one file, and asks first whether to start where the *other* file
  /// left off (8/25 request).
  ///
  /// Asked, never applied: a translation and a first edition do not share a
  /// page number, so the percentage is a guess about where the same passage
  /// falls. A guess is a fine thing to offer and a terrible thing to apply.
  ///
  /// [several] says the book has more than one file to read. Each then opens at
  /// its own place; with one, the book's place is the file's.
  Future<void> _openFile(BuildContext context, BookFile file,
      {required bool several}) async {
    final navigator = Navigator.of(context);
    final positions = repository.readingPositions;
    final unit = readingUnitForFormats([file.format]);
    final before =
        several ? await positions.atPlaceInFile(book, file.id) : book;
    if (!context.mounted) return;
    final jumped = await _maybeOfferJump(context, before, unit);
    await repository.readingStatus.noteOpened(book.id);
    if (!context.mounted) return;

    var current = await repository.watchBook(book.id).first ?? book;
    if (several && jumped) {
      // The jump is on the book row, in this file's unit; it is the file's
      // place too from now on.
      await positions.saveFilePosition(
        fileId: file.id,
        bookId: book.id,
        progress: current.readingProgress ?? 0,
        page: current.lastReadPage ?? 1,
      );
    } else if (several) {
      current = await positions.atPlaceInFile(current, file.id);
    }
    // What this file turns in: a PDF's pages, or an EPUB's chapters. The
    // chapter count means opening the EPUB after reading the PDF gets the same
    // offer as the other way round — which is the case that prompted this.
    final pageCount = file.format == 'pdf'
        ? (current.pageCount ?? 0)
        : await _chapterCount(repository.fileOf(file));
    if (pageCount > 0 && !jumped && context.mounted) {
      final offer = await positions.offerFromAnotherFile(
        bookId: book.id,
        openingFileId: file.id,
        pageCount: pageCount,
      );
      if (offer != null && context.mounted) {
        final other = await repository.fileById(offer.fromFileId);
        if (!context.mounted) return;
        final take = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(L10n.of(dialogContext).readOfferTitle),
            content: Text(L10n.of(dialogContext).readOfferBody(
              (offer.progress * 100).round(),
              other == null ? 'another' : 'file',
              other?.format.toUpperCase() ?? '',
              offer.page,
            )),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(L10n.of(dialogContext).readStartAtBeginning),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(L10n.of(dialogContext).readGoTo(
                    file.format == 'pdf' ? 'page' : 'chapter', offer.page)),
              ),
            ],
          ),
        );
        if (take == true) {
          final page = offer.page;
          current = current.copyWith(
            lastReadPage: Value(page),
            // The top of that chapter, or that page.
            readingProgress: Value(
                (file.format == 'pdf' ? page : page - 1) / pageCount),
          );
        }
      }
    }
    if (!context.mounted) return;

    await navigator.push(MaterialPageRoute(
      builder: (_) => file.format == 'pdf'
          ? ReaderPage(
              book: current,
              file: repository.fileOf(file),
              bookFile: file,
              repository: repository,
            )
          : EpubReaderPage(
              book: current,
              file: repository.fileOf(file),
              bookFile: file,
              repository: repository,
            ),
    ));
  }

  /// What the button says; the bar measures it to see what fits.
  static String labelFor(Book book, L10n l10n) =>
      _underWay(book) ? l10n.readResume : l10n.readRead;

  /// Started and not finished. A finished book keeps its position, but going
  /// back to it is reading it again rather than resuming.
  static bool _underWay(Book book) =>
      book.readingProgress != null &&
      ReadingStatus.parse(book.status) != ReadingStatus.finished;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<BookFile>>(
      stream: repository.watchFilesOf(book.id),
      builder: (context, snapshot) {
        final files = snapshot.data ?? const <BookFile>[];
        final started = book.readingProgress != null;
        // The saved position counts PDF pages or EPUB chapters, depending on
        // which reader this book opens into.
        final unit = readingUnitForFormats([for (final f in files) f.format]);
        final l10n = L10n.of(context);
        final hint = files.isEmpty
            ? l10n.readNoDigitalCopy
            : started
                ? l10n.readResumeLabel((book.readingProgress! * 100).round(),
                    unit, book.lastReadPage ?? 0)
                : null;
        final read = _read(context,
            files: files,
            label: labelFor(book, l10n),
            started: _underWay(book));
        // A Wrap, not a Row: at a large text scale the two buttons together
        // are wider than a phone, so the second drops onto its own line.
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (read != null)
              hint == null ? read : Tooltip(message: hint, child: read),
            if (files.isNotEmpty)
              _OpenExternally(files: files, repository: repository),
          ],
        );
      },
    );
  }

  /// Null for an audiobook with no text.
  Widget? _read(
    BuildContext context, {
    required List<BookFile> files,
    required String label,
    required bool started,
  }) {
    final readable = [
      for (final file in files)
        if (file.format == 'pdf' || file.format == 'epub') file,
    ];
    // An audiobook with no text: the Listen button beside this is the action,
    // and a greyed-out "Read" would only say the book is missing something.
    if (readable.isEmpty && files.any((f) => isAudioFormat(f.format))) {
      return null;
    }
    // One readable file is a button. Several is a choice — and it has to be
    // offered, because before this the PDF simply won and the EPUB could not
    // be opened at all (8/25 report).
    if (readable.length > 1) {
      return _FilePickerButton(
        book: book,
        repository: repository,
        files: readable,
        label: label,
        started: started,
        onOpen: (file) => _openFile(context, file, several: true),
      );
    }
    return FilledButton.icon(
      onPressed: readable.isEmpty
          ? null
          : () => _openFile(context, readable.single, several: false),
      icon: Icon(started ? Icons.play_arrow : Icons.menu_book),
      label: Text(label),
    );
  }
}

/// The Read button for a book that has more than one file: a menu of them,
/// each with its own place in it.
class _FilePickerButton extends StatelessWidget {
  const _FilePickerButton({
    required this.book,
    required this.repository,
    required this.files,
    required this.label,
    required this.started,
    required this.onOpen,
  });

  final Book book;
  final LibraryRepository repository;
  final List<BookFile> files;
  final String label;
  final bool started;
  final void Function(BookFile file) onOpen;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<FilePosition>>(
      future: repository.readingPositions.positionsForBook(book.id),
      builder: (context, snapshot) {
        final places = {
          for (final position in snapshot.data ?? const <FilePosition>[])
            position.fileId: position,
        };
        return MenuAnchor(
          menuChildren: [
            for (final file in files)
              MenuItemButton(
                leadingIcon: Icon(file.format == 'pdf'
                    ? Icons.picture_as_pdf_outlined
                    : Icons.menu_book_outlined),
                onPressed: () => onOpen(file),
                child: Text(_describe(L10n.of(context), file, places[file.id])),
              ),
          ],
          builder: (context, controller, child) => FilledButton.icon(
            onPressed: () =>
                controller.isOpen ? controller.close() : controller.open(),
            icon: Icon(started ? Icons.play_arrow : Icons.menu_book),
            label: Text(label),
          ),
        );
      },
    );
  }

  /// "PDF · page 214 (38%)", or "EPUB · not started". Its own place, not the
  /// book's: that is the whole point of listing them separately.
  static String _describe(L10n l10n, BookFile file, FilePosition? position) {
    final format = file.format.toUpperCase();
    final progress = position?.progress;
    if (progress == null || position?.lastReadPage == null) {
      return l10n.readFileNotStarted(format);
    }
    final unit = file.format == 'pdf' ? 'page' : 'chapter';
    return l10n.readFilePosition(
        format, unit, position!.lastReadPage!, (progress * 100).round());
  }
}

/// Hands the book to whatever the system opens PDFs and EPUBs with.
///
/// Sits next to Read because it is the same intention taking a different route:
/// Vellum's reader keeps your position, highlights and notes, and someone who
/// wants Okular or Calibre for this one book should not have to go hunting
/// through the file list for the path. Where a book has both formats it asks
/// which — the answer is not always "the PDF", and guessing wastes a launch.
class _OpenExternally extends StatelessWidget {
  const _OpenExternally({required this.files, required this.repository});

  final List<BookFile> files;
  final LibraryRepository repository;

  static const _mimeTypes = {
    'pdf': 'application/pdf',
    'epub': 'application/epub+zip',
  };

  Future<void> _open(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    final file = files.length == 1 ? files.first : await _pick(context);
    if (file == null) return;

    final onDisk = repository.fileOf(file);
    if (!onDisk.existsSync()) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.readFileMissing)),
      );
      return;
    }
    final opened = await openExternally(
      onDisk,
      mimeType: _mimeTypes[file.format],
    );
    if (!opened) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(l10n.readNoAppForFormat(file.format)),
        ),
      );
    }
  }

  Future<BookFile?> _pick(BuildContext context) => showDialog<BookFile>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
          title: Text(L10n.of(dialogContext).readOpenWhichFile),
          children: [
            for (final file in files)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(dialogContext, file),
                child: Text(file.format.toUpperCase()),
              ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) => IconButton(
        icon: const Icon(Icons.open_in_new, size: 20),
        color: Theme.of(context).colorScheme.onSurface,
        tooltip: L10n.of(context).readOpenElsewhere,
        onPressed: () => _open(context),
      );
}
