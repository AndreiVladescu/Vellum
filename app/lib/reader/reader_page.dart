import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../data/database.dart';
import 'reader_system_ui.dart';
import '../data/library_repository.dart';
import '../stats/book_reading_stats.dart';
import '../stats/reading_sitting.dart';
import '../shortcuts.dart';
import 'ai/ai_settings.dart';
import 'ai/ask_ai_sheet.dart';
import 'auto_scroll.dart';
import 'dictionary/dictionary_sheet.dart';
import 'dictionary/wordnet.dart';
import 'auto_scroll_bar.dart';
import 'annotations/annotation_locator.dart';
import 'annotations/ink_markup.dart';
import 'reader_actions.dart';
import 'annotations/ink_painter.dart';
import 'ink_tools.dart';
import 'annotations/annotations_panel.dart';
import 'annotations/highlight_palette.dart';
import 'annotations/pdf_highlight_painter.dart';
import 'night_mode.dart';
import 'page_metric.dart';
import 'page_spreads.dart';
import 'peek.dart';
import 'edge_turn.dart';
import 'reader_gestures.dart';
import 'reader_hotkeys.dart';
import 'tts/read_aloud.dart';
import 'tts/read_aloud_widgets.dart';
import 'tts/tts_controller.dart';
import 'tts/tts_engine.dart';
import 'tts/tts_text.dart';
import 'reader_search_field.dart';
import 'pdf_paged_view.dart';
import 'reader_settings.dart';
import 'volume_keys.dart';
import 'reader_settings_sheet.dart';
import 'translate/translate_sheet.dart';
import '../l10n/gen/app_localizations.dart';
import '../l10n/labels.dart';

