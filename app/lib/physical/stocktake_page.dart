import 'package:material_ui/material_ui.dart';
import '../widgets/page_insets.dart';

import '../data/database.dart';
import '../data/library_repository.dart';
import '../l10n/gen/app_localizations.dart';
import 'photo/photo_parts.dart' show pickOneBook;
import 'stocktake.dart';

/// Removes a placement the shelf says isn't there, after asking. The one
/// destructive action offered, and only per row — a stocktake that bulk-deleted
/// "missing" books would be a very effective way to lose a map. With a copy that
/// is lent out its loan goes too, so the question names who has it.
///
/// True when it was removed.
Future<bool> removeFromMap(
  BuildContext context,
  LibraryRepository repository,
  PlacedBook entry,
) async {
  final loan = await repository.physical.activeLoanOf(entry.placement.copyId);
  if (!context.mounted) return false;
  final l10n = L10n.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(loan == null
          ? l10n.stocktakeRemoveTitle(entry.book.title)
          : l10n.roomRemoveLentTitle(entry.book.title)),
      content: Text(loan == null
          ? l10n.stocktakeRemoveBody
          : l10n.roomRemoveLentBody(loan.borrower)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(l10n.stocktakeRemove),
        ),
      ],
    ),
  );
  if (confirmed != true) return false;
  final layout = repository.layout;
  final room = entry.placement.environmentId;
  await layout.recordStep(room, () async {
    await layout.removePlacement(entry.placement);
    await layout.settleRoom(room);
  });
  return true;
}

/// A book that should be here and isn't, with what can be done about it. The
/// button goes under a title that needs the whole line.
class NotHereTile extends StatelessWidget {
  const NotHereTile({
    super.key,
    required this.title,
    required this.icon,
    required this.onRemove,
    this.note,
  });

  final String title;
  final Widget icon;
  final String? note;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      leading: icon,
      title: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title),
              if (note case final note?)
                Text(note,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
          TextButton(
            onPressed: onRemove,
            child: Text(L10n.of(context).stocktakeRemoveFromMap),
          ),
        ],
      ),
    );
  }
}

/// Walk a shelf and check it against the map (plan 5 #30).
///
/// Two phases, deliberately: **counting** (tick what you can see, which is all
/// you can do with a book in your hand) and then the **report**. Nothing is
/// written until the report, and even then only when the user picks an action —
/// this reconciles the map against reality, it does not quietly rewrite either.
class StocktakePage extends StatefulWidget {
  const StocktakePage({
    super.key,
    required this.repository,
    required this.environmentId,
    required this.scopeLabel,
    this.shelfId,
  });

  final LibraryRepository repository;
  final String environmentId;

  /// What is being counted, for the title: a room name or a shelf label.
  final String scopeLabel;

  /// Null counts the whole room; otherwise just this shelf.
  final String? shelfId;

  @override
  State<StocktakePage> createState() => _StocktakePageState();
}

class _StocktakePageState extends State<StocktakePage> {
  List<PlacedBook> _scope = const [];
  List<Book> _library = const [];
  Map<String, String> _elsewhere = const {};
  Map<String, String> _borrowers = const {};

