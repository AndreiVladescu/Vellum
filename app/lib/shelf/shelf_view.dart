import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../audio/attach_audio.dart' show formatAudioTime;
import '../audio/continue_listening.dart';
import '../data/database.dart';
import '../data/reading_status.dart';
import '../settings/appearance.dart';
import '../settings/book_face.dart';
import '../settings/spine_art.dart';
import 'book_open_route.dart';
import 'cover_image.dart';
import 'cover_color.dart';
import 'gradient_strip.dart';
import 'group_header.dart';
import 'library_header.dart';
import 'shelf_grouping.dart';
import 'spine_style.dart';
import 'text_shadow_cache.dart';
import '../l10n/formats.dart';
import '../l10n/gen/app_localizations.dart';

const _bookAreaHeight = 175.0;
const _boardHeight = 14.0;
const _spineGap = 5.0;

// The first board of a run carries its name, so it is a little deeper.
const _labelBoardHeight = 24.0;
// Between one board and the tops of the books below it.
const _rowGap = 26.0;
// Between two runs that share a shelf: books in progress, then the rest.
const _blockGap = 24.0;

/// Room at the ends of a shelf; a phone can't spare as much.
double _shelfPaddingFor(double width) => width < 600 ? 12 : 18;

/// How much bigger or smaller than usual to draw the books so that [height]
/// holds a whole number of shelves, rather than cutting the last one in half.
/// Never far from 1: in a short window a cut shelf beats tiny or huge books.
double shelfScaleFor(double height) {
  var best = 1.0;
  var bestOff = double.infinity;
  for (var rows = 1; rows <= 12; rows++) {
    // What the rows need besides books: two named boards at most (the books in
    // progress, and the library), plain ones for the rest, and the gaps.
    final boards = _labelBoardHeight * math.min(rows, 2) +
        _boardHeight * math.max(0, rows - 2);
    final books = height - 16 - boards - _rowGap * (rows - 1);
    final scale = books / (rows * _bookAreaHeight);
    if (scale < minShelfScale) break;
    if (scale > maxShelfScale) continue;
    final off = math.log(scale).abs();
    if (off < bestOff) (best, bestOff) = (scale, off);
  }
  // Rounded down to hundredths, so a window being resized doesn't re-measure
  // every book for each pixel.
  return (best * 100).floorToDouble() / 100;
}

const minShelfScale = 0.85;
const maxShelfScale = 1.22;
// Face-out covers are uniform, in a roughly 2:3 book aspect ratio.
const _coverWidth = 116.0;

/// The library as rows of wooden shelves holding book spines.
///
/// Spines have known widths (from their [SpineStyle]), so books are packed
/// greedily into as many shelf rows as the screen width requires.
///
/// With [groups] the shelf is cut into headed sections (v1.4.1): each group is
/// packed into its own rows, so a header always starts a fresh shelf board.
/// Everything is a sliver, so only the rows on screen are built, grouped or not.
class ShelfView extends StatefulWidget {
  const ShelfView({
    super.key,
    this.books = const [],
    this.groups,
    required this.detailBuilder,
    this.bookFace = BookFace.spine,
    this.spineArt = SpineArt.coverSlice,
    this.material = ShelfMaterial.fallback,
    this.typography = SpineTypography.normal,
    this.coverFileOf,
    this.selected = const {},
    this.onToggleSelected,
    this.selectionMode = false,
    this.highlights,
    this.onListen,
    this.onOpenUpNext,
    this.onDismissHighlights,
    this.title,
    this.fitHeight,
  });

  /// Books in progress, up next and recently added, which stand at the start of
  /// the first shelf. Null or empty for a shelf that is only its books.
  final LibraryHighlights? highlights;

  /// Opens the player for a book in *Continue listening*; without it the book's
  /// page opens, as for any other book.
  final void Function(Book)? onListen;

  /// Opens the whole "Up next" list, from that run's name on the board.
  final VoidCallback? onOpenUpNext;
  final VoidCallback? onDismissHighlights;

  /// The name on the first board of an ungrouped shelf ("All books").
  final String? title;

  /// The height the shelf is seen at. When given, the books are drawn slightly
  /// larger or smaller so whole rows fit it. It should not follow short-lived
  /// changes such as the keyboard, or the books would change size with them.
  final double? fitHeight;

  /// The books to show when [groups] is null.
  final List<Book> books;

  /// Headed sections to show instead of [books]; see `groupEntries`. A single
  /// group with `headed: false` is the ungrouped shelf.
  final List<ShelfGroup>? groups;

  /// Book ids currently ticked (next features #4).
  final Set<String> selected;

  /// Toggles a book in the selection. Null means this shelf has no selection
  /// mode at all — a long-press then does nothing, as before.
  final void Function(Book)? onToggleSelected;

  /// While true a plain tap toggles instead of opening the book. Distinct from
  /// `selected.isNotEmpty` only so the caller stays in charge of when the mode
  /// ends.
  final bool selectionMode;

  /// What the boards are made of (plan 5 #39).
  final ShelfMaterial material;

  /// The user's spine size nudges. Applied at render rather than baked into
  /// `book.spine_style`, so changing it restyles the shelf instead of
  /// rewriting every book.
  final SpineTypography typography;

  /// Whether books stand spine-out or face-out with their front cover.
  final BookFace bookFace;

  /// In spine mode: cover-slice spines or dominant-colour spines.
  final SpineArt spineArt;

  /// Builds the page a book opens into (container-transform animation).
  final Widget Function(Book) detailBuilder;

  /// Resolves a book's downloaded cover image, if it has one. Spines of
  /// covered books are drawn from the cover art (like real books, where the
  /// spine continues the cover); others get a generated colored spine.
  final File? Function(Book)? coverFileOf;

  @override
  State<ShelfView> createState() => _ShelfViewState();
}

/// One run of shelf rows, under a header or not.
class _Section {
  const _Section(this.group, this.rows);
  final ShelfGroup? group;
  final List<List<Book>> rows;
}

