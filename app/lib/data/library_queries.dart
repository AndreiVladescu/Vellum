import 'dart:async';

import 'package:drift/drift.dart';

import '../settings/shelf_sort.dart';
import 'book_predicates.dart';
import 'database.dart';
import 'smart_rules.dart';
import 'up_next_service.dart';

/// One shelf row's worth of data, denormalised once in the data layer so the
/// shelf never has to look authors/genres up per book.
class LibraryEntry {
  const LibraryEntry({
    required this.book,
    required this.authors,
    required this.genres,
    required this.hasFile,
    this.seriesName,
    this.audioMs,
  });

  final Book book;
  /// The series' display name (not lowercased), for grouping the shelf by
  /// series. Null when the book is in none.
  final String? seriesName;
  final List<String> authors; // ordered by book_authors.position
  final List<String> genres;
  final bool hasFile;

  /// Total length of the book's audio parts in milliseconds, or null when it
  /// has no audio at all. Zero means audio whose durations are not known yet,
  /// so [hasAudio] is the test and this is only a size (spine thickness).
  final int? audioMs;

  /// Whether there is anything to listen to: what the headphones badge and the
  /// Audiobooks filter mean. A book with text *and* audio has both.
  bool get hasAudio => audioMs != null;
}

/// One snapshot of everything the shelf UI needs: already filtered and
/// sorted, so `build()` does no per-frame work over the library.
class LibraryView {
  const LibraryView({
    required this.entries,
    required this.shelves,
    required this.allGenres,
    required this.scopeEmpty,
    this.upNext = const [],
  });

  final List<LibraryEntry> entries; // already filtered + sorted

  /// Ids of the books in "Up next", in the reader's order. The whole list, not
  /// only what [entries] holds.
  final List<String> upNext;
  final List<Shelf> shelves;
  final List<String> allGenres; // for the facet menu

  /// True when the *unfiltered* scope (the whole library, or the selected
  /// shelf) has no books at all — as opposed to [entries] being empty because
  /// a search/genre filter matched nothing. The shelf UI shows a different
  /// message for each case.
  final bool scopeEmpty;

  static const empty = LibraryView(
    entries: [],
    shelves: [],
    allGenres: [],
    scopeEmpty: true,
  );
}

/// The library's read/watch side — the multi-table streams the shelf UI
/// consumes. Split out of `LibraryRepository` (plan 5 §A10) so it can be
/// tested and extended (§A1's view-model, §A2's search) in isolation from the
/// write-side services.
class LibraryQueries {
  LibraryQueries(this.db)
      : _where = BookPredicates(db),
        _authorsByBook = _Cached(() => _rawAuthorsByBook(db)),
        _genresByBook = _Cached(() => _rawGenresByBook(db)),
        _shelvesOrdered = _Cached(() => _rawShelvesOrdered(db)),
        _allGenreNames = _Cached(() => _rawAllGenreNames(db)),
        _upNext = _Cached(() => UpNextService(db).watchIds());

  final VellumDatabase db;
  final BookPredicates _where;

  // watchLibrary() is called fresh in main.dart's build() (a new stream
  // object per debounced keystroke) — these four don't depend on
  // query/genre/sort/shelfId at all, so caching them means a rebuild only
  // re-runs the one query that's actually parameter-dependent
  // (_watchFilteredSortedBooks) instead of all six. Measured: without this,
  // 20 fresh watchLibrary() subscriptions on a 1k-book library cost ~294ms —
  // *worse* than the Dart implementation #A1 replaced — vs ~40ms cached. See
  // docs/PERFORMANCE.md.
  final _Cached<Map<String, List<String>>> _authorsByBook;
  final _Cached<Map<String, List<String>>> _genresByBook;
  final _Cached<List<Shelf>> _shelvesOrdered;
  final _Cached<List<String>> _allGenreNames;
  final _Cached<List<String>> _upNext;

