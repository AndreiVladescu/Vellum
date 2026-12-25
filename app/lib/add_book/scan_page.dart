import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/library_repository.dart';
import '../data/metadata.dart';
import '../import/import_plan.dart';
import '../widgets/page_insets.dart';
import '../settings/app_settings.dart';
import 'add_book_page.dart';
import 'barcode_camera.dart';
import 'cover/cover_text.dart';
import 'cover/scan_cover.dart';
import 'isbn.dart';
import '../l10n/gen/app_localizations.dart';

/// One book added during a scanning session, for the running strip and undo.
class ScannedBook {
  ScannedBook({
    required this.bookId,
    required this.isbn13,
    required this.title,
    this.duplicateOf,
    this.wanted = false,
    this.sources = const [],
    this.confirmed = true,
  });

  final String bookId;

  /// Null for a book added from its cover, which has no number to show.
  final String? isbn13;

  /// The catalogues that knew it.
  final List<String> sources;

  /// False when the record found does not carry the scanned ISBN.
  final bool confirmed;
  final String title;

  /// True when this scan went to the wishlist rather than the library
  /// (plan 5 #21a) — the bookshop case, where you scan what you're holding
  /// without claiming to have bought it.
  final bool wanted;

  /// Title of an existing book this one looks like, if any. The book is still
  /// added — the scan is the user's assertion that they hold a copy — but it is
  /// flagged so a mistake is obvious immediately rather than at the next tidy-up.
  final String? duplicateOf;
}

/// Continuous ISBN scanning (plan 5 #16), the last unbuilt half of `DESIGN.md`'s
/// build-order item 6 and the main reason to have Vellum on a phone.
///
/// Shape of the feature, and why:
///
/// - **The camera stays live.** Cataloguing a shelf is dozens of scans; a modal
///   confirmation per book would make it unusable. Each accepted barcode adds a
///   book and slides onto a running strip with an undo.
/// - **Barcodes are validated before any lookup** ([toIsbn13]). A camera pointed
///   at a desk finds all sorts of EAN-13s, and a "not found" for each one would
///   feel like a broken feature rather than a non-book.
/// - **Duplicates are flagged, not blocked**, reusing #15's classifier: someone
///   may genuinely own two copies, and refusing the scan would be wrong.
/// - **It degrades instead of dead-ending.** No camera (desktop) or a denied
///   permission leaves a manual ISBN field driving exactly the same code path.
///   A book with no barcode, or one that no catalogue knows, can be read off
///   its cover ([CoverScanner]) or typed in, and keeps the number that was
///   scanned.
class ScanPage extends StatefulWidget {
  const ScanPage({
    super.key,
    required this.repository,
    this.barcodes,
    this.cameraAvailable,
    this.initialWishlist = false,
    this.shelfId,
    this.settings,
    this.covers = const CoverScanner(),
  });

  final LibraryRepository repository;

  /// Passed on to the add-book form.
  final AppSettingsStore? settings;

  final CoverScanner covers;

  /// The shelf that was open when scanning started, if any. A scanned book
  /// joins it, the same as one added by hand — but only when it is going into
  /// the library. A wishlist entry is a book you do not have yet, so there is
  /// nothing to put on a shelf.
  final String? shelfId;

  /// Whether the session starts in wishlist mode. The toggle is on screen
  /// either way; this is for opening the scanner straight from the wishlist.
  final bool initialWishlist;

  /// Barcode source. Null means "use the device camera"; a stream can be
  /// supplied instead, which is how the flow is tested without a camera.
  final Stream<String>? barcodes;

  /// Whether to show the camera preview at all. Defaults to true on Android/iOS
  /// and false elsewhere — a desktop gets the manual field.
  final bool? cameraAvailable;

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  final _manualIsbn = TextEditingController();
  final _listScroll = ScrollController();
  final _added = <ScannedBook>[];

  /// Barcodes already handled this session, so the camera re-reading the same
  /// book twenty times a second adds it once. Session-scoped on purpose: a user
  /// who really wants a second copy can scan it again after a restart, and the
  /// duplicate flag tells them what happened either way.
  final _seen = <String>{};

  StreamSubscription<String>? _subscription;
  bool _busy = false;
  String? _message;

  /// The last number that no catalogue knew, while [_message] is about it.
  String? _unknownIsbn;

  /// Every number of this session that no catalogue knew.
  final _unknown = <String>{};

  bool _canReadCovers = false;