class _ShelfViewState extends State<ShelfView> {
  /// Folded groups, by [ShelfGroup.key].
  final _collapsed = <String>{};

  // The packing is memoised: it measures every book (a JSON decode of its
  // spine style each) and only depends on what is in the key below, whereas
  // build runs on every selection tick and every scroll-driven rebuild above.
  List<_Section>? _sections;
  Object? _packBooks;
  Object? _packGroups;
  double? _packWidth;
  BookFace? _packFace;
  double? _packScale;
  double? _packFit;
  double? _packFirst;

  /// See [ShelfView.fitHeight].
  double _fit = 1;

  /// `bookId -> audio length (ms)` for the books that have audio. Both the packer (spine width) and each spine (badge) read it,
  /// so a book is measured the same way in both places.
  Map<String, int> _audioMs = const {};
  Object? _audioGroups;

  void _readAudioLengths() {
    if (identical(_audioGroups, widget.groups)) return;
    _audioGroups = widget.groups;
    _audioMs = {
      for (final g in widget.groups ?? const <ShelfGroup>[])
        for (final e in g.entries)
          if (e.audioMs != null) e.book.id: e.audioMs!,
    };
  }

  /// [firstRow] is the room on the first shelf, which is less than a whole one
  /// when books in progress stand at its start.
  List<_Section> _pack(double rowWidth, double firstRow) {
    final w = widget;
    if (_sections == null ||
        !identical(_packBooks, w.books) ||
        !identical(_packGroups, w.groups) ||
        _packWidth != rowWidth ||
        _packFirst != firstRow ||
        _packFit != _fit ||
        _packFace != w.bookFace ||
        _packScale != w.typography.clampedWidth) {
      final groups = w.groups;
      _sections = groups == null
          ? [_Section(null, _packIntoRows(w.books, rowWidth, firstRow))]
          : [
              for (final g in groups)
                _Section(
                  g,
                  _packIntoRows(
                    [for (final e in g.entries) e.book],
                    rowWidth,
                    g.headed ? rowWidth : firstRow,
                  ),
                ),
            ];
      _packBooks = w.books;
      _packGroups = groups;
      _packWidth = rowWidth;
      _packFirst = firstRow;
      _packFit = _fit;
      _packFace = w.bookFace;
      _packScale = w.typography.clampedWidth;
    }
    return _sections!;
  }

  /// The runs at the start of the first shelf: what you are in the middle of,
  /// what you chose to read after it, then what came in last.
  List<_Block> _leadBlocks(BuildContext context) {
    final h = widget.highlights;
    if (h == null || h.isEmpty) return const [];
    final l10n = L10n.of(context);
    final selecting = widget.selectionMode && widget.onToggleSelected != null;
    Widget inProgress(Book book, ListeningEntry? listening) => _InProgressCover(
          book: book,
          listening: listening,
          coverFile: widget.coverFileOf?.call(book),
          scale: _fit,
          selected: widget.selected.contains(book.id),
          onLongPress: widget.onToggleSelected == null
              ? null
              : () => widget.onToggleSelected!(book),
          onTap: (context, face) {
            if (selecting) {
              widget.onToggleSelected!(book);
            } else if (listening != null && widget.onListen != null) {
              widget.onListen!(book);
            } else {
              _openFromShelf(context, book, face, widget.detailBuilder);
            }
          },
        );
    final cover = _coverWidth * _fit;
    // Only the first run carries the button that hides them all.
    var dismiss = widget.onDismissHighlights;
    VoidCallback? once() {
      final d = dismiss;
      dismiss = null;
      return d;
    }

    return [
      if (h.continueReading.isNotEmpty)
        _Block(
          label: l10n.headerContinueReading,
          onDismiss: once(),
          width: h.continueReading.length * (cover + _spineGap),
          children: [
            for (final b in h.continueReading) inProgress(b, null),
          ],
        ),
      if (h.continueListening.isNotEmpty)
        _Block(
          label: l10n.headerContinueListening,
          onDismiss: once(),
          width: h.continueListening.length * (cover + _spineGap),
          children: [
            for (final e in h.continueListening) inProgress(e.book, e),
          ],
        ),
      if (h.upNext.isNotEmpty)
        _Block(
          label: l10n.upNextTitle,
          onOpen: widget.onOpenUpNext,
          onDismiss: once(),
          width: h.upNext.length * (cover + _spineGap),
          // Cover out whatever the rest of the shelf does, like the run before
          // it: these were picked one by one.
          children: [
            for (final b in h.upNext) _bookOnShelf(b, face: BookFace.cover),
          ],
        ),
      if (h.recentlyAdded.isNotEmpty)
        _Block(
          label: l10n.headerRecentlyAdded,
          onDismiss: once(),
          width: h.recentlyAdded
              .fold(0, (sum, b) => sum + _widthOf(b) + _spineGap),
          children: [for (final b in h.recentlyAdded) _bookOnShelf(b)],
        ),
    ];
  }

  Widget _bookOnShelf(Book book, {BookFace? face}) => _ShelfBook(
        book: book,
        audioMs: _audioMs[book.id],
        bookFace: face ?? widget.bookFace,
        spineArt: widget.spineArt,
        typography: widget.typography,
        scale: _fit,
        detailBuilder: widget.detailBuilder,
        coverFile: widget.coverFileOf?.call(book),
        selected: widget.selected.contains(book.id),
        onToggleSelected: widget.onToggleSelected,
        selectionMode: widget.selectionMode,
      );

