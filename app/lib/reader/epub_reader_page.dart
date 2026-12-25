import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart'
    show HitTestResult, PointerDeviceKind, kLongPressTimeout, kTouchSlop;
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, SelectedContent;
import 'package:flutter/scheduler.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../data/database.dart';
import 'reader_system_ui.dart';
import '../data/library_repository.dart';
import '../shortcuts.dart';
import '../snack_bars.dart';
import '../stats/reading_sitting.dart';
import 'ai/ai_settings.dart';
import 'ai/ask_ai_sheet.dart';
import 'auto_scroll.dart';
import 'dictionary/dictionary_sheet.dart';
import 'dictionary/wordnet.dart';
import 'auto_scroll_bar.dart';
import 'annotations/annotation_locator.dart';
import 'annotations/annotations_panel.dart';
import 'annotations/epub_highlight_html.dart';
import 'annotations/highlight_palette.dart';
import 'night_mode.dart';
import 'edge_turn.dart';
import 'chapter_markup.dart';
import 'epub_book.dart';
import 'epub_pagination.dart';
import 'paged_chapter.dart';
import 'reader_gestures.dart';
import 'epub_search.dart';
import 'epub_selection.dart';
import 'reader_hotkeys.dart';
import 'reader_search_field.dart';
import 'page_metric.dart';
import 'reader_actions.dart';
import 'reader_settings.dart';
import 'volume_keys.dart';
import 'translate/translate_sheet.dart';
import 'tts/read_aloud.dart';
import 'tts/read_aloud_widgets.dart';
import 'tts/tts_controller.dart';
import 'tts/tts_engine.dart';
import 'tts/tts_text.dart';
import 'reader_settings_sheet.dart';
import '../l10n/gen/app_localizations.dart';
import '../l10n/labels.dart';

/// Where in a book a saved position points: a chapter and how far down it.
///
/// The saved form is one *global* fraction across the whole book plus the 1-based
/// chapter in `lastReadPage`. Converting between the two is the whole of plan 4
/// §E15 (in-chapter scroll restore) and easy to get subtly wrong, so it lives
/// here as two pure functions rather than inline in a post-frame callback.
({int chapter, double fraction}) epubPositionFrom({
  required double? progress,
  required int? lastReadPage,
  required int chapterCount,
}) {
  if (chapterCount <= 0) return (chapter: 0, fraction: 0);
  final chapter = ((lastReadPage ?? 1) - 1).clamp(0, chapterCount - 1);
  final global = (progress ?? 0) * chapterCount;
  // The chapter index is authoritative (it was saved explicitly); the fraction
  // is whatever is left over inside it.
  final within = (global - chapter).clamp(0.0, 1.0);
  return (chapter: chapter, fraction: within.toDouble());
}

/// The inverse: the global fraction to store for a position inside a chapter.
double epubGlobalProgress({
  required int chapter,
  required int chapterCount,
  required double fraction,
}) {
  if (chapterCount <= 0) return 0;
  return ((chapter + fraction.clamp(0, 1)) / chapterCount).clamp(0, 1).toDouble();
}

/// The integrated EPUB reader: one chapter at a time, with previous/next
/// controls and a chapter list. The current chapter is persisted like a PDF
/// page, so "Resume reading" works the same for both formats.
class EpubReaderPage extends StatefulWidget {
  const EpubReaderPage({
    super.key,
    required this.book,
    required this.file,
    this.bookFile,
    required this.repository,
    this.openAt,
    this.ttsEngine,
  });

  /// The book to read, carrying the place to open at (`lastReadPage` and
  /// `readingProgress`): for a book with several files, [file]'s own place.
  final Book book;
  final File file;

  /// The library row behind [file] — see [ReaderPage.bookFile].
  final BookFile? bookFile;

  final LibraryRepository repository;

  /// Open at this highlight, note or bookmark instead of where you left off.
  /// As with [ReaderPage.initialPage], the saved place is left alone until the
  /// reader moves on from there.
  final AnnotationLocator? openAt;

  /// The voice that reads aloud; the platform's own unless a test names one.
  final TtsEngine? ttsEngine;

  @override
  State<EpubReaderPage> createState() => _EpubReaderPageState();
}

