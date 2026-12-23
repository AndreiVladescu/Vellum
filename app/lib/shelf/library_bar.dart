import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/reading_status.dart';
import '../l10n/gen/app_localizations.dart';
import '../l10n/labels.dart';
import '../settings/shelf_group_by.dart';
import '../settings/shelf_sort.dart';
import '../widgets/bottom_bar.dart';
import '../widgets/page_insets.dart';

/// The main screen's one bar: everything that isn't a book.
///
/// One row where there is room and two where there isn't (a phone, a narrow
/// window). The words shrink to icons before anything is dropped, and nothing
/// is ever reachable at one width and not at another.
class LibraryBar extends StatelessWidget {
  const LibraryBar({
    super.key,
    required this.tab,
    required this.onTab,
    required this.shelves,
    required this.activeShelf,
    required this.onShelf,
    required this.onShelfOptions,
    required this.onNewShelf,
    required this.searchController,
    required this.searchFocus,
    required this.searchOpen,
    required this.onOpenSearch,
    required this.onCloseSearch,
    required this.onQueryChanged,
    required this.onPalette,
    required this.paletteTooltip,
    required this.status,
    required this.onStatus,
    required this.genres,
    required this.genre,
    required this.onGenre,
    required this.hasAudio,
    required this.audioOnly,
    required this.onAudioOnly,
    required this.sort,
    required this.onSort,
    required this.groupBy,
    required this.onGroupBy,
    required this.notifications,
    required this.onScan,
    required this.onAdd,
    required this.onNewLibrary,
  });

  /// 0 the shelf, 1 the physical libraries.
  final int tab;
  final ValueChanged<int> onTab;

  final List<Shelf> shelves;

  /// Null for the whole library.
  final Shelf? activeShelf;
  final ValueChanged<Shelf?> onShelf;

  /// Rename, share or delete a shelf.
  final ValueChanged<Shelf> onShelfOptions;
  final VoidCallback onNewShelf;

  final TextEditingController searchController;
  final FocusNode searchFocus;

  /// On two rows the search field takes the place of the filters while it is
  /// in use; this is whether it is.
  final bool searchOpen;
  final VoidCallback onOpenSearch;
  final VoidCallback onCloseSearch;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onPalette;
  final String paletteTooltip;

  final ReadingStatus? status;
  final ValueChanged<ReadingStatus?> onStatus;

  final List<String> genres;
  final String? genre;
  final ValueChanged<String?> onGenre;

  /// Whether there is audio to filter to.
  final bool hasAudio;
  final bool audioOnly;
  final ValueChanged<bool> onAudioOnly;

  final ShelfSort sort;
  final ValueChanged<ShelfSort> onSort;
  final ShelfGroupBy groupBy;
  final ValueChanged<ShelfGroupBy> onGroupBy;

  /// The bell, which hides itself when there is nothing to show.
  final Widget notifications;
  final VoidCallback onScan;
  final VoidCallback onAdd;
  final VoidCallback onNewLibrary;

  static const _rowHeight = 52.0;

  /// The window's width in units of normal-sized text: at twice the text size
  /// a window holds half as many words.
  static double _room(BuildContext context) =>
      MediaQuery.sizeOf(context).width /
      (MediaQuery.textScalerOf(context).scale(100) / 100);

  static bool _oneRow(BuildContext context) => _room(context) >= 1120;

  /// The bar's height at rest, for sizing what is above it.
  static double heightFor(BuildContext context) =>
      _oneRow(context) ? BottomBar.height : 2 * _rowHeight;