  @override
  Widget build(BuildContext context) {
    final fitHeight = widget.fitHeight;
    _fit = fitHeight == null ? 1 : shelfScaleFor(fitHeight);
    _readAudioLengths();
    return LayoutBuilder(
      builder: (context, constraints) {
        final padding = _shelfPaddingFor(constraints.maxWidth);
        final rowWidth = constraints.maxWidth - 2 * padding;
        final headed = widget.groups?.any((g) => g.headed) ?? false;
        final lead = _leadBlocks(context);
        final leadWidth =
            lead.fold(0.0, (sum, b) => sum + b.width + _blockGap);
        // The library carries on along the same shelf when there is a real run
        // of it to put there; a phone starts it on the next one.
        final shares = lead.isNotEmpty &&
            !headed &&
            rowWidth - leadWidth >= math.max(240, rowWidth * 0.3);
        final sections = _pack(rowWidth, shares ? rowWidth - leadWidth : rowWidth);
        final shelfLabel = headed || widget.title == null
            ? null
            : _BoardLabel(
                widget.title!,
                count: sections.fold<int>(
                    0, (n, s) => n + s.rows.fold(0, (m, r) => m + r.length)),
              );
        final rows = EdgeInsets.symmetric(horizontal: padding);
        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: SizedBox(
                height: fitHeight != null ? 10 : (headed ? 8 : 24),
              ),
            ),
            if (lead.isNotEmpty)
              SliverToBoxAdapter(
                child: _LeadShelf(
                  padding: rows,
                  scale: _fit,
                  material: widget.material,
                  blocks: [
                    ...lead,
                    if (shares)
                      _Block(
                        labelWidget: shelfLabel,
                        width: rowWidth - leadWidth,
                        children: [
                          for (final book
                              in sections.first.rows.firstOrNull ??
                                  const <Book>[])
                            _bookOnShelf(book),
                        ],
                      ),
                  ],
                ),
              ),
            for (final section in sections)
              SliverMainAxisGroup(
                slivers: [
                  if (section.group?.headed ?? false)
                    groupHeaderSliver(
                      group: section.group!,
                      collapsed: _collapsed.contains(section.group!.key),
                      onToggle: () => setState(() {
                        final k = section.group!.key;
                        if (!_collapsed.remove(k)) _collapsed.add(k);
                      }),
                    ),
                  if (!_collapsed.contains(section.group?.key ?? ''))
                    SliverPadding(
                      padding: rows + EdgeInsets.only(top: headed ? 12 : 0),
                      sliver: SliverList.builder(
                        // The first row is already on the shelf above.
                        itemCount: math.max(
                            0, section.rows.length - (shares ? 1 : 0)),
                        itemBuilder: (context, i) => _ShelfRow(
                          scale: _fit,
                          material: widget.material,
                          label: i == 0 && !shares ? shelfLabel : null,
                          children: [
                            for (final book in section.rows[shares ? i + 1 : i])
                              _bookOnShelf(book),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        );
      },
    );
  }

  double _widthOf(Book book) => widget.bookFace == BookFace.cover
      ? _coverWidth * _fit
      // The same scale the spine itself is drawn at, or the packer would lay
      // out rows for a width the books no longer have.
      : _spineWidth(book, _audioMs[book.id]) *
          widget.typography.clampedWidth *
          _fit;

  List<List<Book>> _packIntoRows(
    List<Book> books,
    double rowWidth,
    double firstRow,
  ) {
    final rows = <List<Book>>[[]];
    var used = 0.0;
    for (final book in books) {
      final w = _widthOf(book);
      final room = rows.length == 1 ? firstRow : rowWidth;
      if (rows.last.isNotEmpty && used + _spineGap + w > room) {
        rows.add([]);
        used = 0.0;
      }
      rows.last.add(book);
      used += w + _spineGap;
    }
    // An empty group (or no books at all) is no rows, not one empty shelf.
    if (rows.length == 1 && rows.first.isEmpty) return const [];
    return rows;
  }
}

/// A spine's width before the user's size nudge: the stored style's, or the
/// duration's when the book is audio with no page count.
double _spineWidth(Book book, int? audioMs) => SpineStyle.effectiveWidth(
      stored: SpineStyle.fromJson(book.spineStyle, title: book.title).width,
      pageCount: book.pageCount,
      audioMs: audioMs,
    );

/// Opens [book]'s page with the pull-out animation, starting from where [face]
/// stands on the shelf ([bookContext] is its own context, to measure that).
void _openFromShelf(
  BuildContext bookContext,
  Book book,
  Widget face,
  Widget Function(Book) detailBuilder,
) {
  // Drop the search field's focus before leaving. Flutter restores focus to
  // whatever held it when a route pops, so opening a book while the keyboard
  // was up brought the keyboard back on the way home — as if the shelf were
  // asking you to type something. The field itself, not its scope: a scope
  // told to unfocus still remembers the field and hands the focus back.
  FocusManager.instance.primaryFocus?.unfocus();
  final box = bookContext.findRenderObject()! as RenderBox;
  final rect = box.localToGlobal(Offset.zero) & box.size;
  Navigator.of(bookContext).push(
    BookOpenRoute(
      bookRect: rect,
      bookFace: face,
      detailBuilder: (_) => detailBuilder(book),
    ),
  );
}

/// One book standing on a shelf, spine or cover out: tap to open, hold to tick.
class _ShelfBook extends StatelessWidget {
  const _ShelfBook({
    required this.book,
    required this.audioMs,
    required this.bookFace,
    required this.spineArt,
    required this.typography,
    required this.scale,
    required this.detailBuilder,
    required this.coverFile,
    required this.selected,
    required this.onToggleSelected,
    required this.selectionMode,
  });

  final Book book;
  final int? audioMs;
  final BookFace bookFace;
  final SpineArt spineArt;
  final SpineTypography typography;
  final double scale;
  final Widget Function(Book) detailBuilder;
  final File? coverFile;
  final bool selected;
  final void Function(Book)? onToggleSelected;
  final bool selectionMode;

  @override
  Widget build(BuildContext context) {
    final toggle = onToggleSelected;
    Widget face({
      VoidCallback? onTap,
      VoidCallback? onLongPress,
      bool ticked = false,
    }) =>
        bookFace == BookFace.cover
            ? BookCover(
                book: book,
                coverFile: coverFile,
                audio: audioMs != null,
                scale: scale,
                onTap: onTap,
                onLongPress: onLongPress,
                selected: ticked,
              )
            : BookSpine(
                book: book,
                coverFile: coverFile,
                audioMs: audioMs,
                spineArt: spineArt,
                typography: typography,
                scale: scale,
                onTap: onTap,
                onLongPress: onLongPress,
                selected: ticked,
              );
    return face(
      // In selection mode a tap ticks; otherwise it opens the book, as it
      // always has. The pull-out animation is handed the *unticked* face, so a
      // book doesn't fly off the shelf wearing a checkmark.
      onTap: selectionMode && toggle != null
          ? () => toggle(book)
          : () => _openFromShelf(context, book, face(), detailBuilder),
      onLongPress: toggle == null ? null : () => toggle(book),
      ticked: selected,
    );
  }
}

/// A run of books at the start of the first shelf, with its name on the board.
class _Block {
  const _Block({
    required this.width,
    required this.children,
    this.label,
    this.labelWidget,
    this.onOpen,
    this.onDismiss,
  });

  final double width;
  final List<Widget> children;
  final String? label;
  final Widget? labelWidget;

  /// Opens what the run is the start of, from its name.
  final VoidCallback? onOpen;
  final VoidCallback? onDismiss;
}

/// The first shelf: several runs side by side on one board. Scrolls sideways
/// where they don't all fit, which is on phones.
class _LeadShelf extends StatelessWidget {
  const _LeadShelf({
    required this.blocks,
    required this.padding,
    required this.scale,
    required this.material,
  });

  final List<_Block> blocks;
  final EdgeInsets padding;
  final double scale;
  final ShelfMaterial material;

  @override
  Widget build(BuildContext context) {
    final area = _bookAreaHeight * scale;
    final board = _boardHeightFor(context, labelled: true);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: padding,
        // The board is at least as wide as the shelf below, and as long as the
        // books when they run past the edge: it scrolls with them.
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: math.max(0, constraints.maxWidth - padding.horizontal),
          ),
          child: Stack(
            children: [
              Positioned(
                top: area,
                left: 0,
                right: 0,
                height: board,
                child: _Board(material: material),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (i, block) in blocks.indexed)
                    SizedBox(
                      width: block.width +
                          (i == blocks.length - 1 ? 0 : _blockGap),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            height: area,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                for (final book in block.children)
                                  Padding(
                                    padding: const EdgeInsets.only(
                                        right: _spineGap),
                                    child: book,
                                  ),
                              ],
                            ),
                          ),
                          SizedBox(
                            height: board + _rowGap,
                            child: _labelOf(context, block, board),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _labelOf(BuildContext context, _Block block, double board) {
    final open = block.onOpen;
    final dismiss = block.onDismiss;
    // As wide as the run, or with [hug] no wider than what it says.
    Widget onBoard(Widget child, {bool hug = false}) => Align(
          alignment: Alignment.topLeft,
          widthFactor: hug ? 1 : null,
          child: SizedBox(
            height: board,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Align(
                alignment: Alignment.centerLeft,
                widthFactor: hug ? 1 : null,
                child: _OnBoard(material: material, child: child),
              ),
            ),
          ),
        );
    // The whole name is the button, and so is the gap below the board: the
    // small sign after it alone would be far too small to hit.
    Widget button(
      String action,
      VoidCallback onTap,
      Widget child, {
      bool hug = false,
    }) =>
        Semantics(
          button: true,
          label: [block.label!, action].join(', '),
          excludeSemantics: true,
          onTap: onTap,
          child: Tooltip(
            message: action,
            child: InkWell(onTap: onTap, child: onBoard(child, hug: hug)),
          ),
        );

    final l10n = L10n.of(context);
    if (open == null) {
      final label = block.labelWidget ??
          _BoardLabel(
            block.label ?? '',
            sign: dismiss == null ? null : Icons.close,
          );
      return dismiss == null
          ? onBoard(label)
          : button(l10n.headerHideForNow, dismiss, label);
    }
    final name = button(
      l10n.upNextOpen,
      open,
      _BoardLabel(block.label!, sign: Icons.chevron_right),
      hug: dismiss != null,
    );
    if (dismiss == null) return name;
    // Two things to press, so the cross gets a place of its own. Beside the
    // name and not at the end of the run, which a phone has to scroll to.
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(child: name),
        SizedBox(
          width: 44,
          child: button(
              l10n.headerHideForNow, dismiss, const Icon(Icons.close)),
        ),
      ],
    );
  }
}

/// Height of a board, which grows with the text when it carries a name.
double _boardHeightFor(BuildContext context, {required bool labelled}) =>
    labelled
        ? math.max(_labelBoardHeight,
            MediaQuery.textScalerOf(context).scale(13) * 1.4 + 4)
        : _boardHeight;

class _Board extends StatelessWidget {
  const _Board({required this.material, this.child});

  final ShelfMaterial material;
  final Widget? child;

  @override
  Widget build(BuildContext context) => Container(
        decoration:
            shelfBoardDecoration(material, Theme.of(context).brightness),
        child: child == null
            ? null
            : Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: _OnBoard(material: material, child: child!),
                ),
              ),
      );
}

