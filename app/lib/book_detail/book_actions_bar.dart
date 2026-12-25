import 'package:material_ui/material_ui.dart';

import '../audio/audio_formats.dart';
import '../audio/player_page.dart';
import '../data/database.dart';
import '../data/library_repository.dart';
import '../l10n/gen/app_localizations.dart';
import '../widgets/adaptive.dart';
import '../widgets/page_bar.dart';
import 'read_button.dart';

/// One thing to do with a book, as it is shown on the bar or under More.
class BookAction {
  const BookAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.tooltip,
    this.selected = false,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  /// The full sentence, when [label] is a short form of it.
  final String? tooltip;

  /// Marked on the bar as something that is on for this book.
  final bool selected;
  final bool destructive;
}

/// Everything you can do with a book, along the top of its page.
///
/// Three shapes, by how much fits: every action with its name; on a smaller
/// window the same actions as icons; on a phone Read, [main] and a More menu
/// that holds the rest.
class BookActionsBar extends StatelessWidget {
  const BookActionsBar({
    super.key,
    required this.book,
    required this.repository,
    required this.back,
    required this.main,
    required this.others,
    required this.more,
    required this.trash,
  });

  final Book book;
  final LibraryRepository repository;
  final BookAction back;

  /// The most used actions: on the bar at every size.
  final List<BookAction> main;

  /// On the bar in a wide window, under More on a phone.
  final List<BookAction> others;

  /// Always under More. With none, a wide window has no More button.
  final List<BookAction> more;
  final BookAction trash;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<BookFile>>(
      stream: repository.watchFilesOf(book.id),
      builder: (context, snapshot) {
        final files = snapshot.data ?? const <BookFile>[];
        return LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            if (width < wideFrom) return _phone(context);
            return _wide(context, named: _namesFit(context, width, files));
          },
        );
      },
    );
  }

  List<Widget> get _reading => [
        ReadButton(book: book, repository: repository),
        // Beside Read, not instead of it: a book can hold text and audio at
        // once, each with its own place (docs/AUDIOBOOKS.md §3).
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: ListenButton(book: book, repository: repository),
        ),
      ];

  Widget _phone(BuildContext context) => PageBar(
        trailing: [
          _MoreMenu(actions: [...others, ...more, trash]),
        ],
        children: [
          _button(back, compact: true),
          const SizedBox(width: 4),
          ..._reading,
          for (final action in main) _button(action, compact: true),
        ],
      );

  Widget _wide(BuildContext context, {required bool named}) {
    final menu = [
      if (more.isNotEmpty) _MoreMenu(actions: more, compact: !named),
    ];
    return PageBar(
      trailing: [
        // Among the others when all of them are in sight; pinned when the
        // rest might have to scroll.
        if (!named) ...menu,
        _button(trash, compact: !named),
      ],
      children: [
        _button(back),
        const BarSeparator(),
        ..._reading,
        const BarSeparator(),
        for (final action in [...main, ...others])
          _button(action, compact: !named),
        if (named) ...menu,
      ],
    );
  }

  static Widget _button(BookAction action, {bool compact = false}) => BarAction(
        icon: action.icon,
        label: action.label,
        tooltip: action.tooltip,
        onPressed: action.onPressed,
        compact: compact,
        selected: action.selected,
        destructive: action.destructive,
      );

  /// Whether every action fits in [width] with its name beside it. Measured
  /// rather than guessed from the window: names are longer in some languages
  /// and grow with the text size.
  bool _namesFit(BuildContext context, double width, List<BookFile> files) {
    final l10n = L10n.of(context);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    double named(String name) {
      painter
        ..text = TextSpan(
          text: name,
          style: Theme.of(context).textTheme.labelLarge,
        )
        ..layout();
      return painter.width + 48; // the icon, the gap and the padding
    }

    var needed = 60.0; // the bar's padding and the two separators
    for (final action in [back, ...main, ...others, trash]) {
      needed += named(action.label);
    }
    if (more.isNotEmpty) needed += named(l10n.detailMore);
    // Filled buttons have wider padding, and an icon button follows Read.
    needed += named(ReadButton.labelFor(book, l10n)) + 24;
    if (files.isNotEmpty) needed += 56;
    if (files.any((f) => isAudioFormat(f.format))) {
      needed += named(l10n.listenResume('00:00:00')) + 24;
    }
    painter.dispose();
    return needed <= width;
  }
}

/// The More button and its menu.
class _MoreMenu extends StatelessWidget {
  const _MoreMenu({required this.actions, this.compact = true});

  final List<BookAction> actions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final error = Theme.of(context).colorScheme.error;
    return MenuAnchor(
      menuChildren: [
        for (final action in actions)
          MenuItemButton(
            leadingIcon: Icon(action.icon),
            style: action.destructive
                ? MenuItemButton.styleFrom(
                    foregroundColor: error,
                    iconColor: error,
                  )
                : null,
            onPressed: action.onPressed,
            // The menu has room for the whole sentence.
            child: Text(action.tooltip ?? action.label),
          ),
      ],
      builder: (context, menu, _) => BarAction(
        icon: Icons.more_horiz,
        label: L10n.of(context).detailMore,
        compact: compact,
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
      ),
    );
  }
}