  /// Whether the library has any audio at all, live. Decides whether the shelf
  /// offers the Audiobooks filter: a library with no audiobooks has no use for
  /// it, and the chip row is crowded enough.
  Stream<bool> watchHasAudio() => db
      .customSelect(
        'SELECT EXISTS(SELECT 1 FROM book_files af JOIN books b '
        'ON b.id = af.book_id WHERE b.deleted_at IS NULL '
        'AND af.format IN ($audioFormatsSql)) AS has',
        readsFrom: {db.bookFiles, db.books},
      )
      .watchSingle()
      .map((row) => row.read<bool>('has'))
      .distinct();

  /// The languages of the books in the library, as codes.
  Future<List<String>> languagesInUse() => db
      .customSelect(
        'SELECT DISTINCT language AS code FROM books '
        "WHERE ${BookPredicates.owned} AND language <> ''",
      )
      .map((row) => row.read<String>('code'))
      .get();

  /// All books, alphabetically — reactive: the shelf UI rebuilds on changes.
  Stream<List<Book>> watchAllBooks() => db.watchAllBooks();

  /// What is waiting to be pushed to the server, live, by the "What syncs"
  /// switch that covers it (`SyncScope`'s field names). A part with nothing
  /// waiting is absent. The value, `count@latest change`, moves whenever there
  /// is something new to send. Drives the background auto-push.
  ///
  /// The conditions are the push's own (`SyncService._push`): a row it would
  /// pass over must not be counted. Trashed books and books kept on this
  /// device are not sent (plan 5 #52), nor are their copies, loans and photos;
  /// a status or a place in "Up next" waits for its book. The profile is not
  /// here: it goes with a full sync, not with a push.
  Stream<Map<String, String>> watchUnsent() {
    const sendable = 'b.deleted_at IS NULL AND b.sync_excluded = 0';
    const keptHere = 'SELECT c.id FROM physical_copies c JOIN books b '
        'ON b.id = c.book_id '
        'WHERE b.sync_excluded = 1 OR b.deleted_at IS NOT NULL';
    const notExcluded =
        'book_id NOT IN (SELECT id FROM books WHERE sync_excluded = 1)';
    String rows(String part, String stamp, String from) =>
        "SELECT '$part' AS part, $stamp AS stamp FROM $from";
    final waiting = [
      rows('books', 'b.updated_at', 'books b WHERE b.needs_push = 1 AND $sendable'),
      rows('books', 'MAX(IFNULL(b.status_updated_at, 0), '
              'IFNULL(b.rating_updated_at, 0))',
          'books b WHERE b.status_needs_push = 1 AND b.needs_push = 0 '
              'AND $sendable'),
      rows('books', 'u.updated_at',
          'up_next u JOIN books b ON b.id = u.book_id '
              'WHERE u.needs_push = 1 AND b.needs_push = 0 AND $sendable'),
      rows('books', 'updated_at', 'shelves WHERE needs_push = 1'),
      rows('copies', 'updated_at',
          'physical_copies WHERE needs_push = 1 AND id NOT IN ($keptHere)'),
      rows('loans', 'updated_at',
          'loans WHERE needs_push = 1 AND copy_id NOT IN ($keptHere)'),
      rows('copyPhotos', 'updated_at',
          'copy_photos WHERE needs_push = 1 AND copy_id NOT IN ($keptHere)'),
      rows('annotations', 'updated_at',
          'annotations WHERE needs_push = 1 AND $notExcluded'),
      rows('annotations', 'reader_notes_updated_at',
          'books WHERE reader_notes_needs_push = 1 AND sync_excluded = 0'),
      rows('sessions', 'ended_at',
          'reading_sessions WHERE needs_push = 1 AND $notExcluded'),
      // Deletions still to be told, under the switch for what was deleted.
      "SELECT CASE kind WHEN 'copy' THEN 'copies' WHEN 'loan' THEN 'loans' "
          "WHEN 'copy_photo' THEN 'copyPhotos' "
          "WHEN 'annotation' THEN 'annotations' ELSE 'books' END AS part, "
          'deleted_at AS stamp FROM local_deletions',
    ];
    return db
        .customSelect(
          'SELECT part, COUNT(*) AS n, MAX(stamp) AS latest '
          'FROM (${waiting.join(' UNION ALL ')}) GROUP BY part',
          readsFrom: {
            db.books,
            db.upNext,
            db.shelves,
            db.physicalCopies,
            db.loans,
            db.copyPhotos,
            db.annotations,
            db.readingSessions,
            db.localDeletions,
          },
        )
        .watch()
        .map((found) => {
              for (final row in found)
                row.read<String>('part'):
                    '${row.read<int>('n')}@${row.data['latest']}',
            });
  }