/// Dark or light text, whichever reads better on this board's material.
class _OnBoard extends StatelessWidget {
  const _OnBoard({required this.material, required this.child});

  final ShelfMaterial material;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Glass shows the wall through it, so judge the two together.
    final face = Color.alphaBlend(
      material.colorFor(theme.brightness),
      theme.colorScheme.surface,
    );
    final colour = face.computeLuminance() > 0.179
        ? const Color(0xFF1A120B)
        : const Color(0xFFF6EFE2);
    return IconTheme.merge(
      data: IconThemeData(color: colour, size: 15),
      child: DefaultTextStyle.merge(
        style: theme.textTheme.labelMedium!.copyWith(
          color: colour,
          fontSize: 13,
        ),
        child: child,
      ),
    );
  }
}

/// What a board says: the name of the run standing on it, and how many books.
class _BoardLabel extends StatelessWidget {
  const _BoardLabel(this.name, {this.count, this.sign});

  final String name;
  final int? count;

  /// What pressing the name does: a cross to hide, an arrow to open.
  final IconData? sign;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          if (count != null) ...[
            const SizedBox(width: 8),
            Text(
              '$count', // i18n-ignore
              style: const TextStyle(fontWeight: FontWeight.w400),
            ),
          ],
          if (sign != null) ...[
            const SizedBox(width: 6),
            Icon(sign),
          ],
        ],
      );
}