  /// While the form or the photo camera is in front, whatever this camera still
  /// sees is not being scanned.
  bool _away = false;

  /// Where the next scan goes. Session state, not a preference: you're either
  /// cataloguing your shelves or standing in a shop, and which one is obvious
  /// at the time.
  late bool _toWishlist = widget.initialWishlist;

  bool get _useCamera =>
      widget.cameraAvailable ??
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  void initState() {
    super.initState();
    final injected = widget.barcodes;
    if (injected != null) {
      _subscription = injected.listen(_onBarcode);
    }
    unawaited(widget.covers.available().then((can) {
      if (mounted && can) setState(() => _canReadCovers = true);
    }));
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _manualIsbn.dispose();
    _listScroll.dispose();
    super.dispose();
  }

  Future<void> _onBarcode(String raw) async {
    if (_away) return;
    final isbn13 = toIsbn13(raw);
    if (isbn13 == null) {
      // Not a book. Say so quietly and keep scanning — this is the common case
      // when a camera is pointed at anything else.
      // It must not wipe out the offer to add the last book by hand, though:
      // many books carry a second, non-book barcode beside the first.
      if (mounted && _unknownIsbn == null) {
        setState(() => _message = L10n.of(context).scanNotABook(raw.trim()));
      }
      return;
    }
    if (_unknown.contains(isbn13) && _unknownIsbn != isbn13 && !_busy) {
      // Back to a book that was not found: offer again what can be done.
      _tellUnknown(isbn13);
      return;
    }
    if (_seen.contains(isbn13)) return;
    if (_busy) return; // one lookup at a time; the next frame will re-offer it
    _seen.add(isbn13);
    await _add(isbn13);
  }

  void _tellUnknown(String isbn13) {
    setState(() {
      _message = L10n.of(context).scanNoOnlineMatch(formatIsbn13(isbn13));
      _unknownIsbn = isbn13;
    });
    if (_listScroll.hasClients) _listScroll.jumpTo(0);
  }