  /// `bookId -> author names` (cover order) for the whole library, as a
  /// stream, so the shelf can search by author without an N+1 of per-book
  /// queries. Cached (see [_authorsByBook]) — every call shares one
  /// underlying subscription.
  Stream<Map<String, List<String>>> watchAuthorsByBook() =>
      _authorsByBook.stream;

  /// Every book by one author, by title.
  ///
  /// Keyed by **name** rather than by author id, because that is what the
  /// caller has: a book's page shows names, and the tap has to work from the
  /// string the reader just looked at. `authors.name` is unique, so this is
  /// still one author's books and not a fuzzy match.
  ///
  /// Trashed books are excluded, as everywhere else that lists the library.
  /// Wishlist entries are **kept**: "what else of theirs do I want" is part of
  /// the question this screen exists to answer.
  Stream<List<Book>> watchBooksByAuthor(String name) {
    final query = db.select(db.books).join([
      innerJoin(db.bookAuthors, db.bookAuthors.bookId.equalsExp(db.books.id)),
      innerJoin(db.authors, db.authors.id.equalsExp(db.bookAuthors.authorId)),
    ])
      ..where(db.authors.name.equals(name) & db.books.deletedAt.isNull())
      ..orderBy([OrderingTerm.asc(db.books.title)]);
    return query
        .watch()
        .map((rows) => [for (final r in rows) r.readTable(db.books)]);
  }

  static Stream<Map<String, List<String>>> _rawAuthorsByBook(
    VellumDatabase db,
  ) {
    final query = db.select(db.bookAuthors).join([
      innerJoin(db.authors, db.authors.id.equalsExp(db.bookAuthors.authorId)),
    ])
      ..orderBy([OrderingTerm.asc(db.bookAuthors.position)]);
    return query.watch().map((rows) {
      final map = <String, List<String>>{};
      for (final r in rows) {
        final bookId = r.readTable(db.bookAuthors).bookId;
        (map[bookId] ??= []).add(r.readTable(db.authors).name);
      }
      return map;
    });
  }

  /// `bookId -> genre names` for the whole library, for the `genre:` filter.
  /// Cached (see [_genresByBook]).
  Stream<Map<String, List<String>>> watchGenresByBook() => _genresByBook.stream;

  static Stream<Map<String, List<String>>> _rawGenresByBook(
    VellumDatabase db,
  ) {
    final query = db.select(db.bookGenres).join([
      innerJoin(db.genres, db.genres.id.equalsExp(db.bookGenres.genreId)),
    ]);
    return query.watch().map((rows) {
      final map = <String, List<String>>{};
      for (final r in rows) {
        final bookId = r.readTable(db.bookGenres).bookId;
        (map[bookId] ??= []).add(r.readTable(db.genres).name);
      }
      return map;
    });
  }

  static Stream<List<Shelf>> _rawShelvesOrdered(VellumDatabase db) =>
      (db.select(db.shelves)
            ..orderBy([
              (s) => OrderingTerm.asc(s.sortOrder),
              (s) => OrderingTerm.asc(s.name),
            ]))
          .watch();