/// A row of books and the board under it.
class _ShelfRow extends StatelessWidget {
  const _ShelfRow({
    required this.children,
    required this.scale,
    required this.material,
    this.label,
  });

  final List<Widget> children;
  final double scale;
  final ShelfMaterial material;
  final Widget? label;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SizedBox(
          height: _bookAreaHeight * scale,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final book in children)
                Padding(
                  padding: const EdgeInsets.only(right: _spineGap),
                  child: book,
                ),
            ],
          ),
        ),
        SizedBox(
          height: _boardHeightFor(context, labelled: label != null),
          width: double.infinity,
          child: _Board(material: material, child: label),
        ),
        const SizedBox(height: _rowGap),
      ],
    );
  }
}

/// A book you are in the middle of, cover out, with how far you are along its
/// foot. The headphones mark one you are listening to.
class _InProgressCover extends StatelessWidget {
  const _InProgressCover({
    required this.book,
    required this.listening,
    required this.coverFile,
    required this.scale,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final Book book;
  final ListeningEntry? listening;
  final File? coverFile;
  final double scale;
  final bool selected;

  /// Given this widget's own context and an unticked copy of the cover, for the
  /// pull-out animation.
  final void Function(BuildContext context, Widget face) onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final listen = listening;
    final progress = listen == null
        ? (book.readingProgress ?? 0).clamp(0.0, 1.0)
        : listenFraction(book, listen.audioMs);
    final place = listen != null
        ? formatAudioTime(Duration(
            milliseconds: ((book.listenPosition ?? 0) * 1000).round()))
        : book.lastReadPage == null
            ? null
            : l10n.annotationsPage(book.lastReadPage!);
    final percent = progress == null ? null : l10n.formatPercent(progress);
    final small = theme.textTheme.labelMedium!.copyWith(
      color: theme.colorScheme.onSurface,
    );
    final face = SizedBox(
      width: _coverWidth * scale,
      height: _bookAreaHeight * scale,
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
        // The whole cover, which says what the book is, with your place in it
        // along the foot.
        child: Stack(
          fit: StackFit.expand,
          children: [
            CoverFace(book: book, coverFile: coverFile),
            Column(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (listen != null)
                  const Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: EdgeInsets.all(5),
                      child: AudioBadge(),
                    ),
                  ),
                ColoredBox(
                  color: theme.colorScheme.surfaceContainerLow,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(7, 4, 7, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            place ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: small,
                          ),
                        ),
                        if (percent != null) ...[
                          const SizedBox(width: 6),
                          Text(percent, style: small),
                        ],
                      ],
                    ),
                  ),
                ),
                LinearProgressIndicator(value: progress ?? 0, minHeight: 4),
              ],
            ),
          ],
        ),
      ),
    );
    return Semantics(
      label: [
        bookSemanticLabel(book.title, book.subtitle),
        ?place,
        ?percent,
      ].join(', '),
      button: true,
      selected: selected,
      excludeSemantics: true,
      onTap: () => onTap(context, face),
      child: InkWell(
        onTap: () => onTap(context, face),
        onLongPress: onLongPress,
        onSecondaryTap: onLongPress,
        child: Tooltip(
          message: book.title,
          waitDuration: const Duration(milliseconds: 600),
          triggerMode: onLongPress != null
              ? TooltipTriggerMode.manual
              : TooltipTriggerMode.longPress,
          child: SizedBox(
            width: _coverWidth * scale,
            height: _bookAreaHeight * scale,
            child: SelectedBookOverlay(selected: selected, child: face),
          ),
        ),
      ),
    );
  }
}

/// The tick over a book that is part of the current selection (next features
/// #4).
///
/// Drawn over the artwork rather than replacing it, and the book is only
/// *dimmed* rather than hidden: the point of a visual shelf is that you
/// recognise books by their spines, and a selection that hides them would make
/// you check the count instead of looking.
class SelectedBookOverlay extends StatelessWidget {
  const SelectedBookOverlay({
    super.key,
    required this.selected,
    required this.child,
  });

  final bool selected;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!selected) return child;
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        Opacity(opacity: 0.55, child: child),
        DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.30),
            border: Border.all(color: scheme.primary, width: 2),
          ),
        ),
        Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Icon(Icons.check_circle,
                size: 18, color: scheme.primary, shadows: const [
              Shadow(color: Color(0x99000000), blurRadius: 3),
            ]),
          ),
        ),
      ],
    );
  }
}

/// A screen-reader label for a book: its title, plus the subtitle when present.
/// Authors aren't on the shelf's `Book` row (separate table), so title +
/// subtitle is what's available without a per-spine query.
String bookSemanticLabel(String title, String? subtitle) =>
    (subtitle != null && subtitle.isNotEmpty) ? '$title: $subtitle' : title;

/// A single book spine standing on the shelf.
///
/// With a [coverFile], the spine is drawn from the cover art itself (real
/// spines usually continue the cover's artwork — we show the cover's left
/// edge, shaded like a rounded spine, with the title overlaid). Without one,
/// it falls back to the generated colored spine.
class BookSpine extends StatelessWidget {
  const BookSpine({
    super.key,
    required this.book,
    this.onTap,
    this.onLongPress,
    this.selected = false,
    this.coverFile,
    this.spineArt = SpineArt.coverSlice,
    this.typography = SpineTypography.normal,
    this.audioMs,
    this.scale = 1,
  });