/// The integrated PDF reader. Persists the current page as the user reads,
/// which drives the "Resume reading" state on the book's detail page, and lets
/// the reader leave bookmarks, highlights and notes (plan 5 #22).
class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.book,
    required this.file,
    this.bookFile,
    required this.repository,
    this.initialPage,
    @visibleForTesting this.speechEngine,
  });

  /// The book to read, carrying the place to open at (`lastReadPage`): for a
  /// book with several files, [file]'s own place.
  final Book book;
  final File file;

  /// The library row behind [file], when the caller has it. Null from an older
  /// call site, in which case the position is only recorded against the book.
  final BookFile? bookFile;
  final LibraryRepository repository;

  /// Open here instead of where you left off — how a content-search hit jumps
  /// straight to the page it matched on (plan 5 #32). The saved position is
  /// left alone until the page is turned (see [Peek]), so a look at page 300
  /// doesn't quietly throw away your bookmark at page 12.
  final int? initialPage;

  /// The voice read aloud uses; the platform's own when null.
  final TtsEngine? speechEngine;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage>
    with SingleTickerProviderStateMixin {
  final _controller = PdfViewerController();

  /// What the viewer opens, created once and handed to every rebuild.
  ///
  /// **Why this is a field and not `PdfViewer.file(path)`.** That constructor
  /// builds a *new* `PdfDocumentRefFile` each time the parent builds. In pdfrx
  /// 2.4 the viewer, on its first frame, awaited pdfrx's one-time start-up and
  /// then checked that `widget.documentRef` was still the same *object*; if the
  /// reader rebuilt in the meantime (settings, reading pace and the annotation
  /// stream all `setState` within milliseconds of opening) it was not, and the
  /// viewer quietly never started the load. The page sat on "Opening…" until
  /// you went back and in again.
  ///
  /// pdfrx 2.6.6 fixed that: the check now compares the ref's *key*, which a
  /// rebuilt ref for the same file shares. (Checked: a new ref per build hangs
  /// the first open on 2.4.7 and opens normally on 2.12.) The field stays
  /// because it is still the simplest correct thing — one ref per attempt, its
  /// key carrying the attempt number that *Try again* depends on — not because
  /// the viewer needs it any more.
  late PdfDocumentRefFile _documentRef = _newDocumentRef();

  /// The attempt number is part of the key so that *Try again* gets a fresh
  /// load. pdfrx shares one loaded-or-failed result per key, and keeps a failure
  /// for as long as any viewer still listens to it; a new key cannot inherit the
  /// old viewer's error however the old and new viewers happen to overlap.
  PdfDocumentRefFile _newDocumentRef() => PdfDocumentRefFile(
        widget.file.path,
        key: PdfDocumentRefKey(widget.file.path, [_viewerAttempt]),
      );

  /// The page being read. With two pages up it is the one turned to, or the one
  /// the place was saved at — either may be on the left or the right.
  int? _page;
  int? _pageCount;

  /// Which pages are shown together, as [build] last worked it out.
  PageSpreads _spreads = const PageSpreads.single(0);

  /// The pages on screen: one, or the two side by side.
  PageSpan get _span => _spreads.of(_page ?? 1);

  /// The place last saved, which is what the sitting ends at.
  int? _place;

  /// Keeps a look at a search hit from moving the saved place.
  late final Peek _peek = Peek(looking: widget.initialPage != null);

  /// True while [_applyFit] is placing the page. An animation that another one
  /// replaces never finishes, so only the latest may say it is over.
  bool _framing = false;
  int _framings = 0;

  AnnotationStore get _annotations => widget.repository.annotations;

  /// Records this sitting (plan 5 #19). Opened on the first page report rather
  /// than in initState, so the session's start page is a real page number.
  late final ReadingSitting _sitting =
      ReadingSitting(widget.repository.db, widget.book.id);

  /// The selected passages, resolved *while the selection is live*.
  ///
  /// pdfrx hands `onTextSelectionChange` the viewer's own selection object
  /// rather than a snapshot, and debounces the callback. Holding that object and
  /// asking it for its ranges later — on the button press, after a dialog took
  /// focus — is why highlighting sometimes silently did nothing: the check said
  /// there was a selection and the `await` came back empty.
  List<PdfPageTextRange> _selectedRanges = const [];

  bool get _hasSelection => _selectedRanges.isNotEmpty;

  /// Whether the current page already has a bookmark, so the action can toggle
  /// rather than stack duplicates. Refreshed on every page change.
  String? _bookmarkOnPage;

  /// Appearance settings (plan 5 #23).
  ReaderSettings? _settings;
  bool _chromeHidden = false;

  /// In-book text search. pdfrx does the work; this owns the query field's
  /// state and the match cursor.
  ///
  /// **Created only once the viewer is ready**, never in a field initialiser.
  /// In pdfrx 2.4 `PdfTextSearcher`'s constructor called `controller!.document`,
  /// and the `controller` getter is null until a document is loaded — so
  /// building one during the first `build()` threw "Null check operator used
  /// on a null value" and no PDF would open at all. In 2.12 the constructor
  /// tolerates an unready controller (it registers for the document again when
  /// a search starts), but the rule is kept: null here is what disables the
  /// Search action until there is a document to search, which is still true.
  PdfTextSearcher? _searcher;

  /// Draws stored highlights over the page (the "highlighter marker" look).
  /// Owns its own text cache, and asks for a repaint when a page's text lands.
  ///
  /// **Repaints the pages, not the reader.** A page's text arriving changes
  /// nothing but what the page canvas draws, so this asks the viewer to repaint
  /// itself (`invalidate`) rather than `setState`-ing the whole reader, which
  /// rebuilds the app bar, the viewer's params and every closure in them. Before
  /// the viewer has a document there is nothing to repaint, and its first paint
  /// will read the text anyway.
  ///
  /// Since pdfrx 2.11 `invalidate()` also marks the page layout dirty, so each
  /// call re-runs the layout once on the next build. That is the work 2.4 did
  /// on every frame anyway; with the page sizes unchanged it finds the same
  /// layout and leaves the view where it is (measured: thirty marks in a row,
  /// no movement of the view, frame times within run-to-run noise of 2.4.7).
  late final PdfHighlightPainter _highlights =
      PdfHighlightPainter(onNeedsRepaint: _repaintPages);

  void _repaintPages() {
    if (mounted && _controller.isReady) _controller.invalidate();
  }

  /// A fingerprint of the ink marks the last time the annotations changed, so
  /// the stream listener can tell a new highlight (pages only) from a change to
  /// the drawing (the pen toolbar's undo button reads it).
  int? _inkFingerprint;
  StreamSubscription<List<Annotation>>? _annotationsSub;

  /// Writing on the page (8/23 request). The painter holds what is stored; the
  /// live stroke is kept in view coordinates and drawn by an overlay, so a pen
  /// moving at sixty frames a second never touches the database or the matrix.
  final _ink = InkPainter();
  bool _penMode = false;
  InkTool _tool = InkTool.pen;
  int _inkColor = inkColors.first;
  double _inkWidth = inkWidths[1];
  /// The stroke under the pen, in view coordinates.
  ///
  /// A notifier rather than state: a pen moving at sixty frames a second would
  /// otherwise rebuild the whole reader — and with it the viewer's params — on
  /// every point. Only the overlay listens, and only the overlay repaints.
  final ValueNotifier<List<Offset>> _livePoints = ValueNotifier(const []);
  final _searchController = TextEditingController();

  /// Owned here so Ctrl+F can focus the box explicitly. `autofocus` only
  /// applies when nothing else in the focus scope has focus, and once you have
  /// clicked the page the viewer does — hence "you need to click there first".
  final _searchFocus = FocusNode();

  /// Search as you type: a pause in typing, not every keystroke, starts a run.
  final _searchDebounce = Debouncer(const Duration(milliseconds: 300));

  /// The query the searcher was last given. Kept because handing pdfrx the
  /// *same* pattern again does not search again: 2.4 cancelled the running
  /// search and never restarted it, and 2.12 ignores the call (a search still
  /// running carries on). Either way Enter on an unchanged query must step to
  /// the next match rather than "search again".
  String _searchedFor = '';
  bool _searching = false;

  /// Read aloud (roadmap v1.4.3). Created with the page so that closing it
  /// silences it.
  late final ReadAloud _readAloud =
      ReadAloud(source: _PdfSpeech(this), engine: widget.speechEngine);
  bool _speaking = false;

  void _onSpeechChanged() {
    final speaking = _readAloud.controller.active;
    if (speaking != _speaking && mounted) setState(() => _speaking = speaking);
  }

  /// Start or stop reading aloud, from the page on screen.
  Future<void> _toggleReadAloud() async {
    if (_readAloud.controller.active) {
      await _readAloud.stop();
      return;
    }
    final page = _page;
    if (page == null || !_controller.isReady) return;
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (_readAloud.available == null) await _readAloud.init();
    if (!mounted) return;
    if (_readAloud.available != true) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.ttsUnavailable)));
      return;
    }
    await _readAloud.start(page - 1);
    if (mounted && !_readAloud.controller.active) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.ttsNoText)));
    }
  }

  /// The volume keys as page turns, when the setting is on (Android).
  late final VolumeKeys _volumeKeys = VolumeKeys(
    isActive: () => mounted && (ModalRoute.of(context)?.isCurrent ?? true),
    onStep: (delta) => _stepPage(delta),
  );

  /// Ctrl+F / Ctrl+G, which have to work before the page is clicked.
  late final ReaderHotkeys _hotkeys = ReaderHotkeys(
    isActive: () => mounted && (ModalRoute.of(context)?.isCurrent ?? true),
    onFind: _openSearch,
    onGoTo: _promptPageJump,
    onEscape: () {
      if (!_searching) return false;
      _closeSearch();
      return true;
    },
    isPaged: () => _mode == PdfPageMode.paged,
    onPageStep: _stepPage,
    onNudge: _nudge,
    onReadAloud: _toggleReadAloud,
  );

  /// A whole page, in either mode.
  ///
  /// In paged mode that is what the viewer already does; in a continuous
  /// scroll it is a screenful, which is what Page Down means everywhere else
  /// and is not the same as "the next page boundary" — a scroll has no notion
  /// of landing on one.
  void _stepPage(int delta) {
    if (!_controller.isReady) return;
    if (_mode == PdfPageMode.paged) {
      _step(delta);
      return;
    }
    _scrollBy(_controller.visibleRect.height * 0.9 * delta);
  }

  /// The keys pdfrx hears because the page has focus.
  ///
  /// It has its own idea of what they do, and [ReaderHotkeys] has already acted
  /// on the press by the time it asks — answered twice, one press turned two
  /// pages. So the press is claimed here, a key held down goes on repeating,
  /// and the rest are given the reader's own way of turning to a page.
  bool? _onViewerKey(
      PdfViewerKeyHandlerParams _, LogicalKeyboardKey key, bool pressed) {
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return null;
    }
    final paged = _mode == PdfPageMode.paged;
    switch (key) {
      case LogicalKeyboardKey.pageDown || LogicalKeyboardKey.pageUp:
        if (!pressed) _stepPage(key == LogicalKeyboardKey.pageDown ? 1 : -1);
        return true;
      case LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.arrowUp:
        final delta = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
        if (!pressed) paged ? _stepPage(delta) : _nudge(delta);
        return true;
      case LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowLeft
          when paged:
        if (!pressed) _stepPage(key == LogicalKeyboardKey.arrowRight ? 1 : -1);
        return true;
      case LogicalKeyboardKey.space when paged:
        _stepPage(keyboard.isShiftPressed ? -1 : 1);
        return true;
      case LogicalKeyboardKey.home when paged:
        _goToPage(1);
        return true;
      case LogicalKeyboardKey.end when paged:
        _goToPage(_controller.pageCount);
        return true;
    }
    return null;
  }

  /// A few lines, for the arrow keys in a continuous scroll.
  void _nudge(int delta) {
    if (!_controller.isReady) return;
    _scrollBy(_controller.visibleRect.height * 0.12 * delta);
  }

  void _scrollBy(double dy) {
    _untouched = false;
    // From the top-left corner, which is what `goToPosition` places; measured
    // from the centre, a "page down" went a screen and a half and skipped text.
    _controller.goToPosition(
      documentOffset: _controller.visibleRect.topLeft + Offset(0, dy),
      duration: const Duration(milliseconds: 120),
    );
  }

  @override
  void initState() {
    super.initState();
    ReaderSystemUi.enter();
    // Hand the shelf's memory back before asking PDFium for page bitmaps. The
    // covers behind this page are worth hundreds of megabytes on a phone and
    // none of them are on screen now; the shelf re-decodes what it needs when
    // you come back, which is a moment of work against a reader that cannot
    // allocate a page at all.
    if (Platform.isAndroid || Platform.isIOS) {
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    }
    _hotkeys.attach();
    _readAloud.addListener(_onSpeechChanged);
    _readAloud.init();
    _watchForASlowOpen();
    _loadPace();
    // Every move of the page, by hand or by itself, is reading.
    _controller.addListener(_sitting.active);
    _annotationsSub =
        _annotations.watchForBook(widget.book.id).listen((annotations) {
      _highlights.update(annotations);
      _ink.adopt(annotations);
      if (!mounted) return;
      // The toolbar reads the ink (whether there is anything to undo); a
      // highlight or a note is only ever drawn on the pages. Rebuilding the
      // whole reader for the second kind repainted everything for no reason.
      final fingerprint = Object.hashAll([
        for (final a in annotations)
          if (AnnotationKind.parse(a.kind) == AnnotationKind.ink)
            Object.hash(a.id, a.ink),
      ]);
      if (fingerprint != _inkFingerprint) {
        _inkFingerprint = fingerprint;
        setState(() {});
      } else {
        _repaintPages();
      }
    });
    ReaderSettings.load().then((settings) {
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _chromeHidden = settings.immersive;
      });
      settings.addListener(_onSettingsChanged);
      _volumeKeys.sync(settings.volumeKeysTurnPages);
      // Re-anchor now that the real mode and fit are known.
      //
      // These settings arrive asynchronously, and the viewer is built before
      // they do — with the *defaults* (scroll mode, fit width). If the saved
      // mode or fit differs, the page was framed for one arrangement and then
      // laid out under another, so it has to be framed again. `_applyFit` is a
      // no-op until the document is ready, and `onViewerReady` calls it too, so
      // whichever of the two happens last is the one that frames the page.
      _applyFit();
    });
  }

  void _watchForASlowOpen() {
    _openTimer?.cancel();
    _openTimer = Timer(_openTimeout, () {
      if (mounted && _page == null) setState(() => _slowToOpen = true);
    });
  }

  /// Builds the viewer again from scratch, with a fresh document ref.
  ///
  /// A safety net: the known cause of a page that never arrived (the viewer
  /// being rebuilt under a ref that kept changing, see [_documentRef]) is fixed,
  /// but a file that genuinely fails to open — or a load that stalls — should
  /// still have a way out that is not closing the book and opening it again.
  void _retryOpen() {
    setState(() {
      _viewerAttempt++;
      _documentRef = _newDocumentRef();
      _slowToOpen = false;
    });
    _watchForASlowOpen();
  }

  @override
  void dispose() {
    ReaderSystemUi.leave();
    _autoTicker?.dispose();
    _livePoints.dispose();
    // The wakelock belongs to this page, not to the app.
    unawaited(WakelockPlus.disable().catchError((_) {}));
    _openTimer?.cancel();
    _hotkeys.detach();
    _volumeKeys.dispose();
    _readAloud.removeListener(_onSpeechChanged);
    _readAloud.dispose();
    _controller.removeListener(_sitting.active);
    // Closing the sitting is fire-and-forget: the widget is going away, and a
    // dropped write costs one session row, not correctness.
    _sitting.close(page: _place ?? _page);
    _annotationsSub?.cancel();
    _highlights.dispose();
    _searcher?.removeListener(_onSearchChanged);
    _searcher?.dispose();
    _searchDebounce.cancel();
    _searchController.dispose();
    _searchFocus.dispose();
    _settings?.removeListener(_onSettingsChanged);
    super.dispose();
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    _volumeKeys.sync(_settings?.volumeKeysTurnPages ?? false);
    setState(() {});
    _applyFit();
  }

  void _onSearchChanged() {
    if (mounted) setState(() {});
  }

  /// Re-anchors the current page for the chosen fit. `topCenter` leaves a tall
  /// page free to scroll (fit width); `all` frames the whole page.
  Future<void> _applyFit({Duration duration = _moveTime}) async {
    final page = _page;
    if (page == null || !_controller.isReady) return;
    // Also what re-frames the page when the mode changes, so switching to
    // paged mode lands on a page rather than leaving you across a seam.
    final framing = ++_framings;
    _framing = true;
    try {
      if (_placesPages) {
        await _placePages(page,
            zoom: _restingZoom(page) ?? _controller.currentZoom,
            duration: duration);
      } else if (_settings?.pdfFit == PdfFit.page) {
        // `goToPage` only ever zooms out (see [_fitWidth]); coming back from
        // two pages, one page has to grow.
        final zoom = _restingZoom(page);
        if (zoom != null && _controller.currentZoom < zoom * 0.99) {
          await _controller.goToArea(
            rect: _controller.layout.pageLayouts[page - 1].inflate(_pageMargin),
            anchor: PdfPageAnchor.all,
            duration: Duration.zero,
          );
        }
        await _controller.goToPage(
            pageNumber: page, anchor: PdfPageAnchor.all, duration: duration);
      } else {
        await _fitWidth(page, duration);
      }
    } finally {
      if (framing == _framings) _framing = false;
    }
  }

  /// Whether the book is still as it opened, nobody having moved it.
  bool _untouched = true;

  /// How long the view takes to move to another page: pdfrx's own time.
  static const _moveTime = Duration(milliseconds: 200);

  /// The gap round each page, which is pdfrx's default.
  static const _pageMargin = 8.0;

  /// Whether this page puts the view on its pages itself: whenever pages are
  /// turned, and whenever two are side by side. pdfrx only knows how to go to
  /// one page of a scroll.
  bool get _placesPages => _spreads.twoUp || _mode == PdfPageMode.paged;

  /// The zoom at which the pages shown with [page] fit the window as chosen.
  double? _restingZoom(int page) {
    final pages = _controller.layout.pageLayouts;
    if (page < 1 || page > pages.length) return null;
    final rect = fitRect(pages, _spreads, page);
    final view = _controller.viewSize;
    if (rect.isEmpty || view.isEmpty) return null;
    return _settings?.pdfFit == PdfFit.page
        ? math.min(view.width / (rect.width + _pageMargin * 2),
            view.height / (rect.height + _pageMargin * 2))
        : view.width / rect.width;
  }

  /// Puts the view on the pages shown with [page], at [zoom]: in the middle
  /// when they fit the window, from the top when they do not.
  Future<void> _placePages(
    int page, {
    required double zoom,
    Duration duration = _moveTime,
  }) async {
    final pages = _controller.layout.pageLayouts;
    if (page < 1 || page > pages.length || zoom <= 0) return;
    final fit = fitRect(pages, _spreads, page);
    final paper = spanRect(pages, _spreads.of(page));
    final paged = _mode == PdfPageMode.paged;
    final view = _controller.viewSize / zoom;
    // Zoomed into a pair, the middle is the fold; the reading starts at the
    // left.
    final x = _spreads.twoUp && fit.width > view.width * 1.01
        ? paper.left + view.width / 2
        : fit.center.dx;
    final y = paged && fit.height <= view.height
        ? fit.center.dy
        : fit.top - (paged ? 0 : _pageMargin) + view.height / 2;
    _aimedAt = page;
    _aimReached = false;
    final to = _controller.calcMatrixFor(Offset(x, y), zoom: zoom);
    Future<void> move() => _controller.goTo(to, duration: duration);
    // A scroll still has the ends of the document to stop at.
    await (paged ? _unclamped(move) : move());
    if (mounted && _controller.isReady) _controller.setCurrentPageNumber(page);
  }

  /// The page last placed, and whether it has come into view since. It is the
  /// one being read while it stays in view, whatever else is.
  int? _aimedAt;
  bool _aimReached = false;

  /// The page that stands while the pages are being laid out afresh. The view
  /// is over the wrong part of the document until it has been placed again, and
  /// whatever page it happens to be over then has not been turned to.
  int? _held;

  int? _pageInView(
      Rect visible, List<Rect> pages, PdfViewerController controller) {
    if (_held case final held?) return held;
    final page = pageInView(
      visible: visible,
      pages: pages,
      spreads: _spreads,
      current: controller.pageNumber,
      target: _aimedAt,
    );
    if (page == _aimedAt) {
      _aimReached = true;
    } else if (_aimReached) {
      _aimedAt = null;
    }
    return page;
  }

  /// Decides how many pages are side by side in a window of [window], and
  /// re-frames the page being read when that changes. Called by [build], so the
  /// viewer is given the new layout in the same frame.
  ///
  /// By the window rather than the room the viewer has: that changes when the
  /// toolbar hides or a keyboard opens, neither of which should turn two pages
  /// into one.
  void _syncSpreads(Size window) {
    final settings = _settings;
    final count = _pageCount ?? 0;
    final cover = settings?.pdfFirstPageIsCover ?? true;
    final two = settings != null &&
        _controller.isReady &&
        PageSpreads.hasPairs(count, cover: cover) &&
        switch (settings.pdfPages) {
          PdfPages.one => false,
          PdfPages.two => true,
          PdfPages.auto =>
            twoPagesFit(window: window, page: _typicalPage ?? Size.zero),
        };
    final next = two
        ? PageSpreads.pairs(count, cover: cover)
        : PageSpreads.single(count);
    if (next == _spreads) return;
    final relaid =
        next.twoUp != _spreads.twoUp || next.cover != _spreads.cover;
    _spreads = next;
    if (relaid && _page != null) _reframe(relaid: true);
  }

  /// What most pages of this document measure, of those measured so far.
  Size? get _typicalPage {
    final pages = _controller.pages;
    if (!identical(pages, _typicalOf)) {
      _typicalOf = pages;
      _typical = typicalPageSize([
        for (final page in pages)
          if (page.isLoaded) page.size,
      ]);
    }
    return _typical;
  }

  List<PdfPage>? _typicalOf;
  Size? _typical;

  /// The room the viewer has, to notice it change.
  Size? _viewerSize;

  /// Keeps the pages fitted as the window is resized or the tablet turned, for
  /// anyone who has asked for more than one page; zoomed in, the view is left
  /// where it is.
  void _syncViewerSize(Size size) {
    final before = _viewerSize;
    _viewerSize = size;
    if (before == null || before == size) return;
    if ((_settings?.pdfPages ?? PdfPages.one) == PdfPages.one) return;
    if (_atRestingZoom) _reframe(relaid: false);
  }

  bool _reframing = false;
  bool _relaid = false;

  /// Places the page being read again once the viewer has its new shape.
  void _reframe({required bool relaid}) {
    final page = _held ??= _page;
    _relaid |= relaid;
    if (page == null || _reframing) return;
    _reframing = true;
    // pdfrx moves the view for a new size in a microtask of its own, asked for
    // during this frame's build; this has to come after it.
    WidgetsBinding.instance.addPostFrameCallback((_) => scheduleMicrotask(() {
          final relaid = _relaid;
          _reframing = _relaid = false;
          if (!mounted) return;
          if (_controller.isReady) {
            if (relaid || _mode == PdfPageMode.paged) {
              _applyFit(duration: Duration.zero);
            } else {
              _refitInPlace();
            }
          }
          setState(() => _held = null);
          if (!relaid) return;
          _refreshBookmark(page);
          // The end may have come into view beside the page being read. The
          // other way round is not a turn back, so nothing is saved for it.
          if (_spreads.placeOf(page) != page) _record(page);
        }));
  }

  /// Fits the width again in a scroll without going back to a page's top.
  void _refitInPlace() {
    final page = _page;
    final zoom = page == null ? null : _restingZoom(page);
    if (page == null || zoom == null) return;
    final top = _controller.visibleRect.top;
    final fit = fitRect(_controller.layout.pageLayouts, _spreads, page);
    _controller.goTo(
      _controller.calcMatrixFor(
        Offset(fit.center.dx, top + _controller.viewSize.height / zoom / 2),
        zoom: zoom,
      ),
      duration: Duration.zero,
    );
  }

  /// The pages in pairs. pdfrx asks again on every frame of a scroll, so the
  /// answer is kept until the pages (which are measured as the document loads)
  /// or the pairing change.
  PdfPageLayout _layOutPairs(List<PdfPage> pages, PdfViewerParams params) {
    final kept = _pairs;
    if (kept != null && identical(pages, _pairsOf) && _pairsBy == _spreads) {
      return kept;
    }
    final laid = layOutSpreads([for (final page in pages) page.size], _spreads,
        margin: params.margin);
    _pairsOf = pages;
    _pairsBy = _spreads;
    return _pairs =
        PdfPageLayout(pageLayouts: laid.pages, documentSize: laid.size);
  }

  PdfPageLayout? _pairs;
  List<PdfPage>? _pairsOf;
  PageSpreads? _pairsBy;

  /// How finely pages are drawn ahead of time with two side by side.
  ///
  /// pdfrx draws each page near the window whole, at 200 dpi, and keeps it: 15
  /// MB for an A4 page. A screenful either way is three pages in a scroll of
  /// single ones and six in pairs. Drawn as finely as they are shown instead,
  /// and no finer, six cost about what those three do; what is zoomed into is
  /// drawn sharp on top, as it always was. In steps, so that dragging a
  /// window's edge does not draw everything again at every pixel.
  double _pairRenderingScale(BuildContext context, PdfPage page,
      PdfViewerController controller, double estimated) {
    final largest = math.max(page.width, page.height);
    final most = math.min(estimated, largest > 2000 ? 2000 / largest : estimated);
    final zoom = _restingZoom(page.pageNumber);
    if (zoom == null) return most;
    final shown = zoom * MediaQuery.devicePixelRatioOf(context);
    return math.min(most, (shown * 4).ceil() / 4);
  }

  /// Zooms so the page's *width* fills the viewport.
  ///
  /// **Not `goToPage`**, which is what this used to call and why *Fit width*
  /// appeared to do nothing while *Fit page* worked. pdfrx computes a fit as
  /// `min(viewW / rect.width, viewH / rect.height)` and then clamps it with
  /// `zoomMax: currentZoom` (still so in 2.12) — so `goToPage` can only ever
  /// zoom *out*. Fitting a whole page usually is zooming out, so that one
  /// worked; fitting the width of a portrait page means zooming *in*, and the
  /// clamp swallowed it.
  ///
  /// `goToArea` applies no such clamp. Handing it a rect as wide as the page
  /// and shaped like the viewport makes both terms of that `min` equal
  /// `viewW / pageWidth`, which is fit-width exactly.
  Future<void> _fitWidth(int page, Duration duration) async {
    final pages = _controller.layout.pageLayouts;
    if (page < 1 || page > pages.length) return;
    final rect = pages[page - 1];
    final view = _controller.viewSize;
    if (view.width <= 0 || view.height <= 0) return;
    await _controller.goToArea(
      rect: Rect.fromLTWH(
        rect.left,
        rect.top,
        rect.width,
        rect.width * view.height / view.width,
      ),
      anchor: PdfPageAnchor.topCenter,
      duration: duration,
    );
  }

  Future<void> _promptPageJump() async {
    final controller = TextEditingController();
    final l10n = L10n.of(context);
    final target = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.readerGoToPageTitle(_pageCount ?? 1)),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          onSubmitted: (value) =>
              Navigator.pop(dialogContext, int.tryParse(value)),
          decoration: InputDecoration(hintText: l10n.readerPageNumberHint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, int.tryParse(controller.text)),
            child: Text(l10n.readerGo),
          ),
        ],
      ),
    );
    final count = _pageCount;
    if (target == null || count == null || !_controller.isReady) return;
    await _goToPage(target.clamp(1, count));
  }

  void _onPageChanged(int? page) {
    if (page == null || !_controller.isReady) return;
    if (_held != null && page != _held) return;
    // The document is up: whatever the clock was waiting for has happened.
    _openTimer?.cancel();
    setState(() {
      _slowToOpen = false;
      _page = page;
      _pageCount = _controller.pageCount;
    });
    _record(page);
    _refreshBookmark(page);
  }

  /// Saves where the book is read to, and counts it in the sitting.
  void _record(int page) {
    final place = _place = _spreads.placeOf(page);
    if (_peek.counts(page, settling: _framing)) _savePlace(place);
    _sitting
      ..open(page: place)
      ..active(page: place);
  }

  void _savePlace(int page) {
    // Fire-and-forget; tiny row update, safe to do per page turn.
    widget.repository.saveReadingPosition(
        widget.book.id, page, _controller.pageCount);
    final bookFile = widget.bookFile;
    if (bookFile == null) return;
    // And against this file, so a PDF and an EPUB of the same book keep
    // their places apart (8/25 request).
    widget.repository.readingPositions.saveFilePosition(
      fileId: bookFile.id,
      bookId: widget.book.id,
      progress:
          _controller.pageCount == 0 ? 0 : page / _controller.pageCount,
      page: page,
    );
  }

  /// The marker currently in hand. A setting, not a question asked per
  /// highlight — see [HighlightColorButton].
  HighlightColor get _highlightColour =>
      HighlightColor.fromArgb(_settings?.highlightColor);

  /// The mode in force, before the settings have finished loading.
  PdfPageMode get _mode => _settings?.pdfMode ?? PdfPageMode.scroll;

  /// Where a pointer went down, and when — the two numbers a swipe is made of.
  ///
  /// A raw [Listener] rather than a `GestureDetector`: pdfrx runs its own pan
  /// and zoom recognisers on the same pixels, and a competing recogniser would
  /// have to win the arena to see anything, which would cost the panning that
  /// is the viewer's whole job. A Listener observes without competing, and
  /// these fields are what it observes.
  Offset? _pointerDownAt;
  DateTime? _pointerDownTime;

  /// While a mostly-vertical drag is in progress in continuous mode, the
  /// horizontal offset it started at. [_clamp] pins the viewport to it, so a
  /// page you have zoomed into does not wander sideways while you read down it
  /// (next features: the axis-lock request).
  double? _lockedX;

  /// Set once a drag has committed to being vertical, so a diagonal wobble
  /// early in a gesture cannot flip it back and forth.
  bool _axisDecided = false;

  /// Bumped to build a fresh viewer, which is what *Try again* does — the same
  /// thing closing the book and opening it again does, without the trip. Also
  /// the discriminator in [_documentRef]'s key.
  int _viewerAttempt = 0;

  /// Set when the document has taken long enough that something is wrong.
  bool _slowToOpen = false;
  Timer? _openTimer;

  /// How long a document may take before the reader stops pretending it is
  /// about to appear. Measured against a 46 MB PDF opening in 150 ms on a
  /// phone; anything past this is not slow, it is stuck.
  static const _openTimeout = Duration(seconds: 8);

  /// True while a jump is being started, which suspends [_clamp].
  bool _navigating = false;

  /// Starts [move] with [_clamp] out of the way.
  ///
  /// In paged mode the clamp refuses anything that would move a page shown
  /// whole, and pdfrx puts the destination of every jump through it — so a jump
  /// that does not come through here goes nowhere. Only the destination is ever
  /// clamped, never the frames on the way to it, and it is worked out before
  /// [move] first waits; so the clamp is back as soon as this returns.
  Future<void> _unclamped(Future<void> Function() move) {
    _navigating = true;
    try {
      return move();
    } finally {
      _navigating = false;
    }
  }

  /// Goes to [page], however it was asked for: the page box, a mark in the
  /// list, the voice moving on.
  Future<void> _goToPage(int page) async {
    if (!_controller.isReady) return;
    _untouched = false;
    if (!_placesPages) {
      await _controller.goToPage(pageNumber: page);
      return;
    }
    final resting = _restingZoom(page);
    if (resting == null) return;
    final now = _controller.currentZoom;
    final double zoom;
    if (_mode == PdfPageMode.scroll) {
      // No wider than the window, and otherwise as it is.
      final fit = fitRect(_controller.layout.pageLayouts, _spreads, page);
      zoom = math.min(
          now, _controller.viewSize.width / (fit.width + _pageMargin * 2));
    } else {
      zoom = _settings?.pdfFit == PdfFit.page || _atRestingZoom ? resting : now;
    }
    await _placePages(page, zoom: zoom);
  }

  /// Brings a search hit into view, in either mode.
  ///
  /// Paged mode needs the page turned first: pdfrx only scrolls far enough to
  /// uncover the words, which would leave the view across two pages.
  Future<void> _showMatch(PdfPageTextRange match) async {
    if (!_controller.isReady) return;
    _untouched = false;
    _aimedAt = match.pageNumber;
    _aimReached = false;
    if (_mode != PdfPageMode.paged) return;
    final pages = _controller.layout.pageLayouts;
    final words = _controller.calcRectForRectInsidePage(
        pageNumber: match.pageNumber, rect: match.bounds);
    final zoom = _atRestingZoom
        ? _restingZoom(match.pageNumber) ?? _controller.currentZoom
        : _controller.currentZoom;
    final view = _controller.viewSize;
    final centre = clampToPage(
      centre: words.center,
      page: spanRect(pages, _spreads.of(match.pageNumber)),
      viewport: Size(view.width / zoom, view.height / zoom),
    );
    await _unclamped(
        () => _controller.goTo(_controller.calcMatrixFor(centre, zoom: zoom)));
  }

  /// The previous or next page. Only reachable in [PdfPageMode.paged] — in
  /// scrolling mode the edges are not there, because scrolling is the control.
  Future<void> _step(int direction) async {
    if (!_controller.isReady) return;
    final page = _page;
    if (page == null || _pageCount == null) return;
    final target = _spreads.step(page, direction);
    if (target != null) await _goToPage(target);
  }

  /// Pages a minute, from this reader's own recorded sittings. Null until
  /// there is enough history to measure, which the counter handles by falling
  /// back to a percentage rather than inventing a time.
  double? _pace;

  Future<void> _loadPace() async {
    final pace = await measuredPdfPace(widget.repository.db);
    if (mounted) setState(() => _pace = pace);
  }

  /// Enters or leaves reading mode.
  ///
  /// Reading mode is the chrome gone — no toolbar, no scroll thumb — and the
  /// screen kept awake, because reading is the one thing you do with a phone
  /// without touching it, and a page that dims halfway down is the reason
  /// people tap at nothing. Leaving it puts the screen back on the system's
  /// own timeout.
  Future<void> _setReadingMode(bool on) async {
    setState(() => _chromeHidden = on);
    try {
      if (on) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {
      // A platform without a wakelock, or one that refuses: reading mode is
      // still reading mode without it.
    }
  }

  /// The self-scroller: a ticker, the offset it is driving, and whether a
  /// finger is currently on the page (next features: "scroll for you slowly,
  /// continuously").
  ///
  /// It moves the viewport's own translation rather than animating a jump,
  /// because the point is continuous motion — a series of `goTo` animations
  /// would arrive in steps, which is the reading-by-page-turn it replaces.
  Ticker? _autoTicker;
  Duration _autoLastTick = Duration.zero;
  double? _autoY;
  int _autoStuckFrames = 0;

  /// While a finger is down the scroller holds still, so you can drag the page
  /// where you want it and have it carry on from there when you let go.
  bool _autoHeld = false;

  bool get _autoScrolling => _autoTicker?.isActive ?? false;

  /// The speed in force: what you last set, or your own measured pace, or a
  /// slow default. Never a fabricated pace presented as measured — see
  /// [defaultAutoScrollPagesPerMinute].
  double get _autoSpeed => clampAutoScrollSpeed(
        _settings?.autoScrollPagesPerMinute ??
            _pace ??
            defaultAutoScrollPagesPerMinute,
        min: minAutoScrollPagesPerMinute,
        max: maxAutoScrollPagesPerMinute,
      );

  /// A page as drawn, which is what a pen's width is measured against.
  double _heightOnScreen(int? page) {
    if (page == null || !_controller.isReady) return 0;
    final pages = _controller.layout.pageLayouts;
    if (page < 1 || page > pages.length) return 0;
    return pages[page - 1].height * _controller.currentZoom;
  }

  /// How far down a page's worth of reading goes, which is what "a page a
  /// minute" means on screen: with two side by side, half of their height.
  double get _pageTravelOnScreen {
    if (_page == null || !_controller.isReady) return 0;
    final pages = _controller.layout.pageLayouts;
    final span = _span;
    if (span.last > pages.length) return 0;
    return spanRect(pages, span).height *
        _controller.currentZoom /
        (span.last - span.first + 1);
  }

  void _toggleAutoScroll() {
    if (_autoScrolling) {
      _stopAutoScroll();
    } else {
      _startAutoScroll();
    }
  }

  void _startAutoScroll() {
    if (_mode != PdfPageMode.scroll || !_controller.isReady) return;
    // A drag that ended in a lock would otherwise pin the horizontal offset for
    // the whole of the scroll.
    _lockedX = null;
    _axisDecided = _untouched = false;
    _autoY = null;
    _autoHeld = false;
    _autoStuckFrames = 0;
    _autoLastTick = Duration.zero;
    _autoTicker ??= createTicker(_onAutoTick);
    _autoTicker!.start();
    setState(() {});
  }

  void _stopAutoScroll() {
    _autoTicker?.stop();
    _autoY = null;
    if (mounted) setState(() {});
  }

  void _onAutoTick(Duration elapsed) {
    final seconds = (elapsed - _autoLastTick).inMicroseconds /
        Duration.microsecondsPerSecond;
    _autoLastTick = elapsed;
    // A long gap means the app was away; skip it rather than lurching.
    if (_autoHeld || seconds <= 0 || seconds > 0.5 || !_controller.isReady) {
      return;
    }
    final speed = autoScrollPixelsPerSecond(
      unitsPerMinute: _autoSpeed,
      unitHeightPixels: _pageTravelOnScreen,
    );
    if (speed <= 0) return;
    final before = _controller.value.row1[3];
    // Driven from our own running offset, not from the matrix: at a slow speed
    // a frame moves a third of a pixel, and reading the position back each time
    // would round that away to nothing. Re-synced whenever something else — a
    // drag, a jump — has moved the page out from under us.
    var target = _autoY;
    if (target == null || (target - before).abs() > 2) target = before;
    target -= speed * seconds;
    _controller.value = _controller.value.clone()..setEntry(1, 3, target);
    final after = _controller.value.row1[3];
    _autoY = after;
    // The clamp refuses to move past the last page, so a run of frames that
    // went nowhere is the end of the document — "went nowhere" judged against
    // what this frame asked for, not a fixed pixel amount (see
    // autoScrollFrameStuck: a fixed amount mistook the slowest speed for the
    // end of the document within half a second of pressing play).
    if (autoScrollFrameStuck(attempted: speed * seconds, actual: (after - before).abs())) {
      if (++_autoStuckFrames >= autoScrollStuckFrames) _stopAutoScroll();
    } else {
      _autoStuckFrames = 0;
    }
  }

  Future<void> _setAutoSpeed(double pagesPerMinute) async {
    final settings = _settings;
    if (settings == null) return;
    await settings.setAutoScrollPagesPerMinute(roundAutoScrollSpeed(
      clampAutoScrollSpeed(
        pagesPerMinute,
        min: minAutoScrollPagesPerMinute,
        max: maxAutoScrollPagesPerMinute,
      ),
    ));
  }

  /// What the bar can do, in the order it gives things up.
  ///
  /// Selection actions come first on purpose: while text is selected they are
  /// the only reason the bar is being looked at, and the reading controls can
  /// wait in the menu for a moment.
  List<ReaderAction> _barActions(ReaderSettings? settings) {
    final l10n = L10n.of(context);
    return [
        if (_hasSelection) ...[
          ReaderAction(
            icon: Icons.format_color_text,
            color: _highlightColour.color,
            label: l10n.readerActHighlightIn(_highlightColour.labelOf(l10n)),
            onPressed: _highlightSelection,
          ),
          if (settings != null)
            ReaderAction(
              icon: Icons.palette_outlined,
              label: l10n.readerActHighlighterColour(
                  _highlightColour.labelOf(l10n)),
              onPressed: () => showHighlightColorSheet(
                context,
                selected: _highlightColour,
                onChanged: (colour) => settings.setHighlightColor(colour.argb),
              ),
              widget: HighlightColorButton(
                selected: _highlightColour,
                onChanged: (colour) => settings.setHighlightColor(colour.argb),
              ),
            ),
          ReaderAction(
            icon: Icons.sticky_note_2_outlined,
            label: l10n.readerActNoteOnSelection,
            onPressed: () => _highlightSelection(withNote: true),
          ),
          if (_selectedWord != null)
            ReaderAction(
              icon: Icons.menu_book_outlined,
              label: l10n.readerActLookUp(_selectedWord!),
              onPressed: _defineSelection,
            ),
          ReaderAction(
            icon: Icons.auto_awesome_outlined,
            label: l10n.readerActAskModel,
            onPressed: _askAi,
          ),
          if (settings != null)
            ReaderAction(
              icon: Icons.translate,
              label: l10n.readerActTranslate,
              onPressed: _translateSelection,
            ),
        ],
        if (settings != null)
          ReaderAction(
            icon: settings.pdfMode == PdfPageMode.paged
                ? Icons.auto_stories_outlined
                : Icons.swap_vert,
            label: l10n.readerActPdfModeSwitch(
              settings.pdfMode.labelOf(l10n),
              (settings.pdfMode == PdfPageMode.paged
                      ? PdfPageMode.scroll
                      : PdfPageMode.paged)
                  .labelOf(l10n),
            ),
            onPressed: () => settings.setPdfMode(
              settings.pdfMode == PdfPageMode.paged
                  ? PdfPageMode.scroll
                  : PdfPageMode.paged,
            ),
          ),
        ReaderAction(
          icon: _bookmarkOnPage == null ? Icons.bookmark_outline : Icons.bookmark,
          label: _bookmarkOnPage == null
              ? l10n.readerActBookmarkPage
              : l10n.readerActRemoveBookmark,
          onPressed: _page == null ? null : _toggleBookmark,
        ),
        if (_mode == PdfPageMode.scroll)
          ReaderAction(
            icon: _autoScrolling
                ? Icons.pause_circle_outline
                : Icons.play_circle_outline,
            label: _autoScrolling
                ? l10n.readerActAutoScrollStop
                : l10n.readerActAutoScroll,
            onPressed: _controller.isReady ? _toggleAutoScroll : null,
          ),
        ReaderAction(
          icon: _speaking
              ? Icons.stop_circle_outlined
              : Icons.record_voice_over_outlined,
          label: _speaking ? l10n.ttsStopReading : l10n.ttsReadAloud,
          selected: _speaking,
          onPressed: _controller.isReady ? _toggleReadAloud : null,
        ),
        ReaderAction(
          icon: _penMode ? Icons.edit : Icons.edit_outlined,
          label: _penMode ? l10n.readerActPenStop : l10n.readerActPenStart,
          selected: _penMode,
          onPressed: _controller.isReady ? () => _setPenMode(!_penMode) : null,
        ),
        ReaderAction(
          icon: Icons.fullscreen,
          label: l10n.readerActReadingMode,
          onPressed: () => _setReadingMode(true),
        ),
        ReaderAction(
          icon: Icons.list_alt,
          label: l10n.readerActAnnotations,
          onPressed: _openPanel,
        ),
        ReaderAction(
          icon: Icons.search,
          label: l10n.readerActSearch(commandModifierLabel()),
          // Disabled until the document is loaded, which is also when the
          // searcher exists — a search box that silently does nothing is worse
          // than one that is visibly not ready yet.
          onPressed: _searcher == null ? null : _openSearch,
        ),
      ];
  }

  /// The page under a point in the viewer's own coordinates, and where on that
  /// page it falls — 0,0 its top-left corner, 1,1 its bottom-right.
  ///
  /// Everything written is stored in those fractions rather than in pixels:
  /// see `ink_markup.dart`. This is the one place the two meet.
  ({int page, Offset at})? _pageAt(Offset local) {
    if (!_controller.isReady) return null;
    final inverse = Matrix4.tryInvert(_controller.value);
    if (inverse == null) return null;
    final document = MatrixUtils.transformPoint(inverse, local);
    final pages = _controller.layout.pageLayouts;
    for (var i = 0; i < pages.length; i++) {
      final rect = pages[i];
      if (!rect.contains(document)) continue;
      return (
        page: i + 1,
        at: Offset(
          (document.dx - rect.left) / rect.width,
          (document.dy - rect.top) / rect.height,
        ),
      );
    }
    return null;
  }

  /// The page the pen is working on. Fixed at the start of a stroke so a line
  /// that runs off the bottom of one page does not jump onto the next.
  int? _inkPage;

  double _liveStrokeWidth() => _inkWidth * _heightOnScreen(_inkPage ?? _page);

  /// The page last written on, which is the one *undo* means.
  int? _writtenOn;

  /// Where a text-tool touch went down, to tell a tap from a drag.
  Offset? _textDownAt;

  /// What a drag in the select tool is doing, and what it started from.
  ///
  /// The original mark is kept so every move is computed from where the finger
  /// went down rather than accumulated frame by frame — accumulating is how a
  /// dragged object slowly drifts away from the finger.
  _InkDrag? _drag;

  void _onInkDown(PointerDownEvent event) {
    var hit = _pageAt(event.localPosition);
    if (hit == null) {
      // A note written in the margin has its corner handle off the paper. The
      // select tool still gets the event, aimed at the page the selection is
      // on; every other tool wants the finger on a page.
      final selectedPage = _ink.selectedPage;
      if (_tool != InkTool.select || selectedPage == null) return;
      final at = _fractionOn(selectedPage, event.localPosition);
      if (at == null) return;
      hit = (page: selectedPage, at: at);
    }
    _inkPage = hit.page;
    switch (_tool) {
      case InkTool.select:
        _beginSelectDrag(hit, event.localPosition);
      case InkTool.pen:
        _livePoints.value = [event.localPosition];
      case InkTool.eraser:
        _eraseAt(hit);
      case InkTool.text:
        // Placed on the way up, and only if the finger stayed put: a dialog
        // that opens at the end of a drag is one nobody asked for.
        _textDownAt = event.localPosition;
    }
  }

  void _onInkMove(PointerMoveEvent event) {
    final page = _inkPage;
    if (page == null) return;
    switch (_tool) {
      case InkTool.select:
        final drag = _drag;
        if (drag == null) return;
        // Through the matrix the drag started with: a pinch mid-drag would
        // otherwise make this finger position mean a different point on the
        // page, and the mark would jump.
        final at = _fractionOn(page, event.localPosition, matrix: drag.matrix);
        if (at != null) _moveSelection(at);
      case InkTool.pen:
        _livePoints.value = [..._livePoints.value, event.localPosition];
      case InkTool.eraser:
        final hit = _pageAt(event.localPosition);
        if (hit != null && hit.page == page) _eraseAt(hit);
      case InkTool.text:
        break;
    }
  }

  Future<void> _onInkUp(PointerUpEvent event) async {
    final page = _inkPage;
    _inkPage = null;
    if (page == null) return;
    switch (_tool) {
      case InkTool.select:
        await _endSelectDrag(page);
      case InkTool.pen:
        final points = _livePoints.value;
        _livePoints.value = const [];
        if (points.isEmpty) return;
        final fractions = <Offset>[];
        for (final point in points) {
          final hit = _pageAt(point);
          // Points that wandered onto another page (or off the document) are
          // dropped rather than clamped: a line should stop at the edge of the
          // paper, not fold along it.
          if (hit != null && hit.page == page) fractions.add(hit.at);
        }
        if (fractions.isEmpty) return;
        _writtenOn = page;
        await _annotations.setInk(
          widget.book.id,
          page,
          _ink.markupOf(page).withStroke(InkStroke(
                points: fractions,
                color: _inkColor,
                width: _inkWidth,
              )),
        );
      case InkTool.eraser:
        await _commitErase(page);
      case InkTool.text:
        final from = _textDownAt;
        _textDownAt = null;
        if (from != null && (event.localPosition - from).distance > 10) return;
        final hit = _pageAt(event.localPosition);
        if (hit == null || hit.page != page) return;
        await _writeText(page, hit.at);
    }
  }

  /// Where the eraser has been during this drag, page-relative.
  ///
  /// The *path*, not the result: applying it to the stored page when the finger
  /// lifts means a stroke that arrived from another device mid-drag is erased
  /// too, rather than being overwritten by a snapshot taken before it existed.
  final List<Offset> _erasePath = [];

  /// Where the page under [page] is drawn, in the viewer's own coordinates —
  /// what the painter's text measurements are relative to.
  Rect? _pageRectOnScreen(int page) {
    if (!_controller.isReady) return null;
    final pages = _controller.layout.pageLayouts;
    if (page < 1 || page > pages.length) return null;
    return MatrixUtils.transformRect(_controller.value, pages[page - 1]);
  }

  /// Where [local] falls on [page], whether or not it is over the paper —
  /// and, when [matrix] is given, according to the view as it was *then*.
  ///
  /// Both matter for a drag: the corner handle of a note in the margin sits
  /// off the page, and a two-finger zoom mid-drag would otherwise make the
  /// same finger position mean a different point on the page and the mark
  /// jump. See [_InkDrag.matrix].
  Offset? _fractionOn(int page, Offset local, {Matrix4? matrix}) {
    if (!_controller.isReady) return null;
    final inverse = Matrix4.tryInvert(matrix ?? _controller.value);
    if (inverse == null) return null;
    final pages = _controller.layout.pageLayouts;
    if (page < 1 || page > pages.length) return null;
    final rect = pages[page - 1];
    if (rect.width <= 0 || rect.height <= 0) return null;
    final document = MatrixUtils.transformPoint(inverse, local);
    return Offset(
      (document.dx - rect.left) / rect.width,
      (document.dy - rect.top) / rect.height,
    );
  }

  /// The mark under a point, if any. Text is measured with the same painter
  /// that draws it, so what you can see is what you can grab.
  InkTarget? _markAt(({int page, Offset at}) hit) {
    final pageRect = _pageRectOnScreen(hit.page);
    if (pageRect == null) return null;
    return _ink.markupOf(hit.page).hitTest(
          hit.at,
          // A finger is wider than a pen line: the reach is the eraser's, so
          // a hairline stroke is still selectable.
          inkEraserRadius / 2,
          textBounds: (text) => textBoundsOnPage(text, pageRect),
        );
  }

  /// Whether the finger went down on the corner handle of the selected text —
  /// the one that turns it and changes its size.
  bool _onHandle(({int page, Offset at}) hit) {
    final target = _ink.selected;
    if (target == null ||
        target.kind != InkTargetKind.text ||
        _ink.selectedPage != hit.page) {
      return false;
    }
    final pageRect = _pageRectOnScreen(hit.page);
    if (pageRect == null) return false;
    final markup = _ink.markupOf(hit.page);
    if (target.index >= markup.texts.length) return false;
    final text = markup.texts[target.index];
    final box = textBoundsOnScreen(text, pageRect);
    final origin = fromPageFraction(text.at, pageRect);
    // The handle sits at the box's far corner, turned with the text.
    final corner = origin +
        rotateAbout(
          Offset(box.width + 3, box.height + 3),
          Offset.zero,
          text.rotation,
        );
    final finger = fromPageFraction(hit.at, pageRect);
    return (finger - corner).distance <= handleRadius * 2.5;
  }

  /// A touch in the select tool: the handle if it caught it, otherwise
  /// whatever mark is under the finger — and nothing is also an answer, since
  /// tapping the page is how you put a mark down.
  void _beginSelectDrag(({int page, Offset at}) hit, Offset local) {
    final markup = _ink.markupOf(hit.page);
    if (_onHandle(hit)) {
      final target = _ink.selected!;
      setState(() {
        _drag = _InkDrag(
          target: target,
          from: hit.at,
          matrix: _controller.value.clone(),
          text: markup.texts[target.index],
          handle: true,
        );
        _ink.pendingPage = hit.page;
        _ink.pending = markup;
      });
      return;
    }
    final target = _markAt(hit);
    setState(() {
      _ink.selected = target;
      _ink.selectedPage = target == null ? null : hit.page;
      _drag = target == null
          ? null
          : _InkDrag(
              target: target,
              from: hit.at,
              matrix: _controller.value.clone(),
              stroke: target.kind == InkTargetKind.stroke
                  ? markup.strokes[target.index]
                  : null,
              text: target.kind == InkTargetKind.text
                  ? markup.texts[target.index]
                  : null,
            );
      if (target != null) {
        _ink.pendingPage = hit.page;
        _ink.pending = markup;
      }
    });
  }

  /// Moving, or turning and resizing — on screen only, until the finger lifts.
  void _moveSelection(Offset at) {
    final drag = _drag;
    final page = _ink.pendingPage;
    if (drag == null || page == null) return;
    final stored = _ink.markupOf(page);
    setState(() {
      if (drag.handle) {
        final text = drag.text!;
        // The turn is the angle the finger has swept about the text's anchor;
        // the size is how much further away it has moved. One gesture, because
        // on paper turning a note and writing it bigger are one motion.
        final was = drag.from - text.at;
        final now = at - text.at;
        if (was.distance < 1e-6 || now.distance < 1e-6) return;
        final turn = math.atan2(now.dy, now.dx) - math.atan2(was.dy, was.dx);
        final scale = now.distance / was.distance;
        _ink.pending = stored.replacingText(
          drag.target.index,
          text.copyWith(
            rotation: text.rotation + turn,
            size: (text.size * scale)
                .clamp(minInkTextSize, maxInkTextSize)
                .toDouble(),
          ),
        );
        return;
      }
      final by = at - drag.from;
      _ink.pending = switch (drag.target.kind) {
        InkTargetKind.stroke =>
          stored.replacingStroke(drag.target.index, drag.stroke!.movedBy(by)),
        InkTargetKind.text =>
          stored.replacingText(drag.target.index, drag.text!.movedBy(by)),
      };
    });
  }

  /// Stores where it ended up, once.
  Future<void> _endSelectDrag(int page) async {
    final drag = _drag;
    final moved = _ink.pending;
    _drag = null;
    if (drag == null || moved == null) {
      setState(() {
        _ink.pending = null;
        _ink.pendingPage = null;
      });
      return;
    }
    setState(() {
      _ink.pending = null;
      _ink.pendingPage = null;
    });
    // A tap that selected something without moving it has nothing to store —
    // and storing it anyway would dirty the page and push an identical
    // payload to every other device.
    if (moved.encode() == _ink.markupOf(page).encode()) return;
    await _annotations.setInk(widget.book.id, page, moved);
  }

  /// Applies a change to the selected piece of text — the buttons' path, where
  /// the handle is the gesture's.
  Future<void> _changeSelectedText(InkText Function(InkText) change) async {
    final target = _ink.selected;
    final page = _ink.selectedPage;
    if (target == null || page == null || target.kind != InkTargetKind.text) {
      return;
    }
    final markup = _ink.markupOf(page);
    if (target.index >= markup.texts.length) return;
    await _annotations.setInk(
      widget.book.id,
      page,
      markup.replacingText(target.index, change(markup.texts[target.index])),
    );
  }

  Future<void> _editSelectedText() async {
    final target = _ink.selected;
    final page = _ink.selectedPage;
    if (target == null || page == null || target.kind != InkTargetKind.text) {
      return;
    }
    final markup = _ink.markupOf(page);
    if (target.index >= markup.texts.length) return;
    final words = await _promptForText(markup.texts[target.index].text);
    if (words == null) return;
    await _changeSelectedText((text) => text.copyWith(text: words));
  }

  Future<void> _deleteSelected() async {
    final target = _ink.selected;
    final page = _ink.selectedPage;
    if (target == null || page == null) return;
    setState(() {
      _ink.selected = null;
      _ink.selectedPage = null;
    });
    await _annotations.setInk(
      widget.book.id,
      page,
      _ink.markupOf(page).without(target),
    );
  }

  /// Rubs out what the eraser touched — on screen only, until the finger lifts.
  void _eraseAt(({int page, Offset at}) hit) {
    _erasePath.add(hit.at);
    final before = _ink.pendingPage == hit.page
        ? (_ink.pending ?? _ink.markupOf(hit.page))
        : _ink.markupOf(hit.page);
    final after = before.erasedAt(hit.at, inkEraserRadius);
    _ink.pendingPage = hit.page;
    if (after.strokes.length == before.strokes.length &&
        after.texts.length == before.texts.length) {
      _ink.pending = before;
      return;
    }
    setState(() => _ink.pending = after);
  }

  /// Stores what the eraser left behind, applied to the page as it stands now.
  Future<void> _commitErase(int page) async {
    final path = [..._erasePath];
    _erasePath.clear();
    setState(() {
      _ink.pending = null;
      _ink.pendingPage = null;
    });
    if (path.isEmpty) return;
    final stored = _ink.markupOf(page);
    var left = stored;
    for (final at in path) {
      left = left.erasedAt(at, inkEraserRadius);
    }
    if (left.strokes.length == stored.strokes.length &&
        left.texts.length == stored.texts.length) {
      return; // nothing was actually rubbed out
    }
    await _annotations.setInk(widget.book.id, page, left);
  }

  Future<void> _writeText(int page, Offset at) async {
    final text = await _promptForText('');
    if (text == null) return;
    _writtenOn = page;
    await _annotations.setInk(
      widget.book.id,
      page,
      _ink.markupOf(page).withText(InkText(
            at: at,
            text: text,
            color: _inkColor,
            size: inkTextSize,
          )),
    );
  }

  /// The words for a note, new or being changed. Null when nothing was typed.
  Future<String?> _promptForText(String initial) async {
    final controller = TextEditingController(text: initial);
    final l10n = L10n.of(context);
    final text = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.readerPenTitle),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 3,
          minLines: 1,
          decoration: InputDecoration(hintText: l10n.readerPenHint),
          onSubmitted: (value) => Navigator.pop(dialogContext, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: Text(l10n.readerPenWrite),
          ),
        ],
      ),
    );
    if (text == null || text.trim().isEmpty) return null;
    return text.trim();
  }

  /// The page *undo* takes a mark from: of the ones on screen, the one written
  /// on last, or else any that has something to take back.
  int? get _undoPage {
    final page = _page;
    if (page == null) return null;
    final span = _span;
    for (final p in [?_writtenOn, page, span.first, span.last]) {
      if (p >= span.first && p <= span.last && !_ink.markupOf(p).isEmpty) {
        return p;
      }
    }
    return null;
  }

  /// Takes back the last mark on the page you are looking at.
  Future<void> _undoInk() async {
    final page = _undoPage;
    if (page == null) return;
    final markup = _ink.markupOf(page);
    await _annotations.setInk(widget.book.id, page, markup.withoutLast());
  }

  /// Enters or leaves writing mode.
  ///
  /// Turning it on stops the page moving under the pen: panning is off (pinch
  /// still zooms), text selection is off, and the self-scroller — which would
  /// slide the paper out from under a stroke — is stopped.
  void _setPenMode(bool on) {
    if (on) {
      _stopAutoScroll();
      _lockedX = null;
      _axisDecided = false;
    }
    setState(() {
      _penMode = on;
      _livePoints.value = const [];
      _ink.selected = null;
      _ink.selectedPage = null;
      _drag = null;
    });
  }

  /// True when the page is shown whole, rather than zoomed into.
  ///
  /// The test that decides whether a swipe turns the page or pans it: once you
  /// have zoomed in, dragging is how you look around the page, and stealing
  /// that to turn pages would make a zoomed page unreadable. A small tolerance
  /// because a "fit" zoom is rarely exactly the fit zoom after an animation.
  bool get _atRestingZoom {
    if (!_controller.isReady) return false;
    final page = _page;
    if (page == null) return false;
    final pages = _controller.layout.pageLayouts;
    if (page < 1 || page > pages.length) return false;
    final rect = fitRect(pages, _spreads, page);
    final view = _controller.viewSize;
    if (rect.width <= 0 || view.width <= 0) return false;
    final fit = _settings?.pdfFit == PdfFit.page
        ? math.min(view.width / rect.width, view.height / rect.height)
        : view.width / rect.width;
    return _controller.currentZoom <= fit * 1.05;
  }

  /// Whether part of the page is below the window, as fitting its width leaves
  /// it on a wide screen. Then a drag up or down moves the page.
  bool get _tallerThanWindow {
    final page = _page;
    if (page == null || !_controller.isReady) return false;
    final pages = _controller.layout.pageLayouts;
    if (page < 1 || page > pages.length) return false;
    return spanRect(pages, _span).height * _controller.currentZoom >
        _controller.viewSize.height * 1.02;
  }

  void _onPointerDown(PointerDownEvent event) {
    // Holds the self-scroller still rather than stopping it: touching the page
    // to steady it is not the same as wanting to stop reading.
    if (_autoScrolling) _autoHeld = true;
    // A touch stops the view where it is, so nothing is being placed any more.
    _framing = _untouched = false;
    _pointerDownAt = event.position;
    _pointerDownTime = DateTime.now();
    _lockedX = null;
    _axisDecided = false;
  }

  /// Decides, once per drag, whether this is a vertical one — and if it is,
  /// remembers where it started horizontally so [_clamp] can hold it there.
  void _onPointerMove(PointerMoveEvent event) {
    if (_axisDecided || _mode != PdfPageMode.scroll) return;
    final from = _pointerDownAt;
    if (from == null) return;
    final delta = event.position - from;
    if (!axisDecided(delta)) return;
    _axisDecided = true;
    if (isVerticalDrag(delta) && !_atRestingZoom) {
      _lockedX = _controller.value.row0[3];
    }
  }

  /// A swipe, if that is what it was: page turns in paged mode.
  void _onPointerUp(PointerUpEvent event) {
    _autoHeld = false;
    final from = _pointerDownAt;
    final at = _pointerDownTime;
    _pointerDownAt = null;
    _pointerDownTime = null;
    _lockedX = null;
    _axisDecided = false;
    if (from == null || at == null) return;
    final turn = swipeTurn(
      delta: event.position - from,
      elapsed: DateTime.now().difference(at),
      paged: _mode == PdfPageMode.paged,
      atRestingZoom: _atRestingZoom,
      tallPage: _tallerThanWindow,
    );
    if (turn == null) return;
    _step(turn == SwipeTurn.forward ? 1 : -1);
  }

  /// The paper the view may move over: the page nearest [centre], and with two
  /// side by side the other one too.
  Rect _paperNearest(List<Rect> pages, Offset centre) {
    final nearest = nearestPage(pages, centre);
    return _spreads.count == pages.length
        ? spanRect(pages, _spreads.of(nearest + 1))
        : pages[nearest];
  }

  /// Pins the viewport inside one page, so paged mode is genuinely paged: you
  /// cannot scroll a second page into view, and you cannot come to rest across
  /// the seam between two. See [clampToPage].
  Matrix4 _clamp(
    Matrix4 matrix,
    Size viewSize,
    PdfPageLayout layout,
    PdfViewerController? controller,
  ) {
    if (_navigating ||
        controller == null ||
        !controller.isReady ||
        layout.pageLayouts.isEmpty) {
      return matrix;
    }
    if (_mode != PdfPageMode.paged) {
      // This hook *replaces* pdfrx's own boundary clamp rather than adding to
      // it, so continuous mode has to ask for it back — without it the document
      // can be dragged off into empty space, and the self-scroller would never
      // find a bottom to stop at.
      final bounded = controller.calcMatrixForClampedToNearestBoundary(
        matrix,
        viewSize: viewSize,
      );
      final zoom = bounded.zoom;
      if (zoom <= 0) return bounded;
      // Sideways, the *page* is the limit rather than the document: pdfrx lays
      // the document out with margins, so its own clamp let you drag on past
      // the paper until there was background on both sides (8/26 report).
      // While a vertical drag is in progress the offset is held outright — the
      // axis lock — and otherwise it is held inside the page.
      final centre = bounded.calcPosition(viewSize);
      final page = _paperNearest(layout.pageLayouts, centre);
      final x = _lockedX == null
          ? clampToPageHorizontally(
              centreX: centre.dx,
              page: page,
              viewportWidth: viewSize.width / zoom,
            )
          : null;
      if (x == null) {
        final held = bounded.clone();
        held.setEntry(0, 3, _lockedX!);
        return held;
      }
      if (x == centre.dx) return bounded;
      return controller.calcMatrixFor(Offset(x, centre.dy),
          zoom: zoom, viewSize: viewSize);
    }
    final zoom = matrix.zoom;
    if (zoom <= 0) return matrix;
    // Paged mode at its resting zoom: the page is shown as it is meant to be
    // seen, so a drag has nothing to reveal. It used to shift the page a little
    // and *then* turn it, which read as a glitch (8/25 report: "it will move
    // momentarily, weirdly, and then it will page down"). Zooming is still
    // free — that is the one thing a drag here could usefully do — so only a
    // change that leaves the zoom alone is refused.
    if (_atRestingZoom &&
        !_tallerThanWindow &&
        (zoom - controller.currentZoom).abs() < 1e-6 &&
        !_penMode) {
      return controller.value;
    }
    // While the pinch is actively changing the zoom, trust pdfrx's own
    // focal-point-preserving matrix outright rather than reclamping it every
    // frame. `clampToPage` centres an axis the page no longer overflows — right
    // for a *settled* pan, where there is genuinely nothing left to slide onto,
    // but a page zoomed from fit up through "now it overflows" spends its early
    // frames exactly in that regime, so reclamping there fights the gesture:
    // the zoom kept re-centring instead of staying under your fingers, and
    // `nearestPage` flipping between neighbours as the forced centre crossed a
    // seam is what made the page hop back and forth (8/30 report). It settles
    // back into bounds on its own the moment the zoom stops changing, on the
    // very next frame this hook sees.
    if ((zoom - controller.currentZoom).abs() > 1e-6) return matrix;
    final centre = matrix.calcPosition(viewSize);
    final page = _paperNearest(layout.pageLayouts, centre);
    final clamped = clampToPage(
      centre: centre,
      page: page,
      viewport: Size(viewSize.width / zoom, viewSize.height / zoom),
    );
    if (clamped == centre) return matrix;
    return controller.calcMatrixFor(clamped, zoom: zoom, viewSize: viewSize);
  }

  Future<void> _refreshBookmark(int page) async {
    // Either of two pages up may carry it, whichever was being read when it
    // was put there.
    final span = _spreads.of(page);
    var existing = await _annotations.bookmarkAtPage(widget.book.id, page);
    for (var p = span.first; existing == null && p <= span.last; p++) {
      if (p == page) continue;
      existing = await _annotations.bookmarkAtPage(widget.book.id, p);
    }
    if (!mounted) return;
    setState(() => _bookmarkOnPage = existing?.id);
  }

  Future<void> _toggleBookmark() async {
    final page = _page;
    if (page == null) return;
    final existing = _bookmarkOnPage;
    if (existing != null) {
      await _annotations.delete(existing);
      if (!mounted) return;
      setState(() => _bookmarkOnPage = null);
      if (_spreads.twoUp) await _refreshBookmark(page);
      return;
    }
    final id = await _annotations.add(
      bookId: widget.book.id,
      kind: AnnotationKind.bookmark,
      page: page,
      locator: PdfPageLocator(page: page),
    );
    if (!mounted) return;
    setState(() => _bookmarkOnPage = id);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(L10n.of(context).readerBookmarkedPage(page))),
    );
  }

  /// Turns the live selection into a highlight.
  ///
  /// The page and character range come from pdfrx's own extracted text, so a PDF
  /// highlight is objective — unlike the EPUB side, nothing here depends on this
  /// app's parsing. A selection spanning pages yields one annotation per page,
  /// because that is what the ranges describe and a single annotation would have
  /// to lie about where it is.
  /// Translates what is selected, and offers to keep the result as a note on
  /// the passage — which is the annotation the note button already writes, so a
  /// translation ends up in the same list as everything else you marked.
  /// The selection as a single word, if that is what it is — the dictionary
  /// was asked for words, not phrases (see [singleWord]).
  String? get _selectedWord => _selectedRanges.isEmpty
      ? null
      : singleWord(_selectedRanges.map((r) => r.text).join(' '));

  Future<void> _defineSelection() async {
    final word = _selectedWord;
    if (word == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(L10n.of(context).readerSelectWord),
      ));
      return;
    }
    final first = _selectedRanges.first;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => DictionarySheet(
        word: word,
        onSaveAsNote: (definition) => _annotations.add(
          bookId: widget.book.id,
          kind: AnnotationKind.note,
          page: first.pageNumber,
          locator: PdfTextLocator(
            page: first.pageNumber,
            start: first.start,
            end: first.end,
          ),
          quotedText: word,
          note: definition,
          color: _highlightColour.argb,
        ),
      ),
    );
  }

  /// The model's settings, loaded the first time something asks for them —
  /// most sittings never do.
  AiSettings? _ai;

  Future<AiSettings> _aiSettings() async => _ai ??= await AiSettings.load();

  /// Sends the selection, or the page, to whatever model has been named.
  ///
  /// The page as a fallback because the request was about getting text *out of*
  /// the PDF, not only out of a selection: "what is this page about" is the
  /// question you have when you have not read it yet, so there is nothing
  /// selected to ask about.
  Future<void> _askAi({bool wholePage = false}) async {
    final page = _page;
    var passage = _selectedRanges.map((r) => r.text).join(' ').trim();
    var what = 'passage';
    if (wholePage || passage.isEmpty) {
      if (page == null) return;
      what = 'page';
      // Everything on screen: with two pages up, "this page" is both.
      final span = _span;
      passage = await _controller.useDocument(
            (document) async {
              final texts = <String>[];
              for (final p in {span.first, span.last}) {
                // pdfrx loads pages progressively, and an unloaded page reads
                // as empty text, so wait for this one before reading it.
                final loaded = await document.pages[p - 1]
                    .waitForLoaded(timeout: const Duration(seconds: 5));
                if (loaded == null) continue;
                texts.add((await loaded.loadStructuredText()).fullText);
              }
              return texts.join('\n');
            },
          ) ??
          '';
      passage = passage.trim();
    }
    if (!mounted) return;
    if (passage.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(L10n.of(context).readerNoTextScan),
      ));
      return;
    }
    final settings = await _aiSettings();
    if (!mounted) return;
    final first = _selectedRanges.isEmpty ? null : _selectedRanges.first;
    final quoted = passage;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => AskAiSheet(
        passage: quoted,
        settings: settings,
        bookTitle: widget.book.title,
        what: what,
        onSaveAsNote: (answer) => _annotations.add(
          bookId: widget.book.id,
          kind: AnnotationKind.note,
          page: first?.pageNumber ?? page,
          locator: first == null
              ? (page == null ? null : PdfPageLocator(page: page))
              : PdfTextLocator(
                  page: first.pageNumber,
                  start: first.start,
                  end: first.end,
                ),
          quotedText: first == null ? null : quoted,
          note: answer,
          color: _highlightColour.argb,
        ),
      ),
    );
  }

  Future<void> _translateSelection() async {
    final settings = _settings;
    final ranges = _selectedRanges;
    if (settings == null) return;
    if (ranges.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(L10n.of(context).readerSelectTextFirst)));
      return;
    }
    final passage = ranges.map((r) => r.text).join(' ').trim();
    final first = ranges.first;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => TranslateSheet(
        passage: passage,
        settings: settings,

        onSaveAsNote: (translation) => _annotations.add(
          bookId: widget.book.id,
          kind: AnnotationKind.note,
          page: first.pageNumber,
          locator: PdfTextLocator(
            page: first.pageNumber,
            start: first.start,
            end: first.end,
          ),
          quotedText: passage,
          note: translation,
          color: _highlightColour.argb,
        ),
      ),
    );
  }

  Future<void> _highlightSelection({bool withNote = false}) async {
    final ranges = _selectedRanges;
    if (ranges.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(L10n.of(context).readerSelectTextFirst)));
      return;
    }

    final colour = _highlightColour;

    String? note;
    if (withNote) {
      note = await _promptNote(ranges.first.text);
      if (note == null || !mounted) return; // cancelled
    }

    for (final range in ranges) {
      await _annotations.add(
        bookId: widget.book.id,
        kind: withNote ? AnnotationKind.note : AnnotationKind.highlight,
        page: range.pageNumber,
        locator: PdfTextLocator(
          page: range.pageNumber,
          start: range.start,
          end: range.end,
        ),
        quotedText: range.text,
        note: note,
        color: colour.argb,
      );
    }
    if (!mounted) return;
    final l10n = L10n.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(withNote
            ? l10n.readerNoteSaved
            : l10n.readerHighlightedPassages(ranges.length)),
      ),
    );
  }

  Future<String?> _promptNote(String quote) async {
    final controller = TextEditingController();
    final l10n = L10n.of(context);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.readerNoteOnPassageTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '“${quote.length > 120 ? '${quote.substring(0, 120)}…' : quote}”',
              style: const TextStyle(fontStyle: FontStyle.italic),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              minLines: 2,
              maxLines: 5,
              decoration: InputDecoration(hintText: l10n.readerNoteHint),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.save),
          ),
        ],
      ),
    );
    return saved == true ? controller.text : null;
  }

  void _openPanel() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: AnnotationsPanel(
          book: widget.book,
          store: _annotations,
          onJump: (locator) {
            final page = switch (locator) {
              PdfPageLocator(:final page) => page,
              PdfTextLocator(:final page) => page,
              _ => null,
            };
            Navigator.of(context).pop();
            if (page != null) _goToPage(page);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final settings = _settings;
    _syncSpreads(MediaQuery.sizeOf(context));
    // The counter names both pages when there are two, so it needs the room.
    final counterWidth = _spreads.twoUp ? kCounterWidth + 36 : kCounterWidth;
    final dark = settings?.nightMode ?? false;
    final readerTheme = settings?.effectiveTheme ?? ReaderTheme.light;
    return Scaffold(
      backgroundColor: readerTheme.background,
      appBar: _chromeHidden
          ? null
          : AppBar(
        backgroundColor: readerTheme.background,
        foregroundColor: readerTheme.foreground,
        title: _searching
            ? ReaderSearchField(
                controller: _searchController,
                focusNode: _searchFocus,
                foreground: readerTheme.foreground,
                onChanged: _onSearchTextChanged,
                onSubmitted: _onSearchSubmitted,
              )
            : Text(widget.book.title),
        actions: [
          if (_searching) ...[
            if (_searcher?.hasMatches ?? false)
              Center(
                child: Text(
                  '${(_searcher!.currentIndex ?? 0) + 1}'
                  '/${_searcher!.matches.length}',
                  style: TextStyle(color: readerTheme.foreground),
                ),
              ),
            IconButton(
              icon: const Icon(Icons.keyboard_arrow_up),
              tooltip: l10n.readerSearchPrevious,
              style: readerSearchIconStyle(readerTheme.foreground),
              onPressed:
                  (_searcher?.hasMatches ?? false) ? _searcher!.goToPrevMatch : null,
            ),
            IconButton(
              icon: const Icon(Icons.keyboard_arrow_down),
              tooltip: l10n.readerSearchNext,
              style: readerSearchIconStyle(readerTheme.foreground),
              onPressed:
                  (_searcher?.hasMatches ?? false) ? _searcher!.goToNextMatch : null,
            ),
            IconButton(
              icon: const Icon(Icons.close),
              tooltip: l10n.readerSearchClose,
              style: readerSearchIconStyle(readerTheme.foreground),
              onPressed: _closeSearch,
            ),
          ],
          if (!_searching) ...[
            if (_page != null && _pageCount != null)
              // The counter is the control: press it to go to a page, hold it
              // to change what it counts. A long book announcing its length on
              // every page turn is the thing being escaped.
              //
              // Width-capped, because the bar's budget below has to know what
              // this costs — an uncapped counter would eat the buttons.
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: counterWidth),
                child: GestureDetector(
                  onLongPress: () {
                    final s = _settings;
                    if (s == null) return;
                    final next = s.pageMetric.next;
                    s.setPageMetric(next);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(next.labelOf(l10n)),
                        duration: const Duration(milliseconds: 900),
                      ),
                    );
                  },
                  child: TextButton(
                    onPressed: _promptPageJump,
                    style: TextButton.styleFrom(
                      foregroundColor: readerTheme.foreground,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: Text(
                      pageMetricLabel(
                        l10n,
                        settings?.pageMetric ?? PageMetric.pagesOf,
                        page: _spreads.placeOf(_page!),
                        span: _span,
                        count: _pageCount!,
                        pagesPerMinute: _pace,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            // Everything else is measured against what is left of the row: on
            // a phone the last few fold into the menu instead of drawing over
            // the back arrow. See `reader_actions.dart`.
            ReaderActionBar(
              foreground: readerTheme.foreground,
              reserved: kLeadingWidth +
                  (_page != null && _pageCount != null ? counterWidth : 0),
              actions: _barActions(settings),
              menuExtras: [
                PopupMenuItem(
                  value: _promptPageJump,
                  child: Text(l10n.readerMenuGoToPage(commandModifierLabel())),
                ),
                PopupMenuItem(
                  value: () => _askAi(wholePage: true),
                  child: Text(l10n.readerMenuAskPage),
                ),
                PopupMenuItem(
                  value: () {
                    final s = _settings;
                    if (s == null) return;
                    ReaderSettingsSheet.show(context,
                        settings: s, pdf: true, readAloud: _readAloud);
                  },
                  child: Text(l10n.readerMenuReadingOptions),
                ),
              ],
            ),
          ],
        ],
      ),
      body: LayoutBuilder(builder: (context, constraints) {
        _syncViewerSize(constraints.biggest);
        // A PDF has no measure to hang the strips off, so they take a tenth of
        // the width — which for a page fitted to the window is its own margin.
        final strip =
            ReaderEdgeTurn.stripWidth(constraints.maxWidth, constraints.maxWidth * 0.8);
        return Stack(children: [
          Listener(
            // Observes; does not compete. See [_onPointerDown].
            onPointerDown: _onPointerDown,
            onPointerSignal: (_) => _untouched = false,
            onPointerPanZoomStart: (_) => _untouched = false,
            onPointerMove: _onPointerMove,
            onPointerUp: _onPointerUp,
            child: GestureDetector(
            onTap: settings?.immersive == true
                ? () => _setReadingMode(!_chromeHidden)
                : null,
            // Keeps outside animations out of the pages: without it a SnackBar
            // sliding in repainted every page for its whole animation, and each
            // repaint makes pdfrx cancel and restart a sharp tile still being
            // rendered. It was added for pages going soft after a note, but
            // that was not the cause: measured, the page stayed sharp through
            // the note dialog, the SnackBar and the repaints. The soft page was
            // the highlight's multiply blend under Impeller (see `markerPaint`).
            child: RepaintBoundary(
              child: nightModeWrap(
              enabled: dark,
              child: PdfViewer(
        _documentRef,
        key: ValueKey(_viewerAttempt),
        controller: _controller,
        initialPageNumber: widget.initialPage ?? widget.book.lastReadPage ?? 1,
        params: PdfViewerParams(
          // pdfrx keeps 100 MB of rendered pages by default. That is a
          // desktop's budget: on a phone it lands on top of the shelf's covers
          // and the engine's own textures, and a reader only ever shows a page
          // or two at once. Measured on a 340-page PDF, the pages either side
          // of the one you are on cost a few megabytes.
          maxImageBytesCachedOnMemory:
              (Platform.isAndroid || Platform.isIOS) ? 32 << 20 : 100 << 20,
          // Inside the filter, so it has to be the colour that *inverts* to
          // the one we want: a dark background here would come out white.
          backgroundColor:
              dark ? ReaderTheme.light.background : readerTheme.background,
          layoutPages: _spreads.twoUp ? _layOutPairs : null,
          getPageRenderingScale: _spreads.twoUp ? _pairRenderingScale : null,
          // pdfrx's own guess serves a plain scroll. It takes pages side by
          // side for a mosaic, and reckons the page from how far down the
          // document the view is.
          calculateCurrentPageNumber:
              _placesPages || _held != null ? _pageInView : null,
          onPageChanged: _onPageChanged,
          // Every page has been measured. Until then each was taken to be as
          // big as the first, so the page opened at may need fitting again —
          // unless the reader has moved on it already — and *Automatic* can
          // only now be sure of what most of them are like.
          onDocumentLoadFinished: (_, _) {
            if (!mounted) return;
            if (_untouched) _applyFit(duration: Duration.zero);
            if (_settings?.pdfPages == PdfPages.auto) setState(() {});
          },
          // Seven times pdfrx's default. Its 0.2 is a crawl on a desktop
          // mouse — a notch moved about ten pixels — and reading a PDF is
          // mostly wheel work.
          scrollByMouseWheel: 1.5,
          // The scrollbar belongs to scrolling. In paged mode there is nothing
          // for it to represent — you are on a page, not somewhere in a river.
          viewerOverlayBuilder: _mode == PdfPageMode.scroll && !_chromeHidden
              ? (context, size, handleLinkTap) => [
                    PdfViewerScrollThumb(
                      controller: _controller,
                      orientation: ScrollbarOrientation.right,
                      // Big enough to grab with a mouse without aiming.
                      thumbSize: const Size(32, 56),
                      margin: 4,
                    ),
                  ]
              : null,
          // A one-finger drag draws instead of panning while the pen is out;
          // pinch-to-zoom is left alone, so you can still move the page.
          panEnabled: !_penMode,
          onKey: _onViewerKey,
          // Both modes: the page clamp when paged, the axis lock when not.
          normalizeMatrix: _clamp,
          onViewerReady: (_, _) {
            // `onPageChanged` only fires on a *change*, so until you scrolled
            // there was no current page: the counter was blank, Bookmark was
            // disabled, and the edge buttons — which turn from `_page` — did
            // nothing at all. Opening the book *is* arriving on a page.
            if (_page == null) _onPageChanged(_controller.pageNumber);
            // At once: measuring the other pages moves the document under an
            // animation, which leaves it where it had got to.
            _applyFit(duration: Duration.zero);
            // Now the controller has a document, so the searcher can exist.
            if (_searcher == null && mounted) {
              setState(() {
                _searcher = _Searcher(_controller, onMatch: _showMatch)
                  ..addListener(_onSearchChanged);
              });
            }
          },
          // Draws the search highlights pdfrx maintains for the active query.
          pagePaintCallbacks: [
            // Highlights first, search matches on top: the transient thing you
            // are hunting for right now should win over the permanent one.
            _highlights.paint,
            // Writing goes over the marker, the way it does on paper.
            _ink.paint,
            if (_searcher != null) _searcher!.pageTextMatchPaintCallback,
          ],
          textSelectionParams: PdfTextSelectionParams(
            // A dragged finger is a pen stroke now, not a selection.
            enabled: !_penMode,
            onTextSelectionChange: (selection) async {
              // Resolved here, while the selection is live, and kept as a
              // snapshot — see [_selectedRanges].
              final ranges = selection.hasSelectedText
                  ? (await selection.getSelectedTextRanges())
                      .where((r) => r.text.trim().isNotEmpty)
                      .toList()
                  : const <PdfPageTextRange>[];
              if (!mounted) return;
              // Only rebuild when something the toolbar shows changes: this
              // fires continuously while dragging. That is the presence of a
              // selection — and whether it is a single word, because that is
              // what decides if the dictionary button is there. Without the
              // second test, narrowing a three-word selection down to one word
              // never brings the button back.
              final had = _hasSelection;
              final hadWord = _selectedWord != null;
              _selectedRanges = ranges;
              // Selecting text is asking for the toolbar: highlight, note,
              // look up, translate all live there. Only on the edge where a
              // selection *appears* — clearing it leaves you out of reading
              // mode, because the next thing you do is one of those.
              if (!had && ranges.isNotEmpty && _chromeHidden) {
                _setReadingMode(false);
              }
              if (ranges.isNotEmpty != had || (_selectedWord != null) != hadWord) {
                setState(() {});
              }
            },
          ),
        ),
      ),
            ),
            ),
          ),
          ),
          // A swipe down from the very top edge brings the chrome back, the way
          // a video player does. A deliberate gesture from a place nothing else
          // uses, rather than a tap: taps are how pages turn.
          if (_speaking)
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: Center(
                child: ReadAloudBar(
                  readAloud: _readAloud,
                  foreground: readerTheme.foreground,
                  background: readerTheme.background,
                ),
              ),
            ),
          if (_chromeHidden)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 48,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragEnd: (details) {
                  if (details.primaryVelocity != null &&
                      details.primaryVelocity! > 0) {
                    _setReadingMode(false);
                  }
                },
              ),
            ),
          // The pen layer. A Listener rather than a GestureDetector for the
          // same reason the swipes use one: it observes the pointer without
          // entering the arena, so pinch-to-zoom still belongs to the viewer
          // while a single finger draws.
          if (_penMode)
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: _onInkDown,
                onPointerMove: _onInkMove,
                onPointerUp: _onInkUp,
                onPointerCancel: (_) => _livePoints.value = const [],
                child: RepaintBoundary(
                  child: CustomPaint(
                    // The stroke being made right now, drawn in view
                    // coordinates: it repaints from the notifier without
                    // rebuilding the reader, and only becomes a stored,
                    // page-anchored mark when the pen lifts.
                    painter: _LiveStrokePainter(
                      points: _livePoints,
                      color: Color(_inkColor),
                      width: _liveStrokeWidth,
                    ),
                  ),
                ),
              ),
            ),
          // What is selected, and the ways to change it a drag cannot express.
          // Above the tool bar, because it is about the mark rather than about
          // the pen.
          if (_penMode && _ink.selected != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 74,
              child: Center(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: InkSelectionBar(
                    isText: _ink.selected!.kind == InkTargetKind.text,
                    onSmaller: () => _changeSelectedText((text) =>
                        text.copyWith(
                            size: (text.size / inkTextSizeStep)
                                .clamp(minInkTextSize, maxInkTextSize)
                                .toDouble())),
                    onBigger: () => _changeSelectedText((text) => text.copyWith(
                        size: (text.size * inkTextSizeStep)
                            .clamp(minInkTextSize, maxInkTextSize)
                            .toDouble())),
                    onTurnLeft: () => _changeSelectedText((text) =>
                        text.copyWith(rotation: text.rotation - inkRotationStep)),
                    onTurnRight: () => _changeSelectedText((text) =>
                        text.copyWith(rotation: text.rotation + inkRotationStep)),
                    onEdit: _editSelectedText,
                    onDelete: _deleteSelected,
                  ),
                ),
              ),
            ),
          if (_penMode)
            Positioned(
              left: 0,
              right: 0,
              bottom: 16,
              child: Center(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: InkToolbar(
                    tool: _tool,
                    color: _inkColor,
                    width: _inkWidth,
                    canUndo: _undoPage != null,
                    onTool: (tool) => setState(() {
                      _tool = tool;
                      // A selection belongs to the select tool; leaving it with
                      // a box still drawn round something is a lie about what
                      // the next drag will do.
                      if (tool != InkTool.select) {
                        _ink.selected = null;
                        _ink.selectedPage = null;
                      }
                    }),
                    onColor: (color) => setState(() => _inkColor = color),
                    onWidth: (width) => setState(() => _inkWidth = width),
                    onUndo: _undoInk,
                    onDone: () => _setPenMode(false),
                  ),
                ),
              ),
            ),
          // What the toolbar would have said, now that the toolbar is gone:
          // where you are, how far through, how long is left. Reading mode
          // only — with the chrome up, the counter above says it already.
          if (_chromeHidden && _page != null && _pageCount != null)
            Positioned(
              left: 16,
              bottom: 12,
              child: IgnorePointer(
                child: Text(
                  readingModeStatus(
                    l10n,
                    page: _spreads.placeOf(_page!),
                    span: _span,
                    count: _pageCount!,
                    pagesPerMinute: _pace,
                  ),
                  style: TextStyle(
                    fontSize: 11,
                    color: readerTheme.foreground.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ),
          // The speed control, shown only while the page is moving by itself —
          // and shown in reading mode too, because that is where it is used:
          // the chrome is gone and this is the one thing you still need.
          if (_autoScrolling)
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: Center(
                child: AutoScrollBar(
                  speed: _autoSpeed,
                  unit: AutoScrollUnit.pages,
                  min: minAutoScrollPagesPerMinute,
                  max: maxAutoScrollPagesPerMinute,
                  onSpeed: _setAutoSpeed,
                  onStop: _stopAutoScroll,
                ),
              ),
            ),
          // Until the document reports in there is nothing to look at but the
          // background, and a blank page is indistinguishable from a broken
          // one. Say which it is.
          if (_page == null)
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !_slowToOpen,
                child: ColoredBox(
                  color: readerTheme.background,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!_slowToOpen) ...[
                          const CircularProgressIndicator(),
                          const SizedBox(height: 16),
                          Text(l10n.readerOpening,
                              style: TextStyle(color: readerTheme.foreground)),
                        ] else ...[
                          Icon(Icons.hourglass_disabled,
                              size: 40, color: readerTheme.foreground),
                          const SizedBox(height: 12),
                          Text(
                            l10n.readerSlowToOpen,
                            style: TextStyle(color: readerTheme.foreground),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: _retryOpen,
                            icon: const Icon(Icons.refresh),
                            label: Text(l10n.readerTryAgain),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          // The same edge controls as the EPUB reader, so the two readers turn
          // the same way — but only where turning is the way you move. In
          // scrolling mode they would be a second, worse scrollbar, and the
          // right-hand one sat on top of the real one and ate its drags.
          if (_mode == PdfPageMode.paged) ...[
            ReaderEdgeTurn(
              width: strip,
              alignment: Alignment.centerLeft,
              icon: Icons.chevron_left,
              tooltip: l10n.readerBackPage,
              colour: readerTheme.foreground,
              onTap: () => _step(-1),
            ),
            ReaderEdgeTurn(
              width: strip,
              alignment: Alignment.centerRight,
              icon: Icons.chevron_right,
              tooltip: l10n.readerForwardPage,
              colour: readerTheme.foreground,
              onTap: () => _step(1),
            ),
          ],
        ]);
      }),
    );
  }

  /// Opens the in-book search, if the document is loaded enough to have one —
  /// or, if it is already open, puts the caret back in it with the old query
  /// selected.
  void _openSearch() {
    if (_searcher == null) return;
    if (!_searching) {
      // Reading mode hides the bar the box lives in; asking to search is asking
      // to see it.
      if (_chromeHidden) _setReadingMode(false);
      setState(() => _searching = true);
    }
    // After the frame, because on the first press the field does not exist yet.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searching) {
        focusSearchField(_searchFocus, _searchController);
      }
    });
  }

  void _onSearchTextChanged(String text) {
    final query = text.trim();
    if (query.isEmpty) {
      // Clearing the box clears the search, at once.
      _searchDebounce.cancel();
      _searchedFor = '';
      _searcher?.resetTextSearch();
      return;
    }
    if (query == _searchedFor) {
      _searchDebounce.cancel(); // typed back to what is already showing
      return;
    }
    _searchDebounce.run(() => _startSearch(query));
  }

  /// Hands the query to pdfrx right away (its own half-second delay is turned
  /// off: the debounce above has already waited).
  void _startSearch(String query) {
    if (!mounted || !_searching) return;
    _searchedFor = query;
    _searcher?.startTextSearch(query, searchImmediately: true);
  }

  /// Enter goes to the next match, Shift+Enter to the previous one. Enter on a
  /// query that has not been searched yet (typed and submitted inside the
  /// debounce) searches it now.
  void _onSearchSubmitted(String text) {
    final query = text.trim();
    if (query.isEmpty) return;
    if (query != _searchedFor) {
      _searchDebounce.cancel();
      _startSearch(query);
      return;
    }
    final searcher = _searcher;
    if (searcher == null || !searcher.hasMatches) return;
    if (HardwareKeyboard.instance.isShiftPressed) {
      searcher.goToPrevMatch();
    } else {
      searcher.goToNextMatch();
    }
  }

  void _closeSearch() {
    if (!_searching) return;
    _searchDebounce.cancel();
    _searchedFor = '';
    _searcher?.resetTextSearch();
    _searchController.clear();
    setState(() => _searching = false);
    // Hand focus back to the page: with it left on the departed field the
    // arrow keys and Page Up/Down stay disabled (see `ReaderHotkeys`), which
    // looks like the reader having stopped listening.
    _searchFocus.unfocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _controller.isReady) {
        _controller.focusNode?.requestFocus();
      }
    });
  }
}