  Future<void> _add(String isbn13) async {
    setState(() {
      _busy = true;
      _message = null;
      _unknownIsbn = null;
    });
    try {
      final result = await widget.repository.metadata.lookupByIsbn(isbn13);
      if (result == null) {
        if (!mounted) return;
        _unknown.add(isbn13);
        _tellUnknown(isbn13);
        return;
      }
      // Flag (don't block) a book that looks like one already here.
      final existing = await _duplicateOf(isbn13, result.title, result.authors);
      final wanted = _toWishlist;
      final bookId = wanted
          ? await widget.repository.wishlist.addFromSearch(result)
          : await widget.repository.addFromSearch(result);
      final shelfId = widget.shelfId;
      if (!wanted && shelfId != null) {
        await widget.repository.addToShelf(bookId, shelfId);
      }
      if (!mounted) return;
      setState(() {
        _added.insert(
          0,
          ScannedBook(
            bookId: bookId,
            isbn13: isbn13,
            title: result.title,
            duplicateOf: existing,
            wanted: wanted,
            sources: result.sources,
            confirmed: result.confirmed,
          ),
        );
      });
    } catch (e) {
      if (!mounted) return;
      // Offline, or the lookup failed: allow a retry of this exact barcode.
      _seen.remove(isbn13);
      final l10n = L10n.of(context);
      setState(() => _message = e is CataloguesUnreachable
          ? l10n.cataloguesUnreachable
          : l10n.scanLookupFailed('$e'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Reads the book's cover instead of its barcode. A number printed on it is
  /// looked up like a scanned one; otherwise the add-book form opens with what
  /// was read, because words off a cover are a guess and an edition is a choice.
  Future<void> _readCover() async {
    _away = true;
    final cover = await widget.covers.scan(
      context,
      onReading: () {
        if (mounted) setState(() => _busy = true);
      },
    );
    _away = false;
    if (!mounted) return;
    setState(() => _busy = false);
    if (cover == null) return;
    final isbn13 = cover.isbn13;
    if (isbn13 != null && isbn13 != _unknownIsbn && _seen.add(isbn13)) {
      await _add(isbn13);
      return;
    }
    if (cover.title.isEmpty && cover.author.isEmpty) {
      setState(() => _message = L10n.of(context).coverNothingRead);
      return;
    }
    await _addByHand(cover: cover);
  }

  /// Opens the add-book form for the book in hand, with the number that was
  /// scanned kept.
  Future<void> _addByHand({CoverText? cover}) async {
    final isbn13 = _unknownIsbn;
    final wanted = _toWishlist;
    _away = true;
    await Navigator.of(context).push<String>(MaterialPageRoute(
      builder: (_) => AddBookPage(
        repository: widget.repository,
        settings: widget.settings,
        shelfId: widget.shelfId,
        isbn13: isbn13,
        initialCover: cover,
        wanted: wanted,
        covers: widget.covers,
        onAdded: (bookId, title) {
          if (!mounted) return;
          setState(() {
            _message = null;
            _unknownIsbn = null;
            _unknown.remove(isbn13);
            _added.insert(
              0,
              ScannedBook(
                bookId: bookId,
                isbn13: isbn13,
                title: title,
                wanted: wanted,
              ),
            );
          });
        },
      ),
    ));
    _away = false;
  }

  Widget _bookTile(L10n l10n, ScannedBook book) {
    return ListTile(
      dense: true,
      leading: Icon(book.duplicateOf != null
          ? Icons.copy_outlined
          : !book.confirmed
              ? Icons.help_outline
              : book.wanted
                  ? Icons.bookmark_added_outlined
                  : Icons.check_circle_outline),
      title: Text(book.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis),
      subtitle: switch (_lineFor(l10n, book)) {
        '' => null,
        final line => Text(line,
            maxLines: 2,
            overflow: TextOverflow.ellipsis),
      },
      trailing: TextButton(
        onPressed: () => _undo(book),
        child: Text(l10n.undo),
      ),
    );
  }

  /// The second line of a book on the strip.
  String _lineFor(L10n l10n, ScannedBook book) {
    final duplicate = book.duplicateOf;
    if (duplicate != null) return l10n.scanPossibleDuplicate(duplicate);
    if (!book.confirmed) return l10n.scanCheckMatch;
    final isbn = switch (book.isbn13) {
      final isbn? => formatIsbn13(isbn),
      null => null,
    };
    if (book.wanted) return isbn == null ? '' : l10n.scanWishlistLine(isbn);
    return [?isbn, ...book.sources].join(' · ');
  }

  /// Title of an existing book matching this ISBN or title+author, via #15's
  /// classifier — one implementation of "is this the same book?" for both the
  /// folder import and the scanner.
  Future<String?> _duplicateOf(
    String isbn13,
    String title,
    List<String> authors,
  ) async {
    final db = widget.repository.db;
    // Live books only — scanning a book you trashed should add it back, not
    // flag it as a duplicate of something you can't see.
    final books = await (db.select(db.books)
          ..where((b) => b.deletedAt.isNull()))
        .get();
    final authorsByBook =
        await widget.repository.queries.watchAuthorsByBook().first;
    final library = [
      for (final b in books)
        LibraryFingerprint(
          bookId: b.id,
          title: b.title,
          isbn: b.isbn,
          authors: authorsByBook[b.id] ?? const [],
        ),
    ];
    // A synthetic "file name" carrying the scanned title and authors, so the
    // classifier's title+author arm applies without duplicating its rules here.
    final candidate = classify(
      path: '${authors.join(', ')} - $title.scan',
      sizeBytes: 0,
      format: 'scan',
      sha256: 'scan-$isbn13',
      library: library,
      isbn: isbn13,
    );
    return candidate.status == ImportStatus.newBook
        ? null
        : candidate.matchedTitle;
  }

  Future<void> _undo(ScannedBook book) async {
    final row = await widget.repository.watchBook(book.bookId).first;
    if (row != null) await widget.repository.deleteBook(row);
    if (!mounted) return;
    setState(() {
      _added.remove(book);
      _seen.remove(book.isbn13);
    });
  }

  Future<void> _submitManual() async {
    final isbn13 = toIsbn13(_manualIsbn.text);
    if (isbn13 == null) {
      setState(() => _message = L10n.of(context).scanNotAnIsbn);
      return;
    }
    _manualIsbn.clear();
    _seen.add(isbn13);
    await _add(isbn13);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.scanTitle),
        actions: [
          if (_added.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(child: Text(l10n.scanAddedCount(_added.length))),
            ),
        ],
      ),
      // The camera fills the screen and the controls float over it, rather
      // than the camera taking a slice off the top. The scanner's own box is
      // centred in its preview, so a preview that is the top three-fifths of
      // the screen puts the box a third of the way down — which is what "it's
      // up at the top" was about. Filling the screen puts the box where you
      // are already pointing the phone.
      body: Stack(
        key: const Key('scanBody'),
        children: [
          if (_useCamera)
            Positioned.fill(
              child: BarcodeCamera(
                formats: isbnFormats,
                onCode: _onBarcode,
                onError: (message) => _CameraUnavailable(detail: message),
              ),
            )
          else
            Positioned.fill(
              child: _CameraUnavailable(detail: l10n.scanNoCameraOnDevice),
            ),
          if (_busy)
            const Align(
              alignment: Alignment.topCenter,
              child: LinearProgressIndicator(),
            ),
          // Everything that is not the viewfinder, in a panel along the bottom.
          // Capped so it can never grow up into the box: the list scrolls
          // instead, and on a short screen in landscape there is still a
          // viewfinder above it.
          Align(
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.42,
              ),
              child: Material(
                color: Theme.of(context).colorScheme.surface.withValues(
                      alpha: 0.94,
                    ),
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
                ),
                // The ISBN field is in here, so the panel has to clear the
                // keyboard *and* the gesture bar — which is what
                // `sheetBottomInset` is for, and why this is not a SafeArea.
                child: Padding(
                  padding: EdgeInsets.only(bottom: sheetBottomInset(context)),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: SegmentedButton<bool>(
                          segments: [
                            ButtonSegment(
                              value: false,
                              label: Text(l10n.scanIOwnIt),
                              icon: const Icon(Icons.library_add_check_outlined),
                            ),
                            ButtonSegment(
                              value: true,
                              label: Text(l10n.scanIWantIt),
                              icon: const Icon(Icons.bookmark_add_outlined),
                            ),
                          ],
                          selected: {_toWishlist},
                          onSelectionChanged: (s) =>
                              setState(() => _toWishlist = s.first),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _manualIsbn,
                                keyboardType: TextInputType.text,
                                decoration: InputDecoration(
                                  labelText: l10n.scanIsbnLabel,
                                  helperText: _useCamera
                                      ? l10n.scanIsbnHelperCamera
                                      : l10n.scanIsbnHelperNoCamera,
                                  border: const OutlineInputBorder(),
                                  isDense: true,
                                ),
                                onSubmitted: (_) => _submitManual(),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: _busy ? null : _submitManual,
                              child: Text(l10n.scanAdd),
                            ),
                            // Offered in words below while a book is unknown.
                            if (_canReadCovers && _unknownIsbn == null)
                              IconButton(
                                tooltip: l10n.coverRead,
                                onPressed: _busy ? null : _readCover,
                                icon: const Icon(Icons.photo_camera_outlined),
                              ),
                          ],
                        ),
                      ),
                      // Everything of a length nobody can know scrolls, so the
                      // field above stays put on a short screen.
                      Flexible(
                        child: ListView(
                          controller: _listScroll,
                          shrinkWrap: true,
                          padding: pageInsets(context, EdgeInsets.zero),
                          children: [
                            if (_message != null)
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16),
                                child: Row(
                                  children: [
                                    const Icon(Icons.info_outline, size: 18),
                                    const SizedBox(width: 8),
                                    Expanded(child: Text(_message!)),
                                  ],
                                ),
                              ),
                            if (_unknownIsbn != null)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                                child: Wrap(
                                  spacing: 8,
                                  children: [
                                    if (_canReadCovers)
                                      TextButton.icon(
                                        onPressed: _busy ? null : _readCover,
                                        icon:
                                            const Icon(Icons.photo_camera_outlined),
                                        label: Text(l10n.coverRead),
                                      ),
                                    TextButton.icon(
                                      onPressed: _busy ? null : _addByHand,
                                      icon: const Icon(Icons.edit_outlined),
                                      label: Text(l10n.scanAddByHand),
                                    ),
                                  ],
                                ),
                              ),
                            if (_added.isEmpty && _message == null)
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(24, 8, 24, 12),
                                child: Text(
                                  l10n.scanEmptyHint,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            for (final book in _added) _bookTile(l10n, book),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CameraUnavailable extends StatelessWidget {
  const _CameraUnavailable({required this.detail});

  final String detail;

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.no_photography_outlined, size: 40),
                const SizedBox(height: 12),
                Text(
                  L10n.of(context).scanNoCameraTitle,
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                // The whole point of the fallback: say what happened, then point
                // at the field below rather than leaving a dead screen.
                Text(L10n.of(context).scanCameraFallback(detail),
                    textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      );
}