  /// Draws the whole spine larger or smaller; see [shelfScaleFor].
  final double scale;

  final Book book;
  final VoidCallback? onTap;

  /// The book's audio length in milliseconds, or null when it has no audio.
  /// Non-null draws the headphones badge, and sizes a page-less book's spine.
  final int? audioMs;

  /// Enters selection mode (next features #4). Also fired by a right-click,
  /// which is what a mouse user reaches for.
  final VoidCallback? onLongPress;

  /// Ticked in selection mode: dimmed, with a check over it.
  final bool selected;
  final File? coverFile;
  final SpineArt spineArt;
  final SpineTypography typography;

  @override
  Widget build(BuildContext context) {
    final style = SpineStyle.fromJson(book.spineStyle, title: book.title);
    final finished =
        ReadingStatus.parse(book.status) == ReadingStatus.finished;
    // Looked up only for the books that need it: most spines have neither mark.
    final l10n = finished || audioMs != null ? L10n.of(context) : null;
    var label = bookSemanticLabel(book.title, book.subtitle);
    if (audioMs != null) label = l10n!.shelfBookAudioLabel(label);
    if (finished) label = l10n!.shelfBookFinishedLabel(label);
    return Semantics(
      // The marks below are painted inside `excludeSemantics`, so the one place
      // a screen reader can hear about them is here.
      label: label,
      button: onTap != null,
      onTap: onTap,
      // The title is painted into the spine art; screen readers get it from the
      // label above, so drop the child semantics (incl. the Tooltip's message).
      excludeSemantics: true,
      // InkWell rather than GestureDetector: a spine is the shelf's only way
      // into a book, and a GestureDetector cannot be reached by keyboard at
      // all (plan 5 #42). InkWell is focusable, activates on Enter/Space, and
      // paints a focus overlay so a keyboard user can see where they are.
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTap: onLongPress,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
        child: Tooltip(
          message: book.title,
          waitDuration: const Duration(milliseconds: 600),
          // A Tooltip's default trigger on touch is a long-press, and it wins
          // the gesture arena against the InkWell above it — so with selection
          // mode on, holding a spine showed the title instead of ticking the
          // book. Hover is unaffected (it ignores triggerMode), so the desktop
          // tooltip still works.
          triggerMode: onLongPress != null
              ? TooltipTriggerMode.manual
              : TooltipTriggerMode.longPress,
          child: SizedBox(
            width: SpineStyle.effectiveWidth(
                  stored: style.width,
                  pageCount: book.pageCount,
                  audioMs: audioMs,
                ) *
                typography.clampedWidth *
                scale,
            height: _bookAreaHeight * style.heightFactor * scale,
            child: SelectedBookOverlay(
              selected: selected,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: SpineFace(
                      book: book,
                      coverFile: coverFile,
                      style: style,
                      spineArt: spineArt,
                      titleScale: typography.clampedTitle * scale,
                      audio: audioMs != null,
                    ),
                  ),
                  // Books you have read, marked on the shelf itself (v1.1.5
                  // request). Inside the spine's own bounds, not hanging off
                  // the corner: a badge that overlapped would sit on the book
                  // beside it, which is a different book's shelf space.
                  if (finished)
                    const Positioned(
                      top: 2,
                      right: 2,
                      child: _FinishedMark(),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The headphones on a book that has audio: on its spine, on its face-out
/// cover, and (smaller, without the ring) in the list.
///
/// A fixed-size glyph and not text-scaled, so it is the same at any text size
/// and a spine's narrowest width still has room for it. The dark ring behind
/// the white glyph is what keeps it legible on a pale generated spine, on a
/// busy cover slice and over either shelf material, the same trick as
/// [_FinishedMark]. Two glyphs, no layers and nothing saved to a bitmap, so it
/// costs an audio spine two more text runs to paint and other books nothing.
class AudioBadge extends StatelessWidget {
  const AudioBadge({super.key, this.size = 14});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(
            Icons.headphones,
            size: size,
            color: Colors.black.withValues(alpha: 0.55),
          ),
          Icon(Icons.headphones, size: size - 3, color: Colors.white),
        ],
      ),
    );
  }
}

/// The mark on a book you have finished.
///
/// Deliberately small — a spine is about thirty pixels wide, and the request
/// was explicit that it "not go over the next book". The dark ring behind it is
/// what keeps a blue tick legible on a blue cover.
class _FinishedMark extends StatelessWidget {
  const _FinishedMark();

  /// Small enough to sit inside the narrowest spine with room to spare.
  static const _size = 13.0;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: _size,
      height: _size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // The same glyph twice: a black one a hair larger, as an outline.
          Icon(
            Icons.verified,
            size: _size,
            color: Colors.black.withValues(alpha: 0.45),
          ),
          const Icon(
            Icons.verified,
            size: _size - 2,
            // A fixed blue rather than the theme's primary: the shelf's accent
            // follows the wallpaper, and "finished" should mean the same thing
            // on every one of them.
            color: Color(0xFF2F80ED),
          ),
        ],
      ),
    );
  }
}

/// What changes on a book's row when its cover may have: a cover set here
/// bumps `updatedAt`, one pulled from the server stores a new `coverEtag`. A
/// [CoverImage] that sees it change re-checks the file (page turns touch
/// neither, so reading doesn't make the shelf re-resolve its covers).
Object coverVersionOf(Book book) => (book.updatedAt, book.coverEtag);

