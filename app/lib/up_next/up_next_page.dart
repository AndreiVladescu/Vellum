import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/library_repository.dart';
import '../l10n/gen/app_localizations.dart';
import '../shelf/shelf_view.dart' show CoverFace;
import '../widgets/adaptive.dart';
import 'up_next_actions.dart';

/// The whole "Up next" list, to put in order.
///
/// A book is dragged by its handle, or moved from its menu, or with Alt and the
/// arrow keys while it has the focus. The list itself also offers a screen
/// reader the moves as actions on each row.
class UpNextPage extends StatefulWidget {
  const UpNextPage({super.key, required this.repository, required this.onOpen});

  final LibraryRepository repository;
  final void Function(Book book) onOpen;

  @override
  State<UpNextPage> createState() => _UpNextPageState();
}

class _UpNextPageState extends State<UpNextPage> {
  /// Null until the first answer from the database.
  List<Book>? _books;
  late final StreamSubscription<List<Book>> _sub;
  late final _authors = widget.repository.watchAuthorsByBook();

  /// Moves not written yet. The list on screen is ahead of the database while
  /// there are any, so what the database says in between is not shown: the row
  /// just dropped would jump back and forth.
  int _writing = 0;

  /// One per book and not per row, so the focus goes with a book that moves.
  final _focus = <String, FocusNode>{};

  UpNextService get _list => widget.repository.upNext;

  @override
  void initState() {
    super.initState();
    _sub = _list.watchBooks().listen((books) {
      if (_writing == 0) setState(() => _books = books);
    });
  }

  @override
  void dispose() {
    _sub.cancel();
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  Future<void> _move(int from, int to, {bool byKey = false}) async {
    final books = [..._books!];
    if (from == to || to < 0 || to >= books.length) return;
    final book = books.removeAt(from);
    books.insert(to, book);
    setState(() {
      _books = books;
      _writing++;
    });
    if (byKey) _follow(book, to, books.length);
    try {
      await _list.move(book.id, after: to == 0 ? null : books[to - 1].id);
    } finally {
      _writing--;
    }
    if (_writing > 0 || !mounted) return;
    final now = await _list.books();
    if (_writing == 0 && mounted) setState(() => _books = now);
  }

  /// A move from the menu or the keyboard. By book, because the list can have
  /// changed since the menu was opened.
  void _step(Book book, int Function(int at) to) {
    final at = _books!.indexWhere((b) => b.id == book.id);
    if (at >= 0) _move(at, to(at), byKey: true);
  }

  /// Keeps the focus on a book moved without dragging it, and says where it is.
  void _follow(Book book, int index, int total) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus[book.id]?.requestFocus();
    });
    if (!MediaQuery.supportsAnnounceOf(context)) return;
    SemanticsService.sendAnnouncement(
      View.of(context),
      L10n.of(context).upNextMoved(book.title, index + 1, total),
      Directionality.of(context),
    );
  }

  @override
  Widget build(BuildContext context) {
    final books = _books;
    return Scaffold(
      appBar: AppBar(title: Text(L10n.of(context).upNextTitle)),
      body: books == null
          ? const SizedBox.shrink()
          : books.isEmpty
              ? const _Empty()
              : StreamBuilder<Map<String, List<String>>>(
                  stream: _authors,
                  builder: (context, snapshot) =>
                      _rows(context, books, snapshot.data ?? const {}),
                ),
    );
  }

  Widget _rows(
    BuildContext context,
    List<Book> books,
    Map<String, List<String>> authors,
  ) =>
      ReorderableListView.builder(
        buildDefaultDragHandles: false,
        padding: readableInsets(
          context,
          EdgeInsets.only(
            top: 8,
            bottom: 24 + MediaQuery.viewPaddingOf(context).bottom,
          ),
        ),
        itemCount: books.length,
        onReorderItem: _move,
        itemBuilder: (context, i) {
          final book = books[i];
          return CallbackShortcuts(
            key: ValueKey(book.id),
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true):
                  () => _step(book, (at) => at - 1),
              const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true):
                  () => _step(book, (at) => at + 1),
            },
            child: _Row(
              book: book,
              authors: (authors[book.id] ?? const []).join(', '),
              repository: widget.repository,
              focusNode: _focus.putIfAbsent(book.id, FocusNode.new),
              index: i,
              onOpen: () => widget.onOpen(book),
              onMoveFirst: i == 0 ? null : () => _step(book, (_) => 0),
              onMoveUp: i == 0 ? null : () => _step(book, (at) => at - 1),
              onMoveDown: i == books.length - 1
                  ? null
                  : () => _step(book, (at) => at + 1),
              onRemove: () =>
                  removeFromUpNext(context, widget.repository, [book.id]),
            ),
          );
        },
      );
}

class _Row extends StatelessWidget {
  const _Row({
    required this.book,
    required this.authors,
    required this.repository,
    required this.focusNode,
    required this.index,
    required this.onOpen,
    required this.onMoveFirst,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onRemove,
  });

  final Book book;
  final String authors;
  final LibraryRepository repository;
  final FocusNode focusNode;
  final int index;
  final VoidCallback onOpen;

  /// Null for a move that would change nothing.
  final VoidCallback? onMoveFirst;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    PopupMenuItem<VoidCallback> item(
            IconData icon, String label, VoidCallback? action) =>
        PopupMenuItem(
          value: action,
          enabled: action != null,
          child: Row(
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: 12),
              Flexible(child: Text(label)),
            ],
          ),
        );
    return ListTile(
      focusNode: focusNode,
      contentPadding: const EdgeInsets.only(left: 4, right: 8),
      minVerticalPadding: 8,
      horizontalTitleGap: 12,
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // For the hand only: with a keyboard or a screen reader the menu and
          // the row's own actions do the same.
          ExcludeSemantics(
            child: ReorderableDragStartListener(
              index: index,
              child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: SizedBox(
                  width: 44,
                  height: 56,
                  child:
                      Icon(Icons.drag_handle, color: scheme.onSurfaceVariant),
                ),
              ),
            ),
          ),
          ExcludeSemantics(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: SizedBox(
                width: 38,
                height: 56,
                // Laid out at the size it has on the shelf and shrunk, so a
                // cover made from the title keeps its proportions.
                child: FittedBox(
                  child: SizedBox(
                    width: 134,
                    height: 197,
                    child: CoverFace(
                      book: book,
                      coverFile: repository.coverFileOf(book),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      title: Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: authors.isEmpty
          ? null
          : Text(authors, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: onOpen,
      trailing: PopupMenuButton<VoidCallback>(
        tooltip: l10n.upNextOptions(book.title),
        onSelected: (action) => action(),
        itemBuilder: (context) => [
          item(Icons.vertical_align_top, l10n.upNextMoveFirst,
              onMoveFirst),
          item(Icons.arrow_upward, l10n.upNextMoveUp, onMoveUp),
          item(Icons.arrow_downward, l10n.upNextMoveDown, onMoveDown),
          item(Icons.playlist_remove, l10n.upNextRemove, onRemove),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.low_priority,
              size: 56,
              color: theme.colorScheme.primary.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 16),
            Text(l10n.upNextEmptyTitle, style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              l10n.upNextEmptyBody,
              textAlign: TextAlign.center,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