  /// Books somebody found here that the map does not have here.
  final _others = <Book>[];
  final _found = <String>{};
  bool _loading = true;
  StocktakeResult? _result;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = widget.repository;
    final placed = await repo.layout.watchPlacedBooks(widget.environmentId).first;
    final shelves = await repo.layout.watchShelves(widget.environmentId).first;
    final scope = widget.shelfId == null
        ? placed
        : onShelf(shelfId: widget.shelfId!, placed: placed, shelves: shelves);
    final library = await repo.watchAllBooks().first;
    final borrowers = await repo.physical.borrowers();
    if (!mounted) return;
    setState(() {
      _borrowers = borrowers;
      _scope = scope;
      _library = library;
      _loading = false;
    });
  }

  /// Where else the map thinks a book is, for the "unexpected" list. Resolved
  /// once at report time rather than per row: it costs a query per book, and
  /// only the handful that turned up unexpectedly need it.
  Future<void> _finish() async {
    final unexpectedIds = _found.where(
      (id) => !_scope.any((p) => p.book.id == id),
    );
    final elsewhere = <String, String>{};
    for (final id in unexpectedIds) {
      final sightings = await widget.repository.layout.sightingsOf(id);
      if (sightings.isNotEmpty) elsewhere[id] = sightings.first.display;
    }
    if (!mounted) return;
    setState(() {
      _elsewhere = elsewhere;
      _result = reconcile(
        placed: _scope,
        foundBookIds: _found,
        library: _library,
        locationOf: (id) => _elsewhere[id],
        borrowers: _borrowers,
      );
    });
  }

  /// Ticks a book that is on the shelf and not in the list.
  Future<void> _addOther() async {
    final book = await pickOneBook(context, widget.repository);
    if (book == null || !mounted) return;
    setState(() {
      _found.add(book.id);
      if (_scope.any((p) => p.book.id == book.id) ||
          _others.any((b) => b.id == book.id)) {
        return;
      }
      _others.add(book);
      // Added to the library while this page was open.
      if (!_library.any((b) => b.id == book.id)) _library = [..._library, book];
    });
  }

  Future<void> _removePlacement(PlacedBook entry) async {
    if (!await removeFromMap(context, widget.repository, entry)) return;
    if (!mounted) return;
    setState(() {
      _scope = [
        for (final e in _scope)
          if (e.placement.id != entry.placement.id) e,
      ];
    });
    await _finish();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final result = _result;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.stocktakeTitle(widget.scopeLabel)),
        actions: [
          if (result == null && !_loading)
            TextButton(
              onPressed: _finish,
              child: Text(l10n.stocktakeFinish),
            ),
          if (result != null)
            TextButton(
              onPressed: () => setState(() => _result = null),
              child: Text(l10n.stocktakeBackToList),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : result != null
              ? _report(result)
              : _checklist(),
    );
  }

  Widget _checklist() {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    // Deduplicated by book: two copies of one title are one line to tick, which
    // is what the person holding the book can actually answer.
    final byBook = <String, PlacedBook>{};
    final lentTo = <String, String>{};
    for (final entry in _scope) {
      final borrower = _borrowers[entry.placement.copyId];
      if (borrower != null) {
        lentTo[entry.book.id] = borrower;
      }
      byBook.putIfAbsent(entry.book.id, () => entry);
    }
    // One copy at home is one that can be found.
    for (final entry in _scope) {
      if (!_borrowers.containsKey(entry.placement.copyId)) {
        lentTo.remove(entry.book.id);
      }
    }
    final rows = [for (final entry in byBook.values) entry.book]..sort((a, b) =>
        a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    // What is lent out can't be seen, so it isn't waited for.
    final here = [
      for (final book in rows)
        if (!lentTo.containsKey(book.id) || _found.contains(book.id)) book.id,
    ];
    return ListView(
      padding: pageInsets(context, EdgeInsets.zero),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            rows.isEmpty
                ? l10n.stocktakeNothingHere
                : l10n.stocktakeTickPrompt(
                    here.where(_found.contains).length, here.length),
            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        for (final book in rows)
          _tick(book, switch (lentTo[book.id]) {
            final borrower? => l10n.stocktakeLentTo(borrower),
            _ => book.subtitle,
          }),
        ListTile(
          leading: const Icon(Icons.add),
          title: Text(l10n.stocktakeOther),
          subtitle: Text(l10n.stocktakeOtherNote),
          onTap: _addOther,
        ),
        for (final book in _others) _tick(book, book.subtitle),
      ],
    );
  }

  Widget _tick(Book book, String? note) => CheckboxListTile(
        value: _found.contains(book.id),
        onChanged: (on) => setState(() {
          if (on ?? false) {
            _found.add(book.id);
          } else {
            _found.remove(book.id);
          }
        }),
        title: Text(book.title),
        subtitle: note == null ? null : Text(note),
      );

  Widget _report(StocktakeResult result) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    if (result.isClean) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.verified_outlined,
                  size: 56, color: theme.colorScheme.primary),
              const SizedBox(height: 16),
              Text(l10n.stocktakeAllMatch, style: theme.textTheme.titleMedium),
              const SizedBox(height: 6),
              Text(
                l10n.stocktakeAllMatchBody(result.confirmed.length),
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: pageInsets(context, EdgeInsets.zero),
      children: [
        if (result.missing.isNotEmpty) ...[
          _Header(
            l10n.stocktakeMissing(result.missing.length),
            l10n.stocktakeMissingNote,
          ),
          for (final entry in result.missing)
            NotHereTile(
              icon: Icon(Icons.help_outline, color: theme.colorScheme.error),
              title: entry.book.title,
              onRemove: () => _removePlacement(entry),
            ),
        ],
        if (result.lent.isNotEmpty) ...[
          _Header(l10n.stocktakeLent(result.lent.length), ''),
          for (final (:entry, :borrower) in result.lent)
            NotHereTile(
              icon: const Icon(Icons.outbox_outlined),
              title: entry.book.title,
              note: l10n.stocktakeLentTo(borrower),
              onRemove: () => _removePlacement(entry),
            ),
        ],
        if (result.unexpected.isNotEmpty) ...[
          _Header(
            l10n.stocktakeUnexpected(result.unexpected.length),
            l10n.stocktakeUnexpectedNote,
          ),
          for (final entry in result.unexpected)
            ListTile(
              leading: const Icon(Icons.new_releases_outlined),
              title: Text(entry.book.title),
              subtitle: Text(entry.isUnplaced
                  ? l10n.stocktakeUnplaced
                  : l10n.stocktakePlacedIn(entry.placedElsewhere!)),
            ),
        ],
        if (result.confirmed.isNotEmpty)
          _Header(l10n.stocktakeConfirmed(result.confirmed.length), ''),
        for (final entry in result.confirmed)
          ListTile(
            dense: true,
            leading: const Icon(Icons.check, size: 18),
            title: Text(entry.book.title),
          ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.title, this.subtitle);

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: theme.textTheme.titleSmall
                  ?.copyWith(color: theme.colorScheme.primary)),
          if (subtitle.isNotEmpty)
            Text(subtitle,
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}