  static Stream<List<String>> _rawAllGenreNames(VellumDatabase db) {
    final q = db.selectOnly(db.genres, distinct: true)
      ..addColumns([db.genres.name])
      ..orderBy([OrderingTerm(expression: db.genres.name)]);
    return q.watch().map(
          (rows) => [for (final r in rows) r.read(db.genres.name)!]
            ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())),
        );
  }

  /// One snapshot of the shelf: filtered (by [shelfId], [genre] facet, and
  /// [query]) and sorted (by [sort]) in SQL, joined with each book's authors
  /// and genres. Replaces `main.dart`'s four nested `StreamBuilder`s and the
  /// per-rebuild `filterBooks`/`sortBooks` scan over the whole library
  /// (plan 5 §A1) — those pure functions stay defined in `shelf_filter.dart`
  /// as the fallback for in-memory filtering (tests, small lists), but the
  /// shelf itself no longer calls them.
  ///
  /// [genre] is an exact match; [query]'s `genre:<name>` form and free-text
  /// match go through the `book_search` FTS5 index (see `search_index.dart`,
  /// plan 5 §A2): each whitespace-separated token becomes a quoted prefix
  /// match, ANDed together, diacritics-folded by the `unicode61` tokenizer.
  /// This is **prefix** matching, not the old Dart implementation's
  /// arbitrary-substring matching — typing "her" matches "Herbert" (a
  /// token-prefix), but "erbert" alone no longer would. Sorting matches
  /// `shelf_filter.dart`'s contract: author-less/year-less books sort last,
  /// ties break on title, all case-insensitive (SQL `LOWER()`, ASCII-only —
  /// unlike the FTS5 index, sort order doesn't get diacritic folding).
  ///
  /// Combines several independently-invalidating streams rather than one
  /// query reading every relevant table: reading position writes to `books`
  /// on every page turn (never touching authors/genres/shelves), and an
  /// earlier version that re-ran the authors/genres joins on any `books`
  /// write cost ~180ms per keystroke-unrelated page turn on a 3k-book
  /// library — see docs/PERFORMANCE.md. Splitting means a page turn now only
  /// re-runs the filtered/sorted books query (~28ms at that scale), not the
  /// joins.
  ///
  /// [rules] is a smart shelf's, in place of [shelfId]. The other filters then
  /// narrow what the rules found. [order] is a smart shelf's own order and goes
  /// before [sort].
  Stream<LibraryView> watchLibrary({
    String? shelfId,
    SmartRules? rules,
    String query = '',
    String? genre,
    String? language,
    String? status,
    bool audioOnly = false,
    ShelfSort sort = ShelfSort.title,
    SmartSort? order,
  }) {
    return _combine7(
      _watchFilteredSortedBooks(
          shelfId: shelfId,
          rules: rules,
          query: query,
          genre: genre,
          language: language,
          status: status,
          audioOnly: audioOnly,
          order: order ?? SmartSort.values.byName(sort.name)),
      _authorsByBook.stream,
      _genresByBook.stream,
      _shelvesOrdered.stream,
      _allGenreNames.stream,
      _watchScopeEmpty(shelfId, rules),
      _upNext.stream,
      (books, authorsByBook, genresByBook, shelves, allGenres, scopeEmpty,
          upNext) {
        final entries = [
          for (final b in books)
            LibraryEntry(
              book: b.book,
              authors: authorsByBook[b.book.id] ?? const [],
              genres: genresByBook[b.book.id] ?? const [],
              hasFile: b.hasFile,
              seriesName: b.seriesName,
              audioMs: b.audioMs,
            ),
        ];
        return LibraryView(
          entries: entries,
          shelves: shelves,
          allGenres: allGenres,
          scopeEmpty: scopeEmpty,
          upNext: upNext,
        );
      },
    );
  }

  /// How many books [rules] find, and the first [preview] of them in the
  /// shelf's order: what the rule editor shows while a shelf is being made.
  Stream<({int count, List<Book> first})> watchMatches(
    SmartRules rules, {
    int preview = 20,
  }) {
    final found = _where.rules(rules);
    return db
        .customSelect(
          // The window function counts before the LIMIT cuts.
          'SELECT books.*, COUNT(*) OVER () AS found FROM books '
          'WHERE ${found.sql} ORDER BY ${BookPredicates.orderBy(rules.sort)} '
          'LIMIT $preview',
          variables: found.vars,
          readsFrom: {
            db.books,
            db.bookAuthors,
            db.authors,
            db.series,
            ...found.tables,
          },
        )
        .watch()
        .map((rows) => (
              count: rows.isEmpty ? 0 : rows.first.read<int>('found'),
              first: [for (final row in rows) db.books.map(row.data)],
            ));
  }

  /// True when [shelfId] or [rules] (or the whole library, with neither) has
  /// zero books — independent of any search/genre filter, so a page turn or a
  /// genre edit never invalidates it, only a book actually entering/leaving
  /// the scope.
  Stream<bool> _watchScopeEmpty(String? shelfId, SmartRules? rules) {
    // Trashed books (plan 5 #52) aren't in the scope either — a library whose
    // every book is in the trash reads as empty, and gets the "add your first
    // book" invitation rather than "nothing matched".
    final scope = _scope(shelfId, rules);
    return db
        .customSelect(
          'SELECT NOT EXISTS(SELECT 1 FROM books WHERE ${BookPredicates.owned}'
          '${scope == null ? '' : ' AND (${scope.sql})'}) AS empty',
          variables: scope?.vars ?? const [],
          readsFrom: {db.books, ...?scope?.tables},
        )
        .watchSingle()
        .map((row) => row.read<bool>('empty'));
  }

  /// The shelf being looked at, or null for the whole library.
  BookPredicate? _scope(String? shelfId, SmartRules? rules) => rules != null
      ? _where.rules(rules)
      : shelfId != null
          ? _where.onShelf([shelfId])
          : null;

  Stream<List<({Book book, bool hasFile, String? seriesName, int? audioMs})>>
      _watchFilteredSortedBooks({
    required String? shelfId,
    required SmartRules? rules,
    required String query,
    required String? genre,
    required String? language,
    required String? status,
    required bool audioOnly,
    required SmartSort order,
  }) {
    final where = <BookPredicate>[
      // Trash (plan 5 #52) is filtered here, once, for every caller of the
      // view-model — the shelf, the header strip, and the facet counts all read
      // this one query, so a trashed book disappears from all of them together.
      const BookPredicate('books.deleted_at IS NULL'),
      ?_scope(shelfId, rules),
      // Reading status facet (plan 5 #18) — another predicate on the existing
      // query rather than a second one, so the shelf still costs one stream.
      if (status != null && status.isNotEmpty)
        _where.status([status])
      else
        // Wishlist entries (plan 5 #21a) are books you don't own, so they're
        // not on the shelf. Excluded here rather than by every caller, and only
        // when no status was asked for — a caller that explicitly wants
        // `status = 'wishlist'` gets exactly that.
        const BookPredicate("books.status <> 'wishlist'"),
      if (audioOnly) _where.hasAudio,
      if (genre != null && genre.isNotEmpty) _where.genre([genre]),
      if (language != null) _where.language([language]),
      ?_where.search(query),
    ];

    // The first author's name and the series' are select-list aliases, so
    // ORDER BY can reference them without repeating the subqueries.
    final sql =
        'SELECT books.*, ${BookPredicates.firstAuthor} AS sort_author, '
        '${BookPredicates.seriesName} AS sort_series, '
        '(SELECT s.name FROM series s WHERE s.id = books.series_id) '
        'AS series_name, '
        // NULL when there is no audio part; otherwise the summed length (0 if
        // no part knows its duration yet).
        '(SELECT CASE WHEN COUNT(*) = 0 THEN NULL '
        'ELSE COALESCE(SUM(af.duration_ms), 0) END FROM book_files af '
        'WHERE af.book_id = books.id AND af.format IN ($audioFormatsSql)) '
        'AS audio_ms, '
        'EXISTS(SELECT 1 FROM book_files bf WHERE bf.book_id = books.id) '
        'AS has_file '
        'FROM books '
        'WHERE ${where.map((p) => '(${p.sql})').join(' AND ')} '
        'ORDER BY ${BookPredicates.orderBy(
          order,
          author: 'sort_author',
          series: 'sort_series',
        )}';

    // genre/text filtering reads book_authors/authors/book_genres/genres too
    // (via EXISTS), so this must stay in readsFrom even though a plain
    // unfiltered query wouldn't otherwise touch them.
    return db
        .customSelect(
          sql,
          variables: [for (final p in where) ...p.vars],
          readsFrom: {
            db.books,
            db.bookAuthors,
            db.authors,
            db.bookGenres,
            db.genres,
            db.shelfBooks,
            db.bookFiles,
            // The series sort reads `series` via a subquery, so a rename has to
            // invalidate this stream too (plan 5 #17).
            db.series,
            // Loans and copies, when a smart shelf's rules ask about them.
            for (final p in where) ...p.tables,
          },
        )
        .watch()
        .map((rows) => [
              for (final row in rows)
                (
                  book: db.books.map(row.data),
                  hasFile: row.read<bool>('has_file'),
                  seriesName: row.read<String?>('series_name'),
                  audioMs: row.read<int?>('audio_ms'),
                ),
            ]);
  }
}