/// pdfrx's searcher, asking the reader to turn to a match before it is shown.
class _Searcher extends PdfTextSearcher {
  _Searcher(super.controller, {required this.onMatch});

  final Future<void> Function(PdfPageTextRange match) onMatch;

  @override
  Future<void> goToMatch(PdfPageTextRange match) async {
    await onMatch(match);
    await super.goToMatch(match);
  }
}

/// The stroke under the pen right now.
///
/// Separate from [InkPainter], which draws what is *stored* on the page: this
/// one lives in view coordinates and repaints on every pointer move, which is
/// cheap precisely because it knows nothing about pages, matrices or the
/// database. The moment the pen lifts, the stroke moves to the other painter
/// and this one goes empty.
class _LiveStrokePainter extends CustomPainter {
  _LiveStrokePainter({
    required this.points,
    required this.color,
    required this.width,
  }) : super(repaint: points);

  /// Repainted from this directly, which is what keeps a moving pen off the
  /// widget tree.
  final ValueListenable<List<Offset>> points;
  final Color color;

  /// Asked for with every point: which of two pages the pen is on, and so how
  /// wide its line will be, is only known once it is down.
  final double Function() width;

  @override
  void paint(Canvas canvas, Size size) {
    final points = this.points.value;
    if (points.isEmpty) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = width().clamp(0.5, 64.0)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;
    if (points.length == 1) {
      canvas.drawCircle(
          points.first, paint.strokeWidth / 2, Paint()..color = color);
      return;
    }
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final point in points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_LiveStrokePainter old) =>
      old.points != points || old.color != color || old.width != width;
}