/// The decode height a spine of [wantedPx] physical pixels asks its cover for,
/// rounded up to the next power of two.
///
/// **This is why zooming the physical room used to blank every book.**
/// The decode height is part of an `Image`'s cache key (it was `cacheHeight`;
/// it is now [CoverImage.height], and a thumbnail on disk too). In the room the
/// spine's on-screen height changes on *every frame* of a pinch, so a raw
/// `height * dpr` minted a new provider per frame — each one a fresh
/// asynchronous decode off the disk, each one showing nothing until it
/// finished, and each one retained in the image cache, evicting the rest of the
/// shelf while it was at it.
///
/// Buckets fix the cause: a whole zoom gesture reuses one decoded bitmap, and
/// the GPU scales it, which is free. Powers of two because they double —
/// crossing a boundary means the image was already off by up to 2×, which is
/// about where a resample starts to show.
///
/// Clamped at both ends: never below 64 (a thumbnail's worth, so a distant
/// spine still costs something to look at) and never above 2048 (past that the
/// slice on screen is a few hundred pixels wide and the rest is memory).
int spineDecodeHeight(double wantedPx) {
  const min = 64;
  const max = 2048;
  if (!wantedPx.isFinite || wantedPx <= min) return min;
  var bucket = min;
  while (bucket < wantedPx && bucket < max) {
    bucket *= 2;
  }
  return bucket;
}

/// The soft shadow under a cover-slice spine's title, so it reads over any
/// artwork. Public for the test that compares the cached drawing with it.
const spineTitleShadow = Shadow(blurRadius: 4, color: Color(0xB3000000));

/// The shading over a cover-slice spine.
const _coverShading = GradientStrip(
  [Color(0x33FFFFFF), Color(0x00000000), Color(0x59000000)],
  [0.0, 0.35, 1.0],
);

/// The spine artwork alone, filling its parent (the caller sizes it): a slice of
/// the cover image if there is one, otherwise the generated spine. Shared by the
/// digital shelf and the physical-layout view, so a book looks the same in both.
class SpineFace extends StatelessWidget {
  const SpineFace({
    super.key,
    required this.book,
    this.coverFile,
    this.style,
    this.spineArt = SpineArt.coverSlice,
    this.titleScale = 1.0,
    this.audio = false,
    this.decodeHeight,
    this.bare = false,
  });

  final Book book;
  final File? coverFile;
  final SpineStyle? style;

  /// Draws the headphones badge at the foot of the spine and keeps the title
  /// clear of it. Part of the face so it is the same on both spine materials
  /// (cover slice and generated), and so the physical room could show it too.
  final bool audio;

  /// Logical height to size the cover's decode by, instead of the height the
  /// spine is laid out at. The room passes the height from before a zoom
  /// gesture began, so a pinch does not decode every cover again at each size
  /// it crosses (docs/PERFORMANCE.md, "Room memory"); the decode catches up
  /// when the gesture ends.
  final double? decodeHeight;

  /// Only the spine's colour or cover, for one drawn too small for a title:
  /// see [barestLength].
  final bool bare;

  /// Shorter than this the label of a generated spine does not fit on it.
  static const barestLength = 52.0;

  /// Room the title leaves at the foot of an audio spine for the badge.
  static const _audioFoot = 24.0;

  /// Multiplier on the title painted down the spine (plan 5 #39). Defaults to
  /// 1 so the physical view, which has no typography preference of its own,
  /// keeps drawing spines exactly as before.
  final double titleScale;

  /// How a covered book draws its spine. [SpineArt.dominantColor] uses the
  /// generated spine in the cover's extracted colour; until that colour has
  /// been extracted it falls back to the cover slice.
  final SpineArt spineArt;

  @override
  Widget build(BuildContext context) {
    final s = style ?? SpineStyle.fromJson(book.spineStyle, title: book.title);
    final cover = coverFile;
    final Widget face;
    // No filesystem call in build: a non-null path means "has a cover". If the
    // file is actually missing (rare orphaned path), Image.file's errorBuilder
    // falls back to the generated spine.
    final dominant = s.coverColor;
    if (cover == null) {
      face = _generatedSpine(s);
    } else if (spineArt == SpineArt.dominantColor && dominant != null) {
      face = _generatedSpine(
        s.withCoverColor(null).recolored(dominant, spineTextColorFor(dominant)),
      );
    } else {
      face = _coverSpine(context, cover, s);
    }
    if (!audio) return face;
    return Stack(
      fit: StackFit.expand,
      children: [
        face,
        const Positioned(
          left: 0,
          right: 0,
          bottom: 4,
          child: Center(child: AudioBadge()),
        ),
      ],
    );
  }

  EdgeInsets get _titlePadding => EdgeInsets.only(
        top: 10,
        bottom: audio ? _audioFoot : 10,
      );