  @override
  Widget build(BuildContext context) {
    if (tab != 0) return BottomBarSurface(child: _sectionsRow(context));
    if (_oneRow(context)) {
      return BottomBarSurface(
        child: _oneRowBar(context, words: _room(context) >= 1640),
      );
    }
    // The keyboard covers the bottom of the window, and Scaffold doesn't lift
    // its bottom bar above it, so the bar makes room itself. The section
    // buttons step aside meanwhile: there is little enough screen left.
    final keyboard = keyboardInset(context);
    return BottomBarSurface(
      child: Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: _rowHeight),
              child: searchOpen ? _searchRow(context) : _filtersRow(context),
            ),
            if (keyboard == 0)
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _rowHeight),
                child: _sectionsRow(context),
              ),
          ],
        ),
      ),
    );
  }

  // ---- One row -------------------------------------------------------------

  Widget _oneRowBar(BuildContext context, {required bool words}) {
    final l10n = L10n.of(context);
    return Row(
      children: [
        _menuButton(),
        const BarSeparator(),
        ..._sections(l10n),
        const BarSeparator(),
        _shelfMenu(l10n),
        const SizedBox(width: 8),
        Expanded(child: _searchField(context)),
        const SizedBox(width: 8),
        _statusMenu(l10n, compact: !words),
        _genreMenu(l10n, compact: !words, withAudio: false),
        if (hasAudio || audioOnly)
          BarAction(
            icon: Icons.headphones,
            label: l10n.shelfFilterAudiobooks,
            compact: !words,
            selected: audioOnly,
            onPressed: () => onAudioOnly(!audioOnly),
          ),
        const BarSeparator(),
        _sortMenu(l10n, compact: !words, withGroups: false),
        _BarMenu(
          icon: groupBy == ShelfGroupBy.none
              ? Icons.view_agenda_outlined
              : Icons.view_agenda,
          label: groupBy == ShelfGroupBy.none
              ? l10n.barNotGrouped
              : groupBy.labelOf(l10n),
          tooltip: l10n.groupBy,
          compact: !words,
          items: _groupItems(l10n),
        ),
        if (words) const SizedBox(width: 24),
        notifications,
        BarAction(
          icon: Icons.barcode_reader,
          label: l10n.barScan,
          tooltip: l10n.scanBarcode,
          compact: !words,
          onPressed: onScan,
        ),
        const SizedBox(width: 4),
        _PrimaryAction(label: l10n.addBook, onPressed: onAdd),
      ],
    );
  }

  // ---- Two rows ------------------------------------------------------------

  Widget _filtersRow(BuildContext context) {
    final l10n = L10n.of(context);
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: _shelfMenu(l10n),
          ),
        ),
        BarAction(
          icon: Icons.search,
          label: l10n.search,
          compact: true,
          onPressed: onOpenSearch,
        ),
        _statusMenu(l10n, compact: true),
        _genreMenu(l10n, compact: true, withAudio: hasAudio || audioOnly),
        _sortMenu(l10n, compact: true, withGroups: true),
        notifications,
      ],
    );
  }

  Widget _searchRow(BuildContext context) => Row(
        children: [
          Expanded(child: _searchField(context)),
          BarAction(
            icon: Icons.close,
            label: L10n.of(context).barCloseSearch,
            compact: true,
            onPressed: onCloseSearch,
          ),
        ],
      );

  /// Where you are in the app, and the way to add to it. The only row the
  /// physical libraries need.
  Widget _sectionsRow(BuildContext context) {
    final l10n = L10n.of(context);
    final roomy = _room(context) >= 400;
    return Row(
      children: [
        Expanded(
          // Scrolls rather than overflowing at the largest text sizes.
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [_menuButton(), ..._sections(l10n)]),
          ),
        ),
        if (tab == 0) ...[
          BarAction(
            icon: Icons.barcode_reader,
            label: l10n.scanBarcode,
            compact: true,
            onPressed: onScan,
          ),
          const SizedBox(width: 4),
          _PrimaryAction(
            label: l10n.barAdd,
            tooltip: l10n.addBook,
            compact: !roomy,
            onPressed: onAdd,
          ),
        ] else
          _PrimaryAction(
            label: l10n.newLibrary,
            compact: !roomy,
            onPressed: onNewLibrary,
          ),
      ],
    );
  }

  // ---- The parts -----------------------------------------------------------

  Widget _menuButton() => Builder(
        // Its own context, below the Scaffold whose drawer it opens.
        builder: (context) => BarAction(
          icon: Icons.menu,
          label: MaterialLocalizations.of(context).openAppDrawerTooltip,
          compact: true,
          onPressed: () => Scaffold.of(context).openDrawer(),
        ),
      );

  List<Widget> _sections(L10n l10n) => [
        BarAction(
          icon: tab == 0 ? Icons.menu_book : Icons.menu_book_outlined,
          label: l10n.shelfTab,
          selected: tab == 0,
          onPressed: () => onTab(0),
        ),
        const SizedBox(width: 4),
        BarAction(
          icon: tab == 1 ? Icons.grid_view_rounded : Icons.grid_view_outlined,
          label: l10n.physicalTab,
          selected: tab == 1,
          onPressed: () => onTab(1),
        ),
      ];

  Widget _searchField(BuildContext context) {
    final l10n = L10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    return TextField(
      controller: searchController,
      focusNode: searchFocus,
      onChanged: onQueryChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: l10n.searchHint,
        isDense: true,
        filled: true,
        fillColor: scheme.surface,
        contentPadding: const EdgeInsets.symmetric(vertical: 10),
        prefixIcon: const Icon(Icons.search, size: 20),
        prefixIconConstraints: const BoxConstraints(minWidth: 40),
        suffixIcon: IconButton(
          icon: const Icon(Icons.keyboard_command_key, size: 18),
          tooltip: paletteTooltip,
          // As tall as the field: the usual 48 would make the field taller.
          style: IconButton.styleFrom(
            minimumSize: const Size(44, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: onPalette,
        ),
        suffixIconConstraints: const BoxConstraints(minWidth: 44, maxHeight: 40),
      ),
    );
  }

  Widget _shelfMenu(L10n l10n) => _BarMenu(
        icon: Icons.shelves,
        label: activeShelf?.name ?? l10n.shelfAllBooks,
        tooltip: l10n.shelfMenuTooltip,
        items: [
          _choice<Shelf>(l10n.shelfAllBooks, null, activeShelf, onShelf),
          for (final shelf in shelves)
            Row(
              children: [
                Expanded(
                  child: _choice<String>(shelf.name, shelf.id, activeShelf?.id,
                      (_) => onShelf(shelf)),
                ),
                Builder(
                  builder: (context) => IconButton(
                    icon: const Icon(Icons.more_vert, size: 20),
                    tooltip: l10n.shelfOptions,
                    onPressed: () {
                      MenuController.maybeOf(context)?.close();
                      onShelfOptions(shelf);
                    },
                  ),
                ),
              ],
            ),
          const Divider(height: 8),
          MenuItemButton(
            leadingIcon: const Icon(Icons.add, size: 20),
            onPressed: onNewShelf,
            child: Text(l10n.shelfNew),
          ),
        ],
      );

  Widget _statusMenu(L10n l10n, {required bool compact}) => _BarMenu(
        icon: status == null ? Icons.bookmark_border : Icons.bookmark,
        label: status?.labelOf(l10n) ?? l10n.barStatus,
        tooltip: l10n.filterByStatus,
        compact: compact,
        selected: status != null,
        items: [
          _choice<ReadingStatus>(l10n.anyStatus, null, status, onStatus),
          // Owned states only: "wishlist" isn't a reading status and has its
          // own view (plan 5 #21a).
          for (final s in ReadingStatus.ownedStates)
            _choice(s.labelOf(l10n), s, status, onStatus),
        ],
      );

  /// On a phone the audiobooks filter sits at the top of this one.
  Widget _genreMenu(
    L10n l10n, {
    required bool compact,
    required bool withAudio,
  }) =>
      _BarMenu(
        icon: genre == null ? Icons.filter_alt_outlined : Icons.filter_alt,
        label: genre ?? l10n.barGenre,
        tooltip: withAudio ? l10n.barGenreAndAudio : l10n.filterByGenre,
        compact: compact,
        selected: genre != null || (withAudio && audioOnly),
        items: [
          if (withAudio) ...[
            CheckboxMenuButton(
              value: audioOnly,
              onChanged: (v) => onAudioOnly(v ?? false),
              child: Text(l10n.shelfFilterAudiobooks),
            ),
            const Divider(height: 8),
          ],
          if (genres.isEmpty)
            MenuItemButton(child: Text(l10n.noGenresYet))
          else ...[
            _choice<String>(l10n.allGenres, null, genre, onGenre),
            for (final g in genres) _choice(g, g, genre, onGenre),
          ],
        ],
      );

  /// On a phone the grouping sits below the sorting in this one.
  Widget _sortMenu(
    L10n l10n, {
    required bool compact,
    required bool withGroups,
  }) =>
      _BarMenu(
        icon: Icons.sort,
        label: sort.labelOf(l10n),
        tooltip: withGroups ? l10n.barSortAndGroup : l10n.sort,
        compact: compact,
        selected: withGroups && groupBy != ShelfGroupBy.none,
        items: [
          for (final s in ShelfSort.values)
            _choice(l10n.sortBy(s.labelOf(l10n).toLowerCase()), s, sort,
                (v) => onSort(v!)),
          if (withGroups) ...[
            const Divider(height: 8),
            Builder(
              builder: (context) => Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                child: Text(
                  l10n.groupBy,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ),
            ),
            ..._groupItems(l10n),
          ],
        ],
      );

  List<Widget> _groupItems(L10n l10n) => [
        for (final g in ShelfGroupBy.values)
          _choice(g.labelOf(l10n), g, groupBy, (v) => onGroupBy(v!)),
      ];

  static Widget _choice<T>(
    String label,
    T? value,
    T? current,
    ValueChanged<T?> onChanged,
  ) =>
      RadioMenuButton<T?>(
        value: value,
        groupValue: current,
        onChanged: onChanged,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );
}