/// A mark being dragged: what it is, where the finger started, and the mark as
/// it was before the drag began.
///
/// The original is kept because every frame computes the new position from the
/// *start* of the gesture rather than from the last frame. Accumulating deltas
/// is how a dragged thing slowly drifts out from under the finger.
class _InkDrag {
  const _InkDrag({
    required this.target,
    required this.from,
    required this.matrix,
    this.stroke,
    this.text,
    this.handle = false,
  });

  final InkTarget target;

  /// Where the finger went down, page-relative.
  final Offset from;

  /// The view transform when it went down. Every frame of the drag converts
  /// through this one, so a two-finger zoom part-way through moves the page
  /// without moving the mark out from under the finger.
  final Matrix4 matrix;

  final InkStroke? stroke;
  final InkText? text;

  /// True when the drag started on the corner handle, which turns and resizes
  /// instead of moving.
  final bool handle;
}

/// The PDF as read aloud sees it: one section per page, from its text layer.
/// A page without one (a scan) has no chunks, and is passed over.
class _PdfSpeech implements TtsSource {
  _PdfSpeech(this._state);

  final _ReaderPageState _state;

  @override
  int get sectionCount => _state._controller.isReady ? _state._controller.pageCount : 0;

  @override
  Future<List<TtsChunk>> chunksOf(int section) async {
    final text = await _state._controller.useDocument((document) async {
          // pdfrx loads pages progressively, and an unloaded page reads as
          // empty text, so wait for it before reading it.
          final loaded = await document.pages[section]
              .waitForLoaded(timeout: const Duration(seconds: 5));
          if (loaded == null) return '';
          return (await loaded.loadStructuredText()).fullText;
        }) ??
        '';
    return speechChunks(speakablePdfText(text));
  }