  /// Spine drawn from the left edge of the cover image.
  Widget _coverSpine(BuildContext context, File cover, SpineStyle s) {
    // Decode below full resolution to bound memory, but size the budget by the
    // spine's *height*: BoxFit.cover on a tall, narrow box is height-driven and
    // shows a full-height vertical slice, so a width-based budget would upscale
    // a tiny bitmap and look blurry. LayoutBuilder gives the real on-screen
    // height (the spine size varies: digital shelf vs. zoomed physical view).
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // BoxFit.cover scales the image to fill the tall, narrow spine;
          // centerLeft alignment keeps the cover's left edge visible.
          LayoutBuilder(
            builder: (context, constraints) {
              final h = decodeHeight ??
                  (constraints.maxHeight.isFinite
                      ? constraints.maxHeight
                      : _bookAreaHeight);
              return Image(
                image: CoverImage(
                  cover,
                  height: spineDecodeHeight(h * dpr),
                  version: coverVersionOf(book),
                ),
                fit: BoxFit.cover,
                alignment: Alignment.centerLeft,
                // Keep the previous frame on screen while a new decode runs.
                // Crossing a bucket boundary swaps the provider, and without
                // this the spine goes blank until the new bitmap arrives —
                // which is the flicker this whole arrangement exists to avoid.
                gaplessPlayback: true,
                // Orphaned path: fall back to a plain fill; the shading and
                // title overlays below still render (coverless spine look).
                errorBuilder: (_, _, _) => ColoredBox(color: s.color),
              );
            },
          ),
          // Cylindrical shading: highlight near the left, shade to the right.
          // A strip rather than a gradient, for raster time (gradient_strip).
          const GradientStripBox(strip: _coverShading),
          // Scrim so the title stays readable on any artwork.
          const DecoratedBox(
            decoration: BoxDecoration(color: Color(0x42000000)),
          ),
          if (!bare) Padding(
            padding: _titlePadding,
            child: RotatedBox(
              quarterTurns: 1,
              child: Center(
                // The shadow is drawn once into an image and reused, not
                // blurred again every frame (text_shadow_cache.dart).
                child: CachedTextShadow(
                  shadow: spineTitleShadow,
                  child: Text(
                    book.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13 * titleScale,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _generatedSpine(SpineStyle style) {
    final accent = style.textColor.withValues(alpha: 0.85);
    return GradientStripBox(
      // Subtle left highlight / right shade for a rounded-spine look. A strip
      // rather than a gradient, for raster time (gradient_strip.dart).
      strip: GradientStrip(
        [
          Color.lerp(style.color, Colors.white, 0.18)!,
          style.color,
          Color.lerp(style.color, Colors.black, 0.22)!,
        ],
        const [0.0, 0.35, 1.0],
      ),
      topRadius: 3,
      child: bare ? null : Padding(
        padding: _titlePadding,
        child: Column(
          children: [
            if (style.variant == 1) _band(accent),
            if (style.variant == 2) _label(accent),
            Expanded(
              child: RotatedBox(
                quarterTurns: 1,
                child: Center(
                  child: Text(
                    book.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: style.textColor,
                      fontSize: 13 * titleScale,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              ),
            ),
            if (style.variant == 1) _band(accent),
          ],
        ),
      ),
    );
  }

  Widget _band(Color accent) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
    child: Column(
      children: [
        Container(height: 2, color: accent),
        const SizedBox(height: 2),
        Container(height: 1, color: accent),
      ],
    ),
  );

  Widget _label(Color accent) => Container(
    margin: const EdgeInsets.only(bottom: 6),
    width: 18,
    height: 26,
    decoration: BoxDecoration(
      border: Border.all(color: accent, width: 1.5),
      borderRadius: BorderRadius.circular(2),
    ),
  );
}

/// A single book shown face-out with its front cover — the downloaded cover
/// image if there is one, otherwise a cover generated in the book's spine
/// style. Used when the shelf is in [BookFace.cover] mode.
class BookCover extends StatelessWidget {
  const BookCover({
    super.key,
    required this.book,
    this.onTap,
    this.onLongPress,
    this.selected = false,
    this.coverFile,
    this.audio = false,
    this.scale = 1,
  });

  /// Draws the whole cover larger or smaller; see [shelfScaleFor].
  final double scale;

  final Book book;
  final VoidCallback? onTap;

  /// Whether the book has audio: draws the headphones badge in a corner.
  final bool audio;

  /// Enters selection mode — see [BookSpine.onLongPress].
  final VoidCallback? onLongPress;
  final bool selected;
  final File? coverFile;

  @override
  Widget build(BuildContext context) {
    final label = bookSemanticLabel(book.title, book.subtitle);
    return Semantics(
      // Looked up only for audio: most covers need no localisation here.
      label: audio ? L10n.of(context).shelfBookAudioLabel(label) : label,
      button: onTap != null,
      onTap: onTap,
      excludeSemantics: true,
      // Keyboard-reachable, same reasoning as BookSpine above.
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTap: onLongPress,
        borderRadius: BorderRadius.circular(4),
        child: Tooltip(
          message: book.title,
          waitDuration: const Duration(milliseconds: 600),
          // A Tooltip's default trigger on touch is a long-press, and it wins
          // the gesture arena against the InkWell above it — so with selection
          // mode on, holding a spine showed the title instead of ticking the
          // book. Hover is unaffected (it ignores triggerMode), so the desktop
          // tooltip still works.
          triggerMode: onLongPress != null
              ? TooltipTriggerMode.manual
              : TooltipTriggerMode.longPress,
          child: SizedBox(
            width: _coverWidth * scale,
            height: _bookAreaHeight * scale,
            child: SelectedBookOverlay(
              selected: selected,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: CoverFace(
                  book: book,
                  coverFile: coverFile,
                  audio: audio,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A book's front cover alone, filling its parent: the picture if there is one,
/// otherwise a cover made from its spine colours.
class CoverFace extends StatelessWidget {
  const CoverFace({
    super.key,
    required this.book,
    this.coverFile,
    this.audio = false,
  });

  final Book book;
  final File? coverFile;

  /// Draws the headphones badge in a corner.
  final bool audio;

  @override
  Widget build(BuildContext context) {
    final cover = coverFile;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // A non-null path means "has a cover"; no filesystem call in build. If the
    // file is missing, errorBuilder falls back to the generated one.
    final Widget art = cover != null
        ? Image(
            image: CoverImage(
              cover,
              // By height and not width: a 2:3 cover in a taller box is
              // height-driven, so a width budget would leave it soft. For the
              // largest size a cover is drawn at (shelfScaleFor), so that
              // resizing the window doesn't decode every cover again.
              height: (_bookAreaHeight * maxShelfScale * dpr).round(),
              version: coverVersionOf(book),
            ),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _generatedCover(),
          )
        : _generatedCover();
    if (!audio) return art;
    return Stack(
      fit: StackFit.expand,
      children: [
        art,
        const Positioned(right: 5, bottom: 5, child: AudioBadge()),
      ],
    );
  }

  /// Front cover synthesized from the spine style, for books without art.
  Widget _generatedCover() {
    final style = SpineStyle.fromJson(book.spineStyle, title: book.title);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(style.color, Colors.white, 0.10)!,
            Color.lerp(style.color, Colors.black, 0.15)!,
          ],
        ),
      ),
      padding: const EdgeInsets.all(12),
      child: Center(
        child: Text(
          book.title,
          textAlign: TextAlign.center,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: style.textColor,
            fontSize: 15,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