/// A button on the bar that opens a menu above it.
class _BarMenu extends StatelessWidget {
  const _BarMenu({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.items,
    this.compact = false,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final List<Widget> items;
  final bool compact;
  final bool selected;

  @override
  Widget build(BuildContext context) => MenuAnchor(
        menuChildren: items,
        // MenuAnchor opens upwards by itself when there is no room below.
        builder: (context, controller, _) => ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 220),
          child: BarAction(
            icon: icon,
            label: label,
            tooltip: tooltip,
            compact: compact,
            selected: selected,
            opensMenu: true,
            onPressed: () =>
                controller.isOpen ? controller.close() : controller.open(),
          ),
        ),
      );
}

/// The one filled button on the bar.
class _PrimaryAction extends StatelessWidget {
  const _PrimaryAction({
    required this.label,
    required this.onPressed,
    this.tooltip,
    this.compact = false,
  });

  final String label;
  final String? tooltip;
  final VoidCallback onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final style = FilledButton.styleFrom(
      minimumSize: const Size(44, 40),
      padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 14),
    );
    final button = compact
        ? FilledButton(
            onPressed: onPressed,
            style: style,
            child: Icon(Icons.add, semanticLabel: tooltip ?? label),
          )
        : FilledButton.icon(
            onPressed: onPressed,
            style: style,
            icon: const Icon(Icons.add, size: 20),
            label: Text(label, maxLines: 1),
          );
    final message = tooltip ?? (compact ? label : null);
    return message == null ? button : Tooltip(message: message, child: button);
  }
}
