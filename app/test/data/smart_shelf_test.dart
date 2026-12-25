// What each rule of a smart shelf finds, against a real database.
import 'dart:convert';

import 'package:drift/drift.dart' show InsertMode, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/data/book_predicates.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_queries.dart';
import 'package:vellum/data/reading_status.dart';
import 'package:vellum/data/shelf_service.dart';
import 'package:vellum/data/smart_rules.dart';
import 'package:vellum/settings/shelf_sort.dart';

final _now = DateTime(2026, 6, 15, 12);

void main() {
  late VellumDatabase db;
  late LibraryQueries queries;
  late ShelfService shelves;

  setUp(() {
    db = VellumDatabase(NativeDatabase.memory());
    queries = LibraryQueries(db);
    shelves = ShelfService(db);
  });
  tearDown(() => db.close());

  Future<void> book(
    String id, {
    String? title,
    String status = 'unread',
    int? rating,
    int? pages,
    int? year,
    String? language,
    DateTime? added,
    DateTime? finished,
    int readCount = 0,
    String? isbn,
    String? cover,
    DateTime? deleted,
    List<String> authors = const [],
    List<String> genres = const [],
    String? series,
    double? volume,
    List<String> files = const [],
    bool paper = false,
    bool lent = false,
  }) async {
    if (series != null) {
      await db.into(db.series).insert(
          SeriesCompanion.insert(id: series, name: series),
          mode: InsertMode.insertOrIgnore);
    }
    await db.into(db.books).insert(BooksCompanion.insert(
          id: id,
          title: title ?? id,
          status: Value(status),
          rating: Value(rating),
          pageCount: Value(pages),
          publishedYear: Value(year),
          language: Value(language),
          createdAt: Value(added ?? DateTime(2020)),
          finishedAt: Value(finished),
          readCount: Value(readCount),
          isbn: Value(isbn),
          coverPath: Value(cover),
          deletedAt: Value(deleted),
          seriesId: Value(series),
          seriesIndex: Value(volume),
        ));
    for (final (i, name) in authors.indexed) {
      await db.into(db.authors).insert(
          AuthorsCompanion.insert(id: name, name: name),
          mode: InsertMode.insertOrIgnore);
      await db.into(db.bookAuthors).insert(BookAuthorsCompanion.insert(
          bookId: id, authorId: name, position: Value(i)));
    }
    for (final name in genres) {
      await db.into(db.genres).insert(
          GenresCompanion.insert(id: name, name: name),
          mode: InsertMode.insertOrIgnore);
      await db
          .into(db.bookGenres)
          .insert(BookGenresCompanion.insert(bookId: id, genreId: name));
    }
    for (final format in files) {
      await db.into(db.bookFiles).insert(BookFilesCompanion.insert(
          id: '$id.$format',
          bookId: id,
          format: format,
          path: '',
          sizeBytes: 1,
          sha256: '$id$format'));
    }
    if (paper || lent) {
      await db.into(db.physicalCopies).insert(
          PhysicalCopiesCompanion.insert(id: 'copy-$id', bookId: id));
    }
    if (lent) {
      await db.into(db.loans).insert(LoansCompanion.insert(
          id: 'loan-$id', copyId: 'copy-$id', borrower: 'Ana'));
    }
  }

  /// The books [rules] find, in the shelf's order.
  Future<List<String>> find(SmartRules rules) async {
    final found = BookPredicates(db).rules(rules, now: _now);
    final rows = await db
        .customSelect(
            'SELECT id FROM books WHERE ${found.sql} '
            'ORDER BY ${BookPredicates.orderBy(rules.sort)}',
            variables: found.vars)
        .get();
    return [for (final r in rows) r.read<String>('id')];
  }

  Future<List<String>> one(SmartRule rule) => find(SmartRules(rules: [rule]));

  group('each rule', () {
    test('status', () async {
      await book('a');
      await book('b', status: 'reading');
      await book('c', status: 'finished');
      expect(
          await one(const SmartRule.choices(
              RuleKind.status, ['unread', 'reading'])),
          ['a', 'b']);
      expect(
          await one(const SmartRule.choices(RuleKind.status, ['unread'],
              negated: true)),
          ['b', 'c']);
    });

    test('rating, where no rating is neither high nor low', () async {
      await book('five', rating: 5);
      await book('two', rating: 2);
      await book('none');
      expect(
          await one(const SmartRule.number(
              RuleKind.rating, RuleCompare.atLeast, 5)),
          ['five']);
      expect(
          await one(
              const SmartRule.number(RuleKind.rating, RuleCompare.atMost, 4)),
          ['two']);
    });

    test('pages and year, leaving out books that don\'t say', () async {
      await book('thin', pages: 299, year: 1999);
      await book('even', pages: 300, year: 2000);
      await book('thick', pages: 301, year: 2001);
      await book('unknown');
      Future<List<String>> n(RuleKind k, RuleCompare c, int n) =>
          one(SmartRule.number(k, c, n));
      expect(await n(RuleKind.pages, RuleCompare.under, 300), ['thin']);
      expect(await n(RuleKind.pages, RuleCompare.over, 300), ['thick']);
      expect(await n(RuleKind.year, RuleCompare.before, 2000), ['thin']);
      expect(await n(RuleKind.year, RuleCompare.after, 2000), ['thick']);
      expect(await n(RuleKind.year, RuleCompare.exactly, 2000), ['even']);
    });

    test('genre, author and series, and their opposites', () async {
      await book('a',
          genres: ['Poetry', 'Classics'], authors: ['Ana', 'Ion'], series: 'S');
      await book('b', genres: ['Prose'], authors: ['Ion']);
      await book('c');
      for (final (kind, value, yes) in [
        (RuleKind.genre, 'Poetry', ['a']),
        (RuleKind.author, 'Ion', ['a', 'b']),
        (RuleKind.series, 'S', ['a']),
      ]) {
        expect(await one(SmartRule.choices(kind, [value])), yes);
        expect(await one(SmartRule.choices(kind, [value], negated: true)),
            [for (final b in ['a', 'b', 'c']) if (!yes.contains(b)) b],
            reason: 'a book without any $kind is not in $value');
      }
      expect(
          await one(const SmartRule.choices(RuleKind.genre, ['Poetry', 'Prose'])),
          ['a', 'b']);
    });

    test('format', () async {
      await book('all', files: ['pdf', 'epub', 'mp3'], paper: true);
      await book('listen', files: ['m4b']);
      await book('none');
      Future<List<String>> f(List<String> any, {bool not = false}) =>
          one(SmartRule.choices(RuleKind.format, any, negated: not));
      expect(await f(['paper']), ['all']);
      expect(await f(['audio']), ['all', 'listen']);
      expect(await f(['pdf', 'epub', 'audio'], not: true), ['none']);
    });

    test('recent days run from midnight', () async {
      await book('inside', added: DateTime(2026, 6, 8), finished: _now);
      await book('outside',
          added: DateTime(2026, 6, 7, 23, 59), finished: DateTime(2025));
      await book('never', added: DateTime(2020));
      expect(await one(const SmartRule.days(RuleKind.added, 7)), ['inside']);
      expect(await one(const SmartRule.days(RuleKind.added, 7, negated: true)),
          ['never', 'outside']);
      expect(await one(const SmartRule.days(RuleKind.finished, 7)), ['inside']);
      expect(
          await one(const SmartRule.days(RuleKind.finished, 7, negated: true)),
          ['never', 'outside']);
    });

    test('never finished', () async {
      await book('new');
      await book('now', status: 'finished');
      await book('again', status: 'reading', readCount: 1);
      expect(
          await one(const SmartRule.flag(RuleKind.everFinished, negated: true)),
          ['new']);
      expect(await one(const SmartRule.flag(RuleKind.everFinished)),
          ['again', 'now']);
    });

    test('on loan is about now', () async {
      await book('lent', lent: true);
      await book('back', lent: true);
      await book('home', paper: true);
      await (db.update(db.loans)..where((l) => l.id.equals('loan-back')))
          .write(LoansCompanion(returnedAt: Value(_now)));
      expect(await one(const SmartRule.flag(RuleKind.onLoan)), ['lent']);
      expect(await one(const SmartRule.flag(RuleKind.onLoan, negated: true)),
          ['back', 'home']);
    });

    test('on another shelf, and on one deleted since', () async {
      await book('a');
      await book('b');
      final id = await shelves.createShelf('By hand');
      await shelves.addToShelf('a', id);
      expect(await one(SmartRule.choices(RuleKind.shelf, [id])), ['a']);
      expect(await one(SmartRule.choices(RuleKind.shelf, [id], negated: true)),
          ['b']);
      await shelves.deleteShelf(id);
      expect(await one(SmartRule.choices(RuleKind.shelf, [id])), isEmpty);
    });

    test('title, whatever the capitals and accents', () async {
      await book('a', title: 'ȘTIINȚĂ și artă');
      await book('b', title: 'Stiinta');
      await book('c', title: '100% [sic]');
      Future<List<String>> t(String text, {bool not = false}) =>
          one(SmartRule.text(RuleKind.title, text, negated: not));
      expect(await t('știință'), ['b', 'a']);
      expect(await t('tiint'), ['b', 'a'], reason: 'the middle of a word');
      expect(await t('stiinta', not: true), ['c']);
      expect(await t('[s'), ['c']);
      expect(await t('*'), isEmpty);
    });

    test('language, where nobody having said is an answer too', () async {
      await book('ro', language: 'ro');
      await book('en', language: 'en');
      await book('never said');
      await book('taken away', language: '');
      Future<List<String>> n(List<String> codes, {bool not = false}) =>
          one(SmartRule.choices(RuleKind.language, codes, negated: not));
      expect(await n(['ro']), ['ro']);
      expect(await n(['ro'], not: true), ['en', 'never said', 'taken away'],
          reason: 'not known to be in Romanian');
      expect(await n([RuleKind.languageNotKnown]), ['never said', 'taken away']);
      expect(await n([RuleKind.languageNotKnown], not: true), ['en', 'ro']);
      expect(await n(['en', RuleKind.languageNotKnown]),
          ['en', 'never said', 'taken away']);
    });

    test('unread, in Romanian, under 300 pages', () async {
      await book('yes', language: 'ro', pages: 200);
      await book('long', language: 'ro', pages: 400);
      await book('English', language: 'en', pages: 200);
      await book('read', language: 'ro', pages: 200, status: 'finished');
      expect(
          await find(const SmartRules(rules: [
            SmartRule.choices(RuleKind.status, ['unread']),
            SmartRule.choices(RuleKind.language, ['ro']),
            SmartRule.number(RuleKind.pages, RuleCompare.under, 300),
          ])),
          ['yes']);
    });

    test('missing details', () async {
      await book('full',
          isbn: '9780441013593',
          cover: 'c.jpg',
          authors: ['A'],
          genres: ['G'],
          pages: 1,
          year: 1,
          language: 'ro',
          rating: 1);
      await book('bare', isbn: '');
      for (final what in RuleKind.missing.fixedValues!) {
        expect(await one(SmartRule.choices(RuleKind.missing, [what])), ['bare'],
            reason: what);
      }
      expect(
          await one(const SmartRule.choices(
              RuleKind.missing, ['cover', 'isbn'],
              negated: true)),
          ['full']);
    });
  });

  test('all of the rules, or any of them', () async {
    await book('both', pages: 100);
    await book('unread', pages: 900);
    await book('short', pages: 100, status: 'finished');
    await book('neither', pages: 900, status: 'finished');
    const rules = SmartRules(rules: [
      SmartRule.choices(RuleKind.status, ['unread']),
      SmartRule.number(RuleKind.pages, RuleCompare.under, 300),
    ]);
    expect(await find(rules), ['both']);
    expect(await find(rules.copyWith(matchAll: false)),
        ['both', 'short', 'unread']);
  });

  test('the trash and the wishlist are never on a shelf', () async {
    await book('here');
    await book('trashed', deleted: _now);
    await book('wished', status: 'wishlist');
    expect(await find(const SmartRules(limit: 10)), ['here']);
    expect(
        await one(const SmartRule.choices(RuleKind.status, ['finished'],
            negated: true)),
        ['here']);
    expect(
        await find(const SmartRules(matchAll: false, rules: [
          SmartRule.choices(RuleKind.missing, ['cover']),
          SmartRule.choices(RuleKind.missing, ['isbn']),
        ])),
        ['here']);
  });

  test('the orders, with books that can\'t be ordered last', () async {
    await book('a',
        title: 'C',
        year: 2000,
        added: DateTime(2021),
        rating: 3,
        pages: 100,
        authors: ['Zoe'],
        series: 'Dune',
        volume: 2,
        finished: DateTime(2022));
    await book('b',
        title: 'B',
        year: 1990,
        added: DateTime(2022),
        rating: 5,
        pages: 300,
        authors: ['Ana'],
        series: 'Dune',
        volume: 1,
        finished: DateTime(2023));
    await book('c', title: 'A', added: DateTime(2020));
    const expected = {
      SmartSort.title: 'cba',
      SmartSort.author: 'bac',
      SmartSort.series: 'bac',
      SmartSort.year: 'bac',
      SmartSort.yearNewest: 'abc',
      SmartSort.addedNewest: 'bac',
      SmartSort.addedOldest: 'cab',
      SmartSort.finishedNewest: 'bac',
      SmartSort.ratingHighest: 'bac',
      SmartSort.pagesFewest: 'abc',
      SmartSort.pagesMost: 'bac',
    };
    for (final sort in SmartSort.values) {
      expect((await find(SmartRules(sort: sort))).join(), expected[sort],
          reason: sort.name);
      expect((await find(SmartRules(sort: sort, limit: 1))).join(),
          expected[sort]![0],
          reason: 'the limit takes the first of ${sort.name}');
    }
  });

  group('on the main screen', () {
    test('a limit counts the shelf, not what a filter leaves of it', () async {
      await book('old', added: DateTime(2020), genres: ['Poetry']);
      await book('new1', added: DateTime(2022));
      await book('new2', added: DateTime(2023), genres: ['Poetry']);
      const rules = SmartRules(sort: SmartSort.addedNewest, limit: 2);
      final view = await queries
          .watchLibrary(rules: rules, order: rules.sort)
          .first;
      expect([for (final e in view.entries) e.book.id], ['new2', 'new1']);
      final filtered =
          await queries.watchLibrary(rules: rules, genre: 'Poetry').first;
      expect([for (final e in filtered.entries) e.book.id], ['new2']);
    });

    test('an empty shelf and a filter with no matches are told apart',
        () async {
      await book('a');
      const lent = SmartRules(rules: [SmartRule.flag(RuleKind.onLoan)]);
      expect((await queries.watchLibrary(rules: lent).first).scopeEmpty, isTrue);
      const all = SmartRules(limit: 5);
      final view = await queries.watchLibrary(rules: all, query: 'zzz').first;
      expect(view.entries, isEmpty);
      expect(view.scopeEmpty, isFalse);
    });

    test('rules this version can\'t understand fill nothing they aren\'t sure '
        'of', () async {
      await book('lent', lent: true);
      await book('home');
      SmartRules of(String match) => SmartRules.parse(jsonEncode({
            'v': 1,
            'match': match,
            'rules': [
              {'rule': 'onLoan'},
              {'rule': 'mood'},
            ],
          }));
      final all = await queries.watchLibrary(rules: of('all')).first;
      expect(all.entries, isEmpty);
      final any = await queries.watchLibrary(rules: of('any')).first;
      expect([for (final e in any.entries) e.book.id], ['lent']);
      final none =
          await queries.watchLibrary(rules: SmartRules.parse('{"v":9}')).first;
      expect(none.entries, isEmpty);
    });

    test('filters saved as a shelf find what the filters found', () async {
      await book('hit',
          title: 'Dune Messiah',
          genres: ['Science Fiction'],
          files: ['epub', 'mp3']);
      await book('read',
          title: 'Dune',
          status: 'finished',
          genres: ['Science Fiction'],
          files: ['mp3']);
      await book('text', title: 'Dune 2', genres: ['Science Fiction']);
      await book('other', title: 'Emma', files: ['mp3']);
      final shelf = await shelves.createShelf('S');
      for (final id in ['hit', 'read', 'text', 'other']) {
        await shelves.addToShelf(id, shelf);
      }
      for (final query in ['dun', 'genre:sci', 'nothing', '"', '']) {
        final filtered = await queries
            .watchLibrary(
              shelfId: shelf,
              query: query,
              genre: 'Science Fiction',
              status: 'unread',
              audioOnly: true,
              sort: ShelfSort.title,
            )
            .first;
        final saved = SmartRules.parse(SmartRules.fromFilters(
          shelfId: shelf,
          query: query,
          genre: 'Science Fiction',
          status: ReadingStatus.unread,
          audioOnly: true,
        )!
            .encode());
        final view = await queries.watchLibrary(rules: saved).first;
        expect([for (final e in view.entries) e.book.id],
            [for (final e in filtered.entries) e.book.id],
            reason: query);
      }
    });

    // Loans and copies are tables the ordinary shelf never looks at.
    test('updates by itself as books come to match', () async {
      await book('a', paper: true);
      const rules = SmartRules(rules: [SmartRule.flag(RuleKind.onLoan)]);
      final seen = <int>[];
      final view = queries
          .watchLibrary(rules: rules)
          .listen((v) => seen.add(v.entries.length));
      final counts = <int>[];
      final matches =
          queries.watchMatches(rules).listen((m) => counts.add(m.count));
      await pumpEventQueue();
      await db.into(db.loans).insert(LoansCompanion.insert(
          id: 'l', copyId: 'copy-a', borrower: 'Ana'));
      await pumpEventQueue();
      await db.update(db.loans).write(LoansCompanion(returnedAt: Value(_now)));
      await pumpEventQueue();
      expect([seen.first, seen.last], [0, 0]);
      expect(seen, contains(1));
      expect(counts, [0, 1, 0]);
      await view.cancel();
      await matches.cancel();
    });
  });

  test('the editor\'s count is of all, its covers only of the first', () async {
    for (var i = 0; i < 30; i++) {
      await book('b${'$i'.padLeft(2, '0')}');
    }
    final m =
        await queries.watchMatches(const SmartRules(limit: 25), preview: 3).first;
    expect(m.count, 25);
    expect([for (final b in m.first) b.id], ['b00', 'b01', 'b02']);
  });

  group('the shelf itself', () {
    const rules = SmartRules(rules: [SmartRule.flag(RuleKind.onLoan)]);

    Future<Shelf> shelf(String id) =>
        (db.select(db.shelves)..where((s) => s.id.equals(id))).getSingle();

    test('is personal, and stays so', () async {
      final id = await shelves.createShelf('Lent', rules: rules);
      expect((await shelf(id)).isPersonal, isTrue);
      expect((await shelf(id)).smartRules!.rules, rules.rules);
      await expectLater(
          shelves.setShelfPersonal(id, false), throwsStateError);
      expect((await shelf(id)).isPersonal, isTrue);
    });

    test('takes no books by hand', () async {
      await book('a');
      final id = await shelves.createShelf('Lent', rules: rules);
      await expectLater(shelves.addToShelf('a', id), throwsStateError);
      await expectLater(shelves.removeFromShelf('a', id), throwsStateError);
      expect(await db.select(db.shelfBooks).get(), isEmpty);
    });

    test('new rules are waiting to be sent', () async {
      final id = await shelves.createShelf('Lent', rules: rules);
      final byHand = await shelves.createShelf('Mine');
      await db
          .update(db.shelves)
          .write(const ShelvesCompanion(needsPush: Value(false)));
      const other = SmartRules(limit: 3);
      await shelves.updateSmartShelf(id, name: ' Three ', rules: other);
      expect((await shelf(id)).name, 'Three');
      expect((await shelf(id)).smartRules!.limit, 3);
      expect((await shelf(id)).needsPush, isTrue);

      await shelves.updateSmartShelf(byHand, name: 'X', rules: other);
      expect((await shelf(byHand)).isSmart, isFalse,
          reason: 'a shelf filled by hand keeps its books');
      expect((await shelf(byHand)).needsPush, isFalse);
    });

    test('deleting it leaves the books and a tombstone', () async {
      await book('a');
      final id = await shelves.createShelf('Lent', rules: rules);
      await shelves.deleteShelf(id);
      expect(await db.select(db.shelves).get(), isEmpty);
      expect(await db.select(db.books).get(), hasLength(1));
      expect((await db.select(db.localDeletions).getSingle()).kind, 'shelf');
    });
  });
}