  @override
  void onSpeaking(int section, int index, TtsChunk chunk) {
    final state = _state;
    if (!state.mounted || !state._controller.isReady) return;
    state._sitting.active();
    // Only when the voice has moved on to another page: the sentence itself is
    // not located on the page, so within one the view is left alone.
    final page = section + 1;
    if (state._page == page) return;
    final span = state._span;
    if (page >= span.first && page <= span.last) {
      // On to the page beside it, which is in view already.
      state._controller.setCurrentPageNumber(page);
    } else {
      state._goToPage(page);
    }
  }

  @override
  void onSectionSkipped(int section) {
    final state = _state;
    if (!state.mounted) return;
    ScaffoldMessenger.of(state.context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text(L10n.of(state.context).ttsPageSkipped(section + 1)),
        duration: const Duration(seconds: 2),
      ));
  }

  @override
  void onFinished() {
    final state = _state;
    if (!state.mounted) return;
    ScaffoldMessenger.of(state.context)
        .showSnackBar(SnackBar(content: Text(L10n.of(state.context).ttsFinished)));
  }

  @override
  void onError(String message) {
    final state = _state;
    if (!state.mounted) return;
    ScaffoldMessenger.of(state.context).showSnackBar(
        SnackBar(content: Text(L10n.of(state.context).ttsFailed(message))));
  }
}