class _EpubReaderPageState extends State<EpubReaderPage>
    with SingleTickerProviderStateMixin {
  late final Future<EpubBook> _epub =
      EpubBook.openCached(widget.book.id, widget.file);
  final _scroll = ScrollController();
  int _chapter = 0; // set from the saved position once the book loads
  int _count = 0;
  bool _restored = false;

  /// Looking at [EpubReaderPage.openAt]: nothing is saved while this holds.
  late bool _looking = widget.openAt != null;

  /// Where the scroll view landed for that look, to tell a real move from it.
  double? _lookedAt;
  Timer? _saveDebounce;

  /// The longest a moved position waits to be saved. The debounce alone never
  /// ends while the page scrolls by itself, so a chapter read on auto-scroll
  /// was not saved at all.
  Timer? _saveOverdue;
  static const _saveAtLeastEvery = Duration(seconds: 3);

  /// Paged mode (roadmap v1.4.0): where in the chapter the page is, and the
  /// chapter cut into pages, once it has been laid out. The anchor is the
  /// position; the page number is derived from it against [_pages], so a
  /// re-pagination (text size, window size) keeps the place.
  PageAnchor _anchor = const AtScrollFraction(0);
  ChapterPages? _pages;

  /// When the current chapter last had no finished pagination — set when it is
  /// opened and whenever a pagination arrives ready. A chapter that is still
  /// not ready [_layoutPatience] later is not going to be: page turns then
  /// move between chapters rather than wait for it, so no chapter, whatever is
  /// in it, can trap the reader.
  DateTime _notReadySince = DateTime.now();
  static const _layoutPatience = Duration(seconds: 4);
  bool get _layoutStuck =>
      DateTime.now().difference(_notReadySince) > _layoutPatience;

  /// The place in the chapter's text last jumped to, while the reader has not
  /// moved from it: looked up again after each new layout (a picture that
  /// finished loading, a new text size), so the words stay on the page.
  int? _heldText;

  /// The layout last built, to notice the preference changing under us.
  EpubLayout? _layout;

  bool get _paged => _settings?.epubLayout == EpubLayout.paged;

  /// Where a pointer went down, for telling a tap from a swipe from a
  /// selection — see [_onPointerDown].
  ({Offset at, Duration time, PointerDeviceKind kind})? _pointerStart;

  /// So a swipe can drop the selection its drag made on the way.
  final _selectionArea = GlobalKey<SelectionAreaState>();

  AnnotationStore get _annotations => widget.repository.annotations;

  /// Read aloud (roadmap v1.4.3). Created with the page so that closing it
  /// silences it.
  late final ReadAloud _readAloud = ReadAloud(
    source: _EpubSpeech(this),
    engine: widget.ttsEngine,
    useDeviceAudio: widget.ttsEngine == null,
  );
  bool _speaking = false;

  void _onSpeechChanged() {
    final speaking = _readAloud.controller.active;
    if (speaking != _speaking && mounted) setState(() => _speaking = speaking);
  }

  /// Records this sitting (plan 5 #19). Pages are chapters here, which is the
  /// honest unit for an EPUB — the stats say "pages" because that is what the
  /// reader turns.
  late final ReadingSitting _sitting =
      ReadingSitting(widget.repository.db, widget.book.id);

  /// Appearance settings (plan 5 #23). Loaded here rather than passed in, so a
  /// reader opened from anywhere gets them without every call site threading
  /// them through.
  ReaderSettings? _settings;

  /// Whether the chrome is currently hidden; seeded from the preference so a tap
  /// can reveal it temporarily without changing the setting.
  bool _chromeHidden = false;

  /// Enters or leaves reading mode: the chrome gone, and the screen kept awake.
  ///
  /// The same thing the PDF reader does, and for the same reason — reading is
  /// the one thing you do with a phone without touching it, so a screen that
  /// dims halfway down a chapter is why people tap at nothing.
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

  /// The self-scroller. Lines a minute here rather than pages: an EPUB has no
  /// pages, and a line is a thing the settings know the exact height of —
  /// `fontSize × lineHeight`. See `auto_scroll.dart`.
  Ticker? _autoTicker;
  Duration _autoLastTick = Duration.zero;
  bool _autoHeld = false;
  int _autoStuckFrames = 0;

  /// Paged mode turns pages on a timer instead of scrolling: [_autoPageTimer]
  /// fires once per page and is set again after each turn.
  Timer? _autoPageTimer;

  bool get _autoScrolling =>
      (_autoTicker?.isActive ?? false) || (_autoPageTimer?.isActive ?? false);

  /// Seconds a page stays up in paged mode.
  double get _autoPageSecs => clampAutoScrollSpeed(
        _settings?.autoPageSeconds ?? defaultAutoPageSeconds,
        min: minAutoPageSeconds,
        max: maxAutoPageSeconds,
      );

  double get _autoSpeed => clampAutoScrollSpeed(
        _settings?.autoScrollLinesPerMinute ?? defaultAutoScrollLinesPerMinute,
        min: minAutoScrollLinesPerMinute,
        max: maxAutoScrollLinesPerMinute,
      );

  /// One line of body text as it is drawn right now.
  double get _lineHeightOnScreen {
    final settings = _settings;
    if (settings == null) return 0;
    return settings.fontSize * settings.lineHeight;
  }

  void _toggleAutoScroll() {
    if (_autoScrolling) {
      _stopAutoScroll();
    } else {
      _startAutoScroll();
    }
  }

  void _startAutoScroll() {
    if (_paged) {
      _autoHeld = false;
      _scheduleAutoPage();
      setState(() {});
      return;
    }
    if (!_scroll.hasClients) return;
    _autoHeld = false;
    _autoStuckFrames = 0;
    _autoLastTick = Duration.zero;
    _autoTicker ??= createTicker(_onAutoTick);
    _autoTicker!.start();
    setState(() {});
  }

  void _scheduleAutoPage() {
    _autoPageTimer?.cancel();
    _autoPageTimer = Timer(
      Duration(milliseconds: (_autoPageSecs * 1000).round()),
      _onAutoPage,
    );
  }

  /// One timed page turn. Rolls into the next chapter at the end of this one,
  /// as scrolled mode does, and stops when the book runs out.
  void _onAutoPage() {
    if (!mounted || !_paged) return;
    final pages = _pages;
    final step = autoPageStep(
      held: _autoHeld,
      ready: pages != null && pages.ready,
      onLastPage: pages != null && pages.pageFor(_anchor) >= pages.count - 1,
      lastChapter: _chapter >= _count - 1,
    );
    if (step == AutoPageStep.stop) {
      _stopAutoScroll();
      return;
    }
    if (step == AutoPageStep.turn) _pageForward(_count);
    _scheduleAutoPage();
  }

  void _stopAutoScroll() {
    _autoPageTimer?.cancel();
    _autoPageTimer = null;
    _autoTicker?.stop();
    if (mounted) setState(() {});
  }

  void _onAutoTick(Duration elapsed) {
    final seconds = (elapsed - _autoLastTick).inMicroseconds /
        Duration.microsecondsPerSecond;
    _autoLastTick = elapsed;
    // A long gap means the app was away; skip it rather than lurching.
    if (_autoHeld || seconds <= 0 || seconds > 0.5 || !_scroll.hasClients) {
      return;
    }
    final speed = autoScrollPixelsPerSecond(
      unitsPerMinute: _autoSpeed,
      unitHeightPixels: _lineHeightOnScreen,
    );
    if (speed <= 0) return;
    final position = _scroll.position;
    final before = position.pixels;
    final target =
        (before + speed * seconds).clamp(0.0, position.maxScrollExtent);
    _scroll.jumpTo(target);
    // Judged against what this tick asked for, not a fixed pixel amount — see
    // autoScrollFrameStuck. At the slowest speed a tick can legitimately move
    // under a twentieth of a pixel, which a fixed threshold mistook for the
    // bottom of the chapter.
    if (autoScrollFrameStuck(attempted: speed * seconds, actual: (target - before).abs())) {
      // The bottom of the chapter. Roll into the next one rather than stopping
      // dead at every chapter break — the same reasoning as [_pageForward].
      if (++_autoStuckFrames >= autoScrollStuckFrames) {
        if (_chapter < _count - 1) {
          _autoStuckFrames = 0;
          _goTo(_chapter + 1, _count);
        } else {
          _stopAutoScroll();
        }
      }
    } else {
      _autoStuckFrames = 0;
    }
  }

  Future<void> _setAutoSpeed(double linesPerMinute) async {
    final settings = _settings;
    if (settings == null) return;
    if (_paged) {
      // In paged mode the value is seconds a page.
      await settings.setAutoPageSeconds(roundAutoScrollSpeed(
        clampAutoScrollSpeed(
          linesPerMinute,
          min: minAutoPageSeconds,
          max: maxAutoPageSeconds,
        ),
      ));
      if (_autoScrolling) _scheduleAutoPage();
      return;
    }
    await settings.setAutoScrollLinesPerMinute(roundAutoScrollSpeed(
      clampAutoScrollSpeed(
        linesPerMinute,
        min: minAutoScrollLinesPerMinute,
        max: maxAutoScrollLinesPerMinute,
      ),
    ));
  }

  /// Reports the live text selection inside the chapter (plan 5 #22). The range
  /// it gives is in characters of the *rendered* chapter, which are not the
  /// characters of its plain text — see [_locateSelection].
  final _selectionNotifier = SelectionListenerNotifier();
  ({int start, int end})? _selectionRange;

  /// The words last selected, as the page has them. Only current while there is
  /// a [_selectionRange]; read through [_selectedWords].
  String _lastSelectedWords = '';

  /// What the toolbar was last built for — see [_onSelectionMoved].
  ({bool any, String? word}) _toolbarSelection = (any: false, word: null);

  /// Whether this chapter is bookmarked, so the action toggles instead of
  /// stacking. One bookmark per chapter: any finer and a long chapter collects
  /// noise, and the locator's scroll fraction still returns you to the spot.
  String? _bookmarkOnChapter;

  /// This book's annotations, so the chapter markup can carry its highlights.
  /// Always replaced, never changed in place: [ChapterMarkup] keys on it.
  List<Annotation> _bookAnnotations = const [];

  /// The chapter as the `HtmlWidget` shows it, remade only when its inputs
  /// change rather than on every rebuild (performance round #9).
  final _markup = ChapterMarkup();
  StreamSubscription<List<Annotation>>? _annotationsSub;

  /// The parsed book, once the future has resolved — so the shortcuts, which
  /// live outside the FutureBuilder, can reach the text they search.
  EpubBook? _loaded;

  /// In-book search. Unlike the PDF side there is no package to hand this to,
  /// so [searchEpub] does it over the chapters' plain text.
  bool _searching = false;
  final _searchController = TextEditingController();

  /// Owned here so Ctrl+F can focus the box explicitly: `autofocus` does
  /// nothing once something else in the scope has focus, which is the case as
  /// soon as the page has been clicked.
  final _searchFocus = FocusNode();
  List<EpubSearchHit> _hits = const [];
  bool _hitsTruncated = false;
  int _hitIndex = 0;

  /// The volume keys as page turns, when the setting is on (Android).
  late final VolumeKeys _volumeKeys = VolumeKeys(
    isActive: () => mounted && (ModalRoute.of(context)?.isCurrent ?? true),
    onStep: (delta) => delta > 0 ? _pageForward(_count) : _pageBack(_count),
  );

  /// Ctrl+F / Ctrl+G, which have to work before the page is clicked.
  late final ReaderHotkeys _hotkeys = ReaderHotkeys(
    isActive: () => mounted && (ModalRoute.of(context)?.isCurrent ?? true),
    onFind: _openSearch,
    onGoTo: _promptChapterJump,
    onEscape: () {
      if (!_searching) return false;
      _closeSearch();
      return true;
    },
    isPaged: () => _paged,
    onPageStep: (delta) =>
        delta > 0 ? _pageForward(_count) : _pageBack(_count),
    onNudge: _nudge,
    spaceTurnsPages: true,
    onReadAloud: _toggleReadAloud,
  );

  @override
  void initState() {
    super.initState();
    ReaderSystemUi.enter();
    _hotkeys.attach();
    _readAloud.addListener(_onSpeechChanged);
    _readAloud.init();
    _annotationsSub =
        _annotations.watchForBook(widget.book.id).listen((annotations) {
      if (mounted) setState(() => _bookAnnotations = annotations);
    });
    _scroll.addListener(_onScroll);
    _selectionNotifier.addListener(_onSelectionChanged);
    ReaderSettings.load(dataDir: widget.repository.dataDir).then((settings) {
      if (!mounted) return;
      final unusable = settings.unusableFont;
      if (unusable != null) {
        ScaffoldMessenger.of(context).showSnackBar(appSnackBar(
          content: Text(L10n.of(context).readerFontsUnusable(unusable)),
        ));
      }
      setState(() {
        _settings = settings;
        _layout = settings.epubLayout;
        _chromeHidden = settings.immersive;
      });
      settings.addListener(_onSettingsChanged);
      _volumeKeys.sync(settings.volumeKeysTurnPages);
    });
    _sitting.open(page: widget.book.lastReadPage ?? 1);
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    _volumeKeys.sync(_settings?.volumeKeysTurnPages ?? false);
    final layout = _settings?.epubLayout;
    if (layout != _layout) _switchLayout(layout);
    setState(() {});
  }

  /// Keeps the place across a switch between scrolled and paged: both speak
  /// the same scroll fraction, which is also what is saved.
  void _switchLayout(EpubLayout? layout) {
    _layout = layout;
    _heldText = null;
    if (layout == EpubLayout.paged) {
      if (_autoScrolling) _stopAutoScroll();
      if (_scroll.hasClients) _anchor = AtScrollFraction(_scrollFraction);
      _pages = null;
    } else {
      if (_autoScrolling) _stopAutoScroll();
      final fraction = _pagedFraction;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        _scroll.jumpTo(fraction * _scroll.position.maxScrollExtent);
      });
    }
  }

  /// The paged position as a scroll fraction — what gets saved.
  double get _pagedFraction {
    final pages = _pages;
    if (pages != null && pages.ready) {
      return pages.scrollFractionOf(pages.pageFor(_anchor));
    }
    return switch (_anchor) {
      AtScrollFraction(:final fraction) => fraction,
      // Not laid out yet, so no better answer than the proportion itself.
      AtContentFraction(:final fraction) => fraction,
    };
  }

  /// Where in the chapter the reader is, whichever way it is showing it.
  double get _positionFraction => _paged ? _pagedFraction : _scrollFraction;

  int get _pageInChapter => _pages?.pageFor(_anchor) ?? 0;

  void _onPaginated(ChapterPages pages) {
    if (!mounted) return;
    if (pages.ready) _notReadySince = DateTime.now();
    setState(() => _pages = pages);
    _showHeldText();
  }

  /// One chapter's text, kept because taking it from the markup is work and
  /// read aloud asks for it at every sentence.
  ({EpubChapter chapter, String text})? _plain;
  String _plainOf(EpubChapter chapter) {
    final last = _plain;
    if (last != null && identical(last.chapter, chapter)) return last.text;
    final text = chapter.plainText;
    _plain = (chapter: chapter, text: text);
    return text;
  }

  /// The chapter as laid out, in either layout.
  RenderBox? get _column {
    final box = _selectionArea.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize ? box : null;
  }

  /// How far down the laid-out chapter the character at [offset] is.
  double? _textTop(int offset) {
    final column = _column;
    final epub = _loaded;
    if (column == null || epub == null) return null;
    return textTop(column, _plainOf(epub.chapters[_chapter]), offset);
  }

  /// Scrolled mode: where the chapter starts in the scroll view.
  double? get _columnStart {
    final column = _column;
    if (column == null) return null;
    return RenderAbstractViewport.maybeOf(column)
        ?.getOffsetToReveal(column, 0)
        .offset;
  }

  /// Shows the text at [offset] of the current chapter's plain text: a search
  /// match, a highlight, a link's target.
  ///
  /// [fallback], the offset's share of the text, is where to be until the
  /// chapter is laid out, and if the words can't be found in it.
  void _jumpToText(int offset, {required double fallback}) {
    if (_paged) {
      _jumpInChapter(fallback);
      _heldText = offset;
      // At once in the chapter already showing; [_onPaginated] otherwise.
      _showHeldText();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(_scrollTargetOf(offset, fallback: fallback));
    });
  }

  /// How far to scroll for the text at [offset] to stand a little below the
  /// top, or [fallback] of the way when it can't be found.
  double _scrollTargetOf(int offset, {required double fallback}) {
    final position = _scroll.position;
    final top = _textTop(offset);
    final start = _columnStart;
    final target = top == null || start == null
        ? fallback.clamp(0.0, 1.0) * position.maxScrollExtent
        : start + top - position.viewportDimension * 0.25;
    return target.clamp(0.0, position.maxScrollExtent);
  }

  /// Turns to the page [_heldText] is on, once there are pages to turn to.
  void _showHeldText() {
    final held = _heldText;
    final pages = _pages;
    if (held == null || !_paged || pages == null || !pages.ready) return;
    final top = _textTop(held);
    if (top == null) return;
    final anchor = AtContentFraction(top / pages.contentHeight);
    if (anchor == _anchor) return;
    setState(() => _anchor = anchor);
    _savePositionSoon();
  }

  /// A few lines' worth of scrolling — the arrow keys in scrolled mode.
  void _nudge(int delta) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final step = (_lineHeightOnScreen > 0 ? _lineHeightOnScreen : 24) * 3;
    _scroll.jumpTo(
        (position.pixels + delta * step).clamp(0.0, position.maxScrollExtent));
  }

  /// Paged mode's taps and swipes, read from raw pointer events.
  ///
  /// **Why not a GestureDetector.** The chapter is selectable, and its
  /// selection recogniser sits deeper in the tree, so it wins every tap and —
  /// on touch — every horizontal drag (dragging sideways selects text). A
  /// [Listener] sees the pointer whatever wins. Nothing is turned if something
  /// was already selected when the pointer went down: that tap is dismissing
  /// the selection, and that drag is moving its handle.
  void _onPointerDown(PointerDownEvent event) {
    _autoHeld = _autoScrolling;
    final selected = _selectionRange;
    // A caret (an empty selection, which a tap on text leaves) is not a
    // selection anyone is working on.
    _pointerStart = selected == null || selected.end <= selected.start
        ? (at: event.localPosition, time: event.timeStamp, kind: event.kind)
        : null;
  }

  void _onPointerUp(PointerUpEvent event, double width) {
    _autoHeld = false;
    final start = _pointerStart;
    _pointerStart = null;
    if (start == null || !_paged) return;
    final delta = event.localPosition - start.at;
    final elapsed = event.timeStamp - start.time;
    if (delta.distance < kTouchSlop && elapsed < kLongPressTimeout) {
      // A link in a side third is followed by the book's own tap handling;
      // turning the page as well would leave you on the wrong one.
      if (_tapIsOnLink(event)) return;
      _onPagedTap(start.at.dx, width);
      return;
    }
    // A mouse drag is a selection, never a swipe.
    if (start.kind == PointerDeviceKind.mouse) return;
    final turn = swipeTurn(
      delta: delta,
      elapsed: elapsed,
      paged: true,
      atRestingZoom: true,
    );
    if (turn == null) return;
    // The drag selected text on its way across; that was not what it meant.
    _selectionArea.currentState?.selectableRegion.clearSelection();
    turn == SwipeTurn.forward ? _pageForward(_count) : _pageBack(_count);
  }

  bool _tapIsOnLink(PointerEvent event) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, event.position, event.viewId);
    return hitTestHitsLink(result, event.position);
  }

  /// Paged mode's taps: the left third goes back, the right third forward, and
  /// the middle does what a tap does in scrolled mode.
  void _onPagedTap(double x, double width) {
    if (x < width / 3) {
      _pageBack(_count);
    } else if (x > width * 2 / 3) {
      _pageForward(_count);
    } else if (_settings?.immersive == true) {
      _setReadingMode(!_chromeHidden);
    }
  }

  /// Saves a move the timers have not got to yet. Here and not in [dispose]:
  /// by then the scroll view is gone, and its position with it.
  @override
  void deactivate() {
    if (_saveOverdue?.isActive ?? false) _savePosition();
    super.deactivate();
  }

  @override
  void dispose() {
    ReaderSystemUi.leave();
    _autoTicker?.dispose();
    _autoPageTimer?.cancel();
    // The wakelock belongs to this page, not to the app.
    unawaited(WakelockPlus.disable().catchError((_) {}));
    _hotkeys.detach();
    _volumeKeys.dispose();
    _readAloud.removeListener(_onSpeechChanged);
    _readAloud.dispose();
    _annotationsSub?.cancel();
    _cancelSave();
    _scroll.removeListener(_onScroll);
    _selectionNotifier.removeListener(_onSelectionChanged);
    _selectionNotifier.dispose();
    _settings?.removeListener(_onSettingsChanged);
    _searchController.dispose();
    _searchFocus.dispose();
    _sitting.close(page: _chapter + 1);
    _scroll.dispose();
    super.dispose();
  }

  void _onSelectionChanged() {
    if (!_selectionNotifier.registered) return;
    final range = _selectionNotifier.selection.range;
    // Dragged backwards, it ends before it starts.
    _selectionRange = range == null
        ? null
        : (
            start: math.min(range.startOffset, range.endOffset),
            end: math.max(range.startOffset, range.endOffset),
          );
    _onSelectionMoved();
  }

  void _onSelectedContent(SelectedContent? content) {
    _lastSelectedWords = content?.plainText ?? '';
    _onSelectionMoved();
  }

  void _onSelectionMoved() {
    // Rebuild only when something the toolbar shows changes; this fires
    // continuously while dragging. Two things do: whether there is a selection
    // at all, and which single word it is, if it is one — what the dictionary
    // button offers to look up.
    final now = (any: _selectionRange != null, word: _selectedWord);
    final before = _toolbarSelection;
    if (now == before || !mounted) return;
    _toolbarSelection = now;
    // Selecting text is asking for the toolbar — highlight, note, look up,
    // translate all live there. Only on the edge where a selection appears.
    if (!before.any && now.any && _chromeHidden &&
        // Not mid-swipe: a sideways drag selects on its way across.
        _pointerStart == null) {
      _setReadingMode(false);
    }
    setState(() {});
  }

  /// The words selected right now, as the page has them: paragraphs run into
  /// one another. Empty when nothing is.
  String get _selectedWords =>
      _selectionRange == null ? '' : _lastSelectedWords.trim();

  /// The selection, if it is one word — see [singleWord].
  String? get _selectedWord => singleWord(_selectedWords);

  /// The selection in the chapter's plain text: the words selected, and where
  /// they are. Null when there are none.
  ///
  /// The words are what counts. They are looked for in the text, and the place
  /// they were selected at only says which occurrence was meant; an offset on
  /// the page is not one in the text (see `epub_selection.dart`).
  LocatedText? _locateSelection(EpubBook epub) {
    final range = _selectionRange;
    final words = _selectedWords;
    if (range == null || words.isEmpty) return null;
    final plain = epub.chapters[_chapter].plainText;
    final page = _selectionArea.currentContext?.findRenderObject();
    final before = page == null ? '' : selectableText(page);
    final found = locateSelection(
      plain: plain,
      selected: words,
      lettersBefore:
          lettersIn(before.substring(0, math.min(range.start, before.length))),
    );
    if (found != null) return found;
    final start = range.start.clamp(0, plain.length);
    return (
      start: start,
      end: (start + words.length).clamp(start, plain.length),
      quote: words,
    );
  }

  /// The marker currently in hand. A setting, not a question asked per
  /// highlight — see [HighlightColorButton].
  HighlightColor get _highlightColour =>
      HighlightColor.fromArgb(_settings?.highlightColor);

  Future<void> _refreshBookmark() async {
    final existing =
        await _annotations.bookmarkAtChapter(widget.book.id, _chapter);
    if (!mounted) return;
    setState(() => _bookmarkOnChapter = existing?.id);
  }

  Future<void> _toggleBookmark() async {
    final existing = _bookmarkOnChapter;
    if (existing != null) {
      await _annotations.delete(existing);
      if (!mounted) return;
      setState(() => _bookmarkOnChapter = null);
      return;
    }
    final id = await _annotations.add(
      bookId: widget.book.id,
      kind: AnnotationKind.bookmark,
      chapter: _chapter,
      locator:
          EpubScrollLocator(chapter: _chapter, fraction: _positionFraction),
    );
    if (!mounted) return;
    setState(() => _bookmarkOnChapter = id);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text(L10n.of(context).readerBookmarkedChapter(_chapter + 1))),
    );
  }

  /// Stores the current selection as a highlight (optionally with a note).
  ///
  /// The quote is what identifies the passage and the offsets are a hint, which
  /// is why the locator is versioned and why [resolveOffsets] looks for the
  /// words: a highlight that moves slightly beats one that confidently points
  /// at the wrong sentence.
  Future<void> _highlightSelection(EpubBook epub, {bool withNote = false}) async {
    if (_selectionRange == null) return;
    final passage = _locateSelection(epub);
    if (passage == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(L10n.of(context).readerSelectTextFirst)));
      return;
    }
    final quote = passage.quote;

    final colour = _highlightColour;

    String? note;
    if (withNote) {
      note = await _promptNote(quote);
      if (note == null || !mounted) return;
    }
    await _annotations.add(
      bookId: widget.book.id,
      kind: withNote ? AnnotationKind.note : AnnotationKind.highlight,
      chapter: _chapter,
      locator: EpubTextLocator(
          chapter: _chapter, start: passage.start, end: passage.end),
      quotedText: quote,
      note: note,
      color: colour.argb,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text(withNote
              ? L10n.of(context).readerNoteSaved
              : L10n.of(context).readerHighlighted)),
    );
  }

  /// Looks the selected word up. Words only, as asked — see [singleWord].
  Future<void> _defineSelection(EpubBook epub) async {
    if (_selectionRange == null) return;
    final word = _selectedWord;
    final passage = _locateSelection(epub);
    if (word == null || passage == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(L10n.of(context).readerSelectWord),
      ));
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => DictionarySheet(
        word: word,
        onSaveAsNote: (definition) => _annotations.add(
          bookId: widget.book.id,
          kind: AnnotationKind.note,
          chapter: _chapter,
          locator: EpubTextLocator(
              chapter: _chapter, start: passage.start, end: passage.end),
          quotedText: word,
          note: definition,
          color: _highlightColour.argb,
        ),
      ),
    );
  }

  /// The model's settings, loaded the first time something asks for them.
  AiSettings? _ai;

  Future<AiSettings> _aiSettings() async => _ai ??= await AiSettings.load();

  /// Sends the selection — or the whole chapter — to whatever model has been
  /// named. The chapter as a fallback for the same reason the PDF reader sends
  /// the page: the question "what is this about" comes before the reading.
  Future<void> _askAi(EpubBook epub, {bool wholeChapter = false}) async {
    final selected = wholeChapter ? null : _locateSelection(epub);
    final passage = selected?.quote ?? epub.chapters[_chapter].plainText;
    final what = selected == null ? 'chapter' : 'passage';
    if (passage.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).readerNoTextToSend)),
      );
      return;
    }
    final settings = await _aiSettings();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => AskAiSheet(
        passage: passage,
        settings: settings,
        bookTitle: widget.book.title,
        what: what,
        onSaveAsNote: (answer) => _annotations.add(
          bookId: widget.book.id,
          kind: AnnotationKind.note,
          chapter: _chapter,
          locator: selected == null
              ? EpubScrollLocator(chapter: _chapter, fraction: 0)
              : EpubTextLocator(
                  chapter: _chapter, start: selected.start, end: selected.end),
          quotedText: selected?.quote,
          note: answer,
          color: _highlightColour.argb,
        ),
      ),
    );
  }

  /// Translates the selected passage. Mirrors the PDF reader's version, down
  /// to keeping the result as a note on the passage — the two readers do the
  /// same things in the same order, and this is one of them.
  Future<void> _translateSelection(EpubBook epub) async {
    final settings = _settings;
    if (settings == null || _selectionRange == null) return;
    final passage = _locateSelection(epub);
    if (passage == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(L10n.of(context).readerSelectTextFirst)));
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => TranslateSheet(
        passage: passage.quote,
        settings: settings,
        onSaveAsNote: (translation) => _annotations.add(
          bookId: widget.book.id,
          kind: AnnotationKind.note,
          chapter: _chapter,
          locator: EpubTextLocator(
              chapter: _chapter, start: passage.start, end: passage.end),
          quotedText: passage.quote,
          note: translation,
          color: _highlightColour.argb,
        ),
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

  /// Opens the search, or — if it is already open — puts the caret back in it
  /// with the old query selected.
  void _openSearch() {
    if (_loaded == null) return;
    if (!_searching) {
      // Reading mode hides the bar the box lives in.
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

  void _closeSearch() {
    if (!_searching) return;
    _searchFocus.unfocus();
    _searchController.clear();
    setState(() {
      _searching = false;
      _hits = const [];
      _hitsTruncated = false;
      _hitIndex = 0;
    });
  }

  /// Runs the query and jumps to the first hit.
  ///
  /// On submit rather than on every keystroke: `plainText` re-extracts each
  /// chapter from its markup, so searching a long book is work worth doing once
  /// per question rather than once per letter.
  void _runSearch(String query) {
    final epub = _loaded;
    if (epub == null) return;
    final result = searchEpub(L10n.of(context), epub.chapters, query);
    setState(() {
      _hits = result.hits;
      _hitsTruncated = result.truncated;
      _hitIndex = 0;
    });
    if (_hits.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).readerNoMatch(query.trim()))),
      );
      return;
    }
    _goToHit(0);
  }

  void _stepHit(int by) {
    if (_hits.isEmpty) return;
    // Wraps, like every find bar: the match after the last one is the first.
    final next = (_hitIndex + by) % _hits.length;
    setState(() => _hitIndex = next < 0 ? next + _hits.length : next);
    _goToHit(_hitIndex);
  }

  void _goToHit(int index) {
    final epub = _loaded;
    if (epub == null || index < 0 || index >= _hits.length) return;
    final hit = _hits[index];
    _goTo(hit.chapter, epub.chapters.length);
    _jumpToText(hit.start, fallback: hit.fraction);
  }

  /// Moves to [fraction] of the current chapter, in either layout — after the
  /// frame in scrolled mode, because a chapter just switched to has no extent
  /// yet. Paged mode needs no wait: the view resolves the anchor itself once
  /// the chapter is laid out.
  void _jumpInChapter(double fraction) {
    final f = fraction.clamp(0.0, 1.0).toDouble();
    if (_paged) {
      setState(() => _anchor = AtScrollFraction(f));
      _savePositionSoon();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final max = _scroll.position.maxScrollExtent;
      if (max > 0) _scroll.jumpTo(f * max);
    });
  }

  /// Turns to what a `#id` link in [chapter] points at. False for any other
  /// link.
  bool _followLink(EpubChapter chapter, String url) {
    if (!url.startsWith('#')) return false;
    final offset = anchorOffset(chapter.html, url.substring(1));
    if (offset == null) return false;
    _jumpToText(offset,
        fallback: offset / math.max(1, _plainOf(chapter).length));
    return true;
  }

  /// Go to chapter N. Chapters are what this reader turns, and what the saved
  /// position counts, so they are the unit the box asks for.
  Future<void> _promptChapterJump() async {
    final count = _count;
    if (count <= 0) return; // the book hasn't opened yet
    final controller = TextEditingController();
    final l10n = L10n.of(context);
    final target = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.readerGoToChapterTitle(count)),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          onSubmitted: (value) =>
              Navigator.pop(dialogContext, int.tryParse(value)),
          decoration: InputDecoration(hintText: l10n.readerChapterNumberHint),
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
    if (target == null || !mounted) return;
    _goTo(target.clamp(1, count) - 1, count);
  }

  /// Read aloud's start/stop: from the selection if there is one, else from
  /// the top of what is on screen.
  Future<void> _toggleReadAloud() async {
    final epub = _loaded;
    if (epub == null) return;
    if (_readAloud.controller.active) {
      await _readAloud.stop();
      return;
    }
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (_readAloud.available == null) await _readAloud.init();
    if (!mounted) return;
    if (_readAloud.available != true) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.ttsUnavailable)));
      return;
    }
    _readAloud.bookLanguage = epub.language;
    final offset = _locateSelection(epub)?.start ??
        _topOfViewOffset(_plainOf(epub.chapters[_chapter]));
    await _readAloud.start(_chapter, offset: offset);
    if (mounted && _readAloud.controller.current == null &&
        !_readAloud.controller.active) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.ttsNoText)));
    }
  }

  /// Where in the chapter's text the top of the page is.
  int _topOfViewOffset(String plain) {
    final pages = _pages;
    final column = _column;
    if (column != null) {
      double? top;
      if (_paged && pages != null && pages.ready) {
        top = pages.starts[pages.pageFor(_anchor)];
      } else if (!_paged && _scroll.hasClients) {
        final start = _columnStart;
        if (start != null) top = _scroll.offset - start;
      }
      if (top != null) {
        final offset = textOffsetAt(column, plain, top);
        if (offset != null) return offset;
      }
    }
    return (_positionFraction * plain.length).floor();
  }

  /// Brings the sentence being spoken into view: the chapter it is in, then —
  /// paged — the page it starts on, or — scrolled — a scroll that keeps it in
  /// the upper part of the screen.
  void _followSpeech(int chapter, TtsChunk chunk) {
    if (!mounted) return;
    _sitting.active();
    if (chapter != _chapter) _goTo(chapter, _count);
    // The voice leads now, not the last jump.
    _heldText = null;
    final y = _textTop(chunk.start);
    if (y == null) return;
    if (_paged) {
      final pages = _pages;
      if (pages == null || !pages.ready) return;
      final target = pages.pageAt(y);
      if (target != pages.pageFor(_anchor)) _turnTo(pages, target);
      return;
    }
    final start = _columnStart;
    if (!_scroll.hasClients || start == null) return;
    final position = _scroll.position;
    final at = start + y;
    final top = position.pixels;
    final view = position.viewportDimension;
    if (at < top + view * 0.05 || at > top + view * 0.7) {
      _scroll.animateTo(
        (at - view * 0.25).clamp(0.0, position.maxScrollExtent),
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  /// Opens at [EpubReaderPage.openAt] without writing anything down. False when
  /// it is not a place in this book.
  bool _lookAt(AnnotationLocator? locator, EpubBook epub) {
    final (int chapter, double fraction, int? text) = switch (locator) {
      EpubScrollLocator(:final chapter, :final fraction) =>
        (chapter, fraction, null),
      EpubTextLocator(:final chapter, :final start)
          when chapter < epub.chapters.length =>
        (
          chapter,
          start / math.max(1, _plainOf(epub.chapters[chapter]).length),
          start,
        ),
      _ => (-1, 0, null),
    };
    if (chapter < 0) return false;
    _chapter = chapter.clamp(0, epub.chapters.length - 1);
    final fallback = fraction.clamp(0.0, 1.0).toDouble();
    // Paged: a place in the text is looked up once the pages are cut.
    _anchor = AtScrollFraction(fallback);
    _heldText = text;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(text == null
          ? fallback * _scroll.position.maxScrollExtent
          : _scrollTargetOf(text, fallback: fallback));
      _lookedAt = _scroll.offset;
    });
    return true;
  }

  void _openPanel(EpubBook epub) {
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
            Navigator.of(context).pop();
            switch (locator) {
              case EpubScrollLocator(:final chapter, :final fraction):
                _goTo(chapter, epub.chapters.length);
                _jumpInChapter(fraction);
              case EpubTextLocator(:final chapter, :final start):
                _goTo(chapter, epub.chapters.length);
                final length = _plainOf(epub.chapters[_chapter]).length;
                _jumpToText(start,
                    fallback: length == 0 ? 0 : start / length);
              default:
            }
          },
        ),
      ),
    );
  }

  double get _scrollFraction {
    if (!_scroll.hasClients) return 0;
    final max = _scroll.position.maxScrollExtent;
    return max <= 0 ? 0 : (_scroll.offset / max).clamp(0.0, 1.0);
  }

  // Persist the in-chapter scroll position, debounced so a flick isn't a write
  // storm. The chapter itself is saved eagerly on navigation in [_goTo].
  void _onScroll() {
    _sitting.active();
    final landed = _lookedAt;
    if (_looking &&
        landed != null &&
        (_scroll.offset - landed).abs() >
            _scroll.position.viewportDimension / 2) {
      _looking = false;
    }
    if (!_paged) _savePositionSoon();
  }

  void _savePositionSoon() {
    if (_count == 0) return;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 500), _savePosition);
    _saveOverdue ??= Timer(_saveAtLeastEvery, _savePosition);
  }

  void _cancelSave() {
    _saveDebounce?.cancel();
    _saveOverdue?.cancel();
    _saveOverdue = null;
  }

  void _savePosition() {
    _cancelSave();
    if (_looking) return;
    final fraction = _positionFraction;
    widget.repository.saveEpubPosition(
      widget.book.id,
      chapterIndex: _chapter,
      chapterCount: _count,
      scrollFraction: fraction,
    );
    _saveFilePosition(_count, fraction);
  }

  /// The same position, against this *file* — so an EPUB and a PDF of one book
  /// keep their places apart (8/25 request).
  void _saveFilePosition(int count, double scrollFraction) {
    final bookFile = widget.bookFile;
    if (bookFile == null || count == 0) return;
    widget.repository.readingPositions.saveFilePosition(
      fileId: bookFile.id,
      bookId: widget.book.id,
      progress: ((_chapter + scrollFraction.clamp(0, 1)) / count)
          .clamp(0, 1)
          .toDouble(),
      page: _chapter + 1,
      scroll: scrollFraction,
    );
  }

  /// One screenful forward, rolling into the next chapter at the end.
  ///
  /// The unit people mean by "page" here is a screenful, not a chapter: tapping
  /// the right edge repeatedly should walk through the book, and stopping dead
  /// at the bottom of every chapter would make the gesture useless exactly
  /// where it is most wanted.
  void _pageForward(int count) {
    if (_paged) {
      final pages = _pages;
      if (pages == null || !pages.ready) {
        // Still laying out — unless it has been too long to be going to.
        if (_layoutStuck && _chapter < count - 1) _goTo(_chapter + 1, count);
        return;
      }
      final page = pages.pageFor(_anchor);
      if (page < pages.count - 1) {
        _turnTo(pages, page + 1);
      } else if (_chapter < count - 1) {
        _goTo(_chapter + 1, count);
      }
      return;
    }
    if (_scroll.hasClients) {
      final position = _scroll.position;
      // A little overlap, so the line you were reading is still on screen —
      // an exact viewport jump loses the sentence that straddles the fold.
      final step = position.viewportDimension * 0.86;
      if (position.pixels < position.maxScrollExtent - 4) {
        _scroll.animateTo(
          (position.pixels + step).clamp(0.0, position.maxScrollExtent),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
        return;
      }
    }
    if (_chapter < count - 1) _goTo(_chapter + 1, count);
  }

  /// One screenful back, rolling into the previous chapter's *end*.
  void _pageBack(int count) {
    if (_paged) {
      final pages = _pages;
      if (pages == null || !pages.ready) {
        if (_layoutStuck && _chapter > 0) {
          _goTo(_chapter - 1, count, fraction: 1);
        }
        return;
      }
      final page = pages.pageFor(_anchor);
      if (page > 0) {
        _turnTo(pages, page - 1);
      } else if (_chapter > 0) {
        // The previous chapter's last page, not its first.
        _goTo(_chapter - 1, count, fraction: 1);
      }
      return;
    }
    if (_scroll.hasClients) {
      final position = _scroll.position;
      final step = position.viewportDimension * 0.86;
      if (position.pixels > 4) {
        _scroll.animateTo(
          (position.pixels - step).clamp(0.0, position.maxScrollExtent),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
        return;
      }
    }
    if (_chapter > 0) {
      _goTo(_chapter - 1, count);
      // Land at the bottom of the previous chapter — going "back" to its first
      // line would skip everything you were about to re-read.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }
  }

  /// A page turn inside the chapter: the view repaints, nothing is laid out.
  void _turnTo(ChapterPages pages, int page) {
    // A page turned by hand gives the next timed turn a fresh interval.
    if (_autoPageTimer?.isActive ?? false) _scheduleAutoPage();
    _looking = false;
    _heldText = null;
    setState(() => _anchor = AtContentFraction(pages.contentFractionOf(page)));
    _sitting.active();
    _savePositionSoon();
  }

  /// Opens chapter [index] at [fraction] — the top unless asked otherwise
  /// (paged mode going back lands on the previous chapter's last page).
  void _goTo(int index, int count, {double fraction = 0}) {
    final target = index.clamp(0, count - 1);
    final changed = target != _chapter;
    _looking = false;
    _heldText = null;
    setState(() {
      _chapter = target;
      _anchor = AtScrollFraction(fraction);
      // The old chapter's pages say nothing about this one; turns wait for it.
      if (changed) {
        _pages = null;
        _notReadySince = DateTime.now();
      }
    });
    _sitting.active(page: _chapter + 1);
    _refreshBookmark();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    // Save immediately — a new chapter is worth more than a debounce.
    _cancelSave();
    widget.repository.saveEpubPosition(
      widget.book.id,
      chapterIndex: _chapter,
      chapterCount: count,
      scrollFraction: fraction,
    );
    _saveFilePosition(count, fraction);
  }

  /// Restore the saved in-chapter scroll after the first layout: the global
  /// fraction minus the chapters below gives this chapter's fraction.
  void _restoreScroll(int count) {
    // Paged mode resolves this itself once the chapter is laid out.
    _anchor = AtScrollFraction(epubPositionFrom(
      progress: widget.book.readingProgress,
      lastReadPage: widget.book.lastReadPage,
      chapterCount: count,
    ).fraction);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = epubPositionFrom(
        progress: widget.book.readingProgress,
        lastReadPage: widget.book.lastReadPage,
        chapterCount: count,
      );
      final max = _scroll.position.maxScrollExtent;
      if (target.fraction > 0 && max > 0) {
        _scroll.jumpTo(target.fraction * max);
      }
    });
  }

  Future<void> _pickChapter(EpubBook epub) async {
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => ListView.builder(
        itemCount: epub.chapters.length,
        itemBuilder: (context, i) => ListTile(
          selected: i == _chapter,
          title: Text(epub.chapters[i].titleOf(L10n.of(context), i),
              maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: () => Navigator.pop(sheetContext, i),
        ),
      ),
    );
    if (picked != null && mounted) _goTo(picked, epub.chapters.length);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return FutureBuilder<EpubBook>(
      future: _epub,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Scaffold(
            appBar: AppBar(title: Text(widget.book.title)),
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(l10n.readerEpubOpenFailed('${snapshot.error}')),
              ),
            ),
          );
        }
        final epub = snapshot.data;
        // The settings too: they decide scrolled or paged, and starting in the
        // wrong one would restore the position into a view about to vanish.
        if (epub == null || _settings == null) {
          return Scaffold(
            appBar: AppBar(title: Text(widget.book.title)),
            body: const Center(child: CircularProgressIndicator()),
          );
        }
        final count = epub.chapters.length;
        _count = count;
        _loaded = epub;
        if (!_restored) {
          // Saved position is 1-based (like PDF pages); clamp for safety.
          _restored = true;
          if (!_lookAt(widget.openAt, epub)) {
            _looking = false;
            _chapter = epubPositionFrom(
              progress: widget.book.readingProgress,
              lastReadPage: widget.book.lastReadPage,
              chapterCount: count,
            ).chapter;
            // Restore the in-chapter scroll once this chapter has laid out.
            _restoreScroll(count);
          }
          _refreshBookmark();
        }
        final chapter = epub.chapters[_chapter];
        final settings = _settings;
        final dark = settings?.nightMode ?? false;
        final readerTheme = settings?.effectiveTheme ?? ReaderTheme.light;
        // Asked of the page rather than of the switch. They amount to the same
        // thing now that Dark is not a page colour, but the rule that matters
        // is "the paper is dark, so the book's own near-black type has to go" —
        // and that stays true whatever a future palette does.
        final darkPage = readerTheme.isDark;
        // The chapter's pages, when paged mode has them for this chapter.
        final pages = _paged && (_pages?.ready ?? false) ? _pages : null;
        return Scaffold(
          backgroundColor: readerTheme.background,
          // Immersive mode drops the bar entirely rather than fading it: a
          // translucent bar over prose is still something to read around.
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
                    onSubmitted: _runSearch,
                  )
                : Text(widget.book.title),
            actions: [
              if (_searching) ...[
                if (_hits.isNotEmpty)
                  Center(
                    child: Text(
                      '${_hitIndex + 1}/${_hits.length}'
                      '${_hitsTruncated ? '+' : ''}',
                      style: TextStyle(color: readerTheme.foreground),
                    ),
                  ),
                IconButton(
                  icon: const Icon(Icons.keyboard_arrow_up),
                  tooltip: l10n.readerSearchPrevious,
                  style: readerSearchIconStyle(readerTheme.foreground),
                  onPressed: _hits.isEmpty ? null : () => _stepHit(-1),
                ),
                IconButton(
                  icon: const Icon(Icons.keyboard_arrow_down),
                  tooltip: l10n.readerSearchNext,
                  style: readerSearchIconStyle(readerTheme.foreground),
                  onPressed: _hits.isEmpty ? null : () => _stepHit(1),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: l10n.readerSearchClose,
                  style: readerSearchIconStyle(readerTheme.foreground),
                  onPressed: _closeSearch,
                ),
              ],
              if (!_searching) ...[
              // The counter is the obvious place to press when you want a
              // particular chapter, so it is the control rather than a label.
              // Hold it to change what it counts, exactly as in the PDF
              // reader. An EPUB counts chapters rather than pages, so *time
              // left* has nothing to measure and is left out of the cycle here.
              //
              // Width-capped for the same reason as the PDF reader's: the
              // budget below has to know what it costs.
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: kCounterWidth),
                child: GestureDetector(
                  onLongPress: () {
                    final s = _settings;
                    if (s == null) return;
                    var next = s.pageMetric.next;
                    if (next == PageMetric.timeLeft) next = next.next;
                    s.setPageMetric(next);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(next.labelOf(l10n)),
                        duration: const Duration(milliseconds: 900),
                      ),
                    );
                  },
                  child: TextButton(
                    onPressed: _promptChapterJump,
                    style: TextButton.styleFrom(
                      foregroundColor: readerTheme.foreground,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: Text(
                      pageMetricLabel(
                        l10n,
                        settings?.pageMetric ?? PageMetric.pagesOf,
                        page: _chapter + 1,
                        count: count,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              // What fits, then a menu — see `reader_actions.dart`. This bar
              // is the longer of the two readers', so it overflowed first.
              ReaderActionBar(
                foreground: readerTheme.foreground,
                reserved: kLeadingWidth + kCounterWidth,
                actions: [
                  if (_selectionRange != null) ...[
                    ReaderAction(
                      icon: Icons.format_color_text,
                      color: _highlightColour.color,
                      label: l10n.readerActHighlightIn(
                          _highlightColour.labelOf(l10n)),
                      onPressed: () => _highlightSelection(epub),
                    ),
                    if (settings != null)
                      ReaderAction(
                        icon: Icons.palette_outlined,
                        label: l10n.readerActHighlighterColour(
                            _highlightColour.labelOf(l10n)),
                        onPressed: () => showHighlightColorSheet(
                          context,
                          selected: _highlightColour,
                          onChanged: (colour) =>
                              settings.setHighlightColor(colour.argb),
                        ),
                        widget: HighlightColorButton(
                          selected: _highlightColour,
                          onChanged: (colour) =>
                              settings.setHighlightColor(colour.argb),
                        ),
                      ),
                    ReaderAction(
                      icon: Icons.sticky_note_2_outlined,
                      label: l10n.readerActNoteOnSelection,
                      onPressed: () => _highlightSelection(epub, withNote: true),
                    ),
                    // A word, not a phrase — the same rule as the PDF reader.
                    if (_selectedWord case final word?)
                      ReaderAction(
                        icon: Icons.menu_book_outlined,
                        label: l10n.readerActLookUp(word),
                        onPressed: () => _defineSelection(epub),
                      ),
                    ReaderAction(
                      icon: Icons.auto_awesome_outlined,
                      label: l10n.readerActAskModel,
                      onPressed: () => _askAi(epub),
                    ),
                    if (settings != null)
                      ReaderAction(
                        icon: Icons.translate,
                        label: l10n.readerActTranslate,
                        onPressed: () => _translateSelection(epub),
                      ),
                  ],
                  ReaderAction(
                    icon: _bookmarkOnChapter == null
                        ? Icons.bookmark_outline
                        : Icons.bookmark,
                    label: _bookmarkOnChapter == null
                        ? l10n.readerActBookmarkChapter
                        : l10n.readerActRemoveBookmark,
                    onPressed: _toggleBookmark,
                  ),
                  if (settings != null)
                    ReaderAction(
                      icon: _paged
                          ? Icons.swap_vert
                          : Icons.auto_stories_outlined,
                      label: _paged
                          ? l10n.readerActShowScrolled
                          : l10n.readerActShowPaged,
                      onPressed: () => settings.setEpubLayout(_paged
                          ? EpubLayout.scrolled
                          : EpubLayout.paged),
                    ),
                  ReaderAction(
                    icon: _autoScrolling
                        ? Icons.pause_circle_outline
                        : Icons.play_circle_outline,
                    label: _autoScrolling
                        ? l10n.readerActAutoScrollStop
                        : l10n.readerActAutoScroll,
                    onPressed: _toggleAutoScroll,
                  ),
                  ReaderAction(
                    icon: _speaking
                        ? Icons.stop_circle_outlined
                        : Icons.record_voice_over_outlined,
                    label: _speaking ? l10n.ttsStopReading : l10n.ttsReadAloud,
                    selected: _speaking,
                    onPressed: _toggleReadAloud,
                  ),
                  ReaderAction(
                    icon: Icons.fullscreen,
                    label: l10n.readerActReadingMode,
                    onPressed: () => _setReadingMode(true),
                  ),
                  ReaderAction(
                    icon: Icons.list_alt,
                    label: l10n.readerActAnnotations,
                    onPressed: () => _openPanel(epub),
                  ),
                  ReaderAction(
                    icon: Icons.search,
                    label: l10n.readerActSearch(commandModifierLabel()),
                    onPressed: _openSearch,
                  ),
                  ReaderAction(
                    icon: Icons.toc,
                    label: l10n.readerActChapters,
                    onPressed: () => _pickChapter(epub),
                  ),
                  ReaderAction(
                    icon: Icons.auto_awesome,
                    label: l10n.readerActAskModelChapter,
                    onPressed: () => _askAi(epub, wholeChapter: true),
                  ),
                  if (settings != null)
                    ReaderAction(
                      icon: Icons.text_fields,
                      label: l10n.readerActReadingOptions,
                      onPressed: () => ReaderSettingsSheet.show(
                        context,
                        settings: settings,
                        typography: true,
                        readAloud: _readAloud,
                      ),
                    ),
                ],
              ),
              ],
            ],
          ),
          body: LayoutBuilder(builder: (context, constraints) {
            final strip = ReaderEdgeTurn.stripWidth(
              constraints.maxWidth,
              settings?.measure ?? 720,
            );
            // The chapter itself, the same widget in both layouts — which is
            // what makes their line breaks, and so their positions, agree.
            //
            // Selectable so passages can be highlighted; the listener is what
            // turns a selection into character offsets (plan 5 #22). The
            // reader's typography applies to the book's text only — the UI
            // keeps following the system text scale. On a dark page the book's
            // own colours would otherwise win (a stylesheet saying `color:
            // #222` is black on black); its *pictures* are the factory's job.
            final chapterView = SelectionArea(
              key: _selectionArea,
              onSelectionChanged: _onSelectedContent,
              child: SelectionListener(
                selectionNotifier: _selectionNotifier,
                child: HtmlWidget(
                  _markup.of(
                    chapter,
                    index: _chapter,
                    darkPage: darkPage,
                    ink: readerTheme.foreground,
                    annotations: _bookAnnotations,
                  ),
                  textStyle: settings?.bodyTextStyle() ??
                      TextStyle(color: readerTheme.foreground),
                  customStylesBuilder: darkPage
                      ? (element) => element.localName == 'mark'
                          ? null
                          : {'color': cssHex(readerTheme.foreground)}
                      : null,
                  factoryBuilder:
                      dark ? NightModeFactory.new : ReaderHtmlFactory.new,
                  // Paged mode has no scroll view for a link within the
                  // chapter to move, so it is turned to here.
                  onTapUrl: (url) => _paged && _followLink(chapter, url),
                ),
              ),
            );
            return Stack(children: [
              if (_paged)
                Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _onPointerDown,
                  onPointerUp: (event) =>
                      _onPointerUp(event, constraints.maxWidth),
                  onPointerCancel: (_) => _autoHeld = false,
                  child: Padding(
                    // The same insets as scrolled mode's scroll view, so the
                    // column is the same width and wraps the same way.
                    padding:
                        const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                    child: SafeArea(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: settings?.measure ?? 720,
                          ),
                          child: PagedChapterView(
                            key: ValueKey(_chapter),
                            anchor: _anchor,
                            onPaginated: _onPaginated,
                            child: chapterView,
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              else
              Listener(
                // Holds the self-scroller still while a finger is down, rather
                // than stopping it: steadying the page is not the same as
                // wanting to stop. A raw Listener observes without joining the
                // gesture arena, so the scroll view keeps its own drags.
                onPointerDown: (_) => _autoHeld = _autoScrolling,
                onPointerUp: (_) => _autoHeld = false,
                onPointerCancel: (_) => _autoHeld = false,
                child: GestureDetector(
            // A tap toggles the chrome when the reader asked for a
            // distraction-free page; otherwise it does nothing, so a stray tap
            // can't hide the controls someone is using.
            onTap: settings?.immersive == true
                ? () => _setReadingMode(!_chromeHidden)
                : null,
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    // The measure: a full-width line on a wide monitor is
                    // unreadable however good the type is (plan 5 #23).
                    constraints: BoxConstraints(
                      maxWidth: settings?.measure ?? 720,
                    ),
                    child: chapterView,
                  ),
                ),
              ),
            ),
          ),
              ),
              // A swipe down from the very top edge brings the chrome back, the
              // way a video player does — a deliberate gesture from a strip
              // nothing else uses, because taps are how pages turn.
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
              // What the bottom bar would have said, now that it is gone.
              // Chapters rather than pages: that is what this reader turns,
              // and calling them pages would be a number nobody could check.
              if (_chromeHidden)
                Positioned(
                  left: 16,
                  bottom: 12,
                  child: IgnorePointer(
                    child: Text(
                      [
                        if (pages != null)
                          l10n.readerStatusOf(
                              'page', _pageInChapter + 1, pages.count),
                        readingModeStatus(
                          l10n,
                          page: _chapter + 1,
                          count: count,
                          unit: 'chapter',
                        ),
                      ].join('  ·  '),
                      style: TextStyle(
                        fontSize: 11,
                        color: readerTheme.foreground.withValues(alpha: 0.55),
                      ),
                    ),
                  ),
                ),
              // The speed control, shown only while the page is moving by
              // itself — and shown in reading mode too, because that is where
              // it is used.
              if (_speaking)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: _autoScrolling ? 84 : 24,
                  child: Center(
                    child: ReadAloudBar(
                      readAloud: _readAloud,
                      foreground: readerTheme.foreground,
                      background: readerTheme.background,
                    ),
                  ),
                ),
              if (_autoScrolling)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 24,
                  child: Center(
                    child: AutoScrollBar(
                      speed: _paged ? _autoPageSecs : _autoSpeed,
                      smallerIsFaster: _paged,
                      unit: _paged
                          ? AutoScrollUnit.seconds
                          : AutoScrollUnit.lines,
                      min: _paged
                          ? minAutoPageSeconds
                          : minAutoScrollLinesPerMinute,
                      max: _paged
                          ? maxAutoPageSeconds
                          : maxAutoScrollLinesPerMinute,
                      onSpeed: _setAutoSpeed,
                      onStop: _stopAutoScroll,
                    ),
                  ),
                ),
              // The edge tap zones. The chevron sits at the vertical middle of
              // the page — where your thumb already is — and the whole strip is
              // the target, not just the glyph.
              ReaderEdgeTurn(
                width: strip,
                alignment: Alignment.centerLeft,
                icon: Icons.chevron_left,
                tooltip: l10n.readerBackPage,
                colour: readerTheme.foreground,
                onTap: () => _pageBack(count),
              ),
              ReaderEdgeTurn(
                width: strip,
                alignment: Alignment.centerRight,
                icon: Icons.chevron_right,
                tooltip: l10n.readerForwardPage,
                colour: readerTheme.foreground,
                onTap: () => _pageForward(count),
              ),
            ]);
          }),
          // Just the chapter's name now: the corner chevrons that used to sit
          // either side of it did what the page edges do, and two controls for
          // one action is one too many. Jumping to a *particular* chapter is
          // still the Chapters button, which is the thing they were worse at.
          //
          // SafeArea(top:false) keeps it above the Android gesture/nav bar under
          // edge-to-edge; the bar grows by that inset rather than clipping.
          bottomNavigationBar: _chromeHidden
              ? null
              : BottomAppBar(
            color: readerTheme.background,
            padding: EdgeInsets.zero,
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 48,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          [
                            chapter.titleOf(l10n, _chapter),
                            if (pages != null)
                              l10n.readerChapterPageOf(
                                  _pageInChapter + 1, pages.count),
                          ].join('  ·  '),
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          // The bar takes the reader's page colour, so its
                          // text has to take the reader's ink — the app
                          // theme's would be dark-on-dark here.
                          style: TextStyle(color: readerTheme.foreground),
                        ),
                        // How far through the chapter, in paged mode — the
                        // scrollbar's job in scrolled mode.
                        if (pages != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: ConstrainedBox(
                              constraints:
                                  const BoxConstraints(maxWidth: 320),
                              child: LinearProgressIndicator(
                                value: pages.progressOf(_pageInChapter),
                                minHeight: 2,
                                color: readerTheme.foreground
                                    .withValues(alpha: 0.6),
                                backgroundColor: readerTheme.foreground
                                    .withValues(alpha: 0.12),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The EPUB as read aloud sees it: each chapter's plain text, cut into
/// sentences. Their offsets index that same text, which is how a sentence
/// becomes a place on the page.
class _EpubSpeech implements TtsSource {
  _EpubSpeech(this._state);

  final _EpubReaderPageState _state;
  final _cache = <int, List<TtsChunk>>{};

  @override
  int get sectionCount => _state._count;

  List<TtsChunk> _of(int section) {
    final hit = _cache[section];
    if (hit != null) return hit;
    final text = _state._loaded!.chapters[section].plainText;
    // A chapter either side of the one being read is all that is revisited.
    if (_cache.length > 3) _cache.remove(_cache.keys.first);
    return _cache[section] = speechChunks(text);
  }

  @override
  Future<List<TtsChunk>> chunksOf(int section) async => _of(section);

  @override
  void onSpeaking(int section, int index, TtsChunk chunk) =>
      _state._followSpeech(section, chunk);

  @override
  void onSectionSkipped(int section) {}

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