/// Subscribes to [source] once, lazily, on first use — not at construction —
/// and keeps that one subscription alive for as long as the owning
/// `LibraryQueries` lives (there is no "nobody's listening any more" signal
/// worth tearing down for here; the shelf is the app's home screen). Every
/// caller of [stream] shares that subscription: a late subscriber gets the
/// last known value immediately (no waiting for the next write before the
/// first frame), then live updates alongside everyone else.
class _Cached<T> {
  _Cached(this._source);

  final Stream<T> Function() _source;
  final _controller = StreamController<T>.broadcast();
  StreamSubscription<T>? _sub;
  T? _last;
  bool _hasValue = false;

  Stream<T> get stream {
    _sub ??= _source().listen(
      (v) {
        _last = v;
        _hasValue = true;
        _controller.add(v);
      },
      onError: _controller.addError,
    );
    return _hasValue ? _replay() : _controller.stream;
  }

  Stream<T> _replay() async* {
    yield _last as T;
    yield* _controller.stream;
  }
}

/// Combines seven streams into one, re-emitting `combine(...)` of the latest
/// value from each whenever any of them fires, once all seven have emitted at
/// least once. A small hand-rolled `combineLatest` (no rxdart dependency) —
/// `watchLibrary` is its only user.
Stream<R> _combine7<A, B, C, D, E, F, G, R>(
  Stream<A> sa,
  Stream<B> sb,
  Stream<C> sc,
  Stream<D> sd,
  Stream<E> se,
  Stream<F> sf,
  Stream<G> sg,
  R Function(A, B, C, D, E, F, G) combine,
) {
  late final StreamController<R> controller;
  A? a;
  B? b;
  C? c;
  D? d;
  E? e;
  F? f;
  G? g;
  var hasA = false, hasB = false, hasC = false, hasD = false, hasE = false, hasF = false, hasG = false;
  final subs = <StreamSubscription<void>>[];

  void emitIfReady() {
    if (hasA && hasB && hasC && hasD && hasE && hasF && hasG) {
      controller.add(
          combine(a as A, b as B, c as C, d as D, e as E, f as F, g as G));
    }
  }

  controller = StreamController<R>(
    onListen: () {
      subs.add(sa.listen((v) {
        a = v;
        hasA = true;
        emitIfReady();
      }, onError: controller.addError));
      subs.add(sb.listen((v) {
        b = v;
        hasB = true;
        emitIfReady();
      }, onError: controller.addError));
      subs.add(sc.listen((v) {
        c = v;
        hasC = true;
        emitIfReady();
      }, onError: controller.addError));
      subs.add(sd.listen((v) {
        d = v;
        hasD = true;
        emitIfReady();
      }, onError: controller.addError));
      subs.add(se.listen((v) {
        e = v;
        hasE = true;
        emitIfReady();
      }, onError: controller.addError));
      subs.add(sf.listen((v) {
        f = v;
        hasF = true;
        emitIfReady();
      }, onError: controller.addError));
      subs.add(sg.listen((v) {
        g = v;
        hasG = true;
        emitIfReady();
      }, onError: controller.addError));
    },
    onCancel: () async {
      for (final s in subs) {
        await s.cancel();
      }
      subs.clear();
    },
  );
  return controller.stream;
}
