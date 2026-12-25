import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/reader/annotations/annotation_locator.dart';
import 'package:vellum/reader/annotations/highlight_palette.dart';
import 'package:vellum/reader/annotations/highlights_page.dart';
import 'package:vellum/reader/annotations/library_marks.dart';

LibraryMark mark(
  MarkKind kind,
  String title, {
  String? quote,
  String? note,
  int day = 1,
  int? page,
  int? chapter,
  HighlightColor? colour,
  String? locator,
}) =>
    LibraryMark(
      kind: kind,
      bookId: title,
      title: title,
      authors: const ['Ion Creangă'],
      date: DateTime(2024, 1, day),
      quote: quote,
      note: note,
      annotation: kind == MarkKind.privateNote
          ? null
          : Annotation(
              id: '$title-$day-$kind',
              bookId: title,
              kind: kind == MarkKind.privateNote ? '' : kind.name,
              page: page,
              chapter: chapter,
              locator: locator,
              quotedText: quote,
              note: note,
              color: colour?.argb,
              createdAt: DateTime(2024, 1, day),
              updatedAt: DateTime(2024, 1, day),
              needsPush: false,
            ),
    );

void main() {
  const all = {...MarkKind.values};
  final marks = [
    mark(MarkKind.highlight, 'Zeta',
        quote: 'Țara și oamenii', day: 3, page: 9, colour: HighlightColor.pink),
    mark(MarkKind.highlight, 'Alfa', quote: 'later page', day: 5, page: 20),
    mark(MarkKind.note, 'Alfa', note: 'first page', day: 4, page: 1),
    mark(MarkKind.bookmark, 'Alfa', day: 6, page: 2),
    mark(MarkKind.privateNote, 'Alfa', note: 'about the book', day: 2),
  ];
  String name(LibraryMark m) => m.quote ?? m.note ?? m.kind.name;

  test('newest first, and only the kinds asked for', () {
    expect(filterMarks(marks, kinds: all).map(name), [
      'bookmark',
      'later page',
      'first page',
      'Țara și oamenii',
      'about the book',
    ]);
    expect(filterMarks(marks, kinds: {MarkKind.note}).map(name),
        ['first page']);
  });

  test('by book, in reading order with the book note first', () {
    expect(filterMarks(marks, kinds: all, byBook: true).map(name), [
      'about the book',
      'first page',
      'bookmark',
      'later page',
      'Țara și oamenii',
    ]);
  });

  test('searches without accents, across quote, note, title and author', () {
    List<String> find(String q) =>
        filterMarks(marks, kinds: all, query: q).map(name).toList();
    expect(find('tara oamen'), ['Țara și oamenii']);
    expect(find('TARĂ zeta'), ['Țara și oamenii']);
    expect(find('creanga later'), ['later page']);
    expect(find('nothing'), isEmpty);
  });

  test('a colour leaves only marks of that colour', () {
    expect(
        filterMarks(marks, kinds: all, colours: {HighlightColor.pink})
            .map(name),
        ['Țara și oamenii']);
    // A highlight made before there were colours is yellow.
    expect(
        filterMarks(marks, kinds: all, colours: {HighlightColor.yellow})
            .map(name),
        ['later page']);
  });

  test('a mark knows which reader it is read in', () {
    final epub = mark(MarkKind.highlight, 'e',
        chapter: 2,
        locator: const EpubTextLocator(chapter: 2, start: 10, end: 20).encode());
    expect(placeOfMark(epub)!.format, 'epub');
    expect(placeOfMark(mark(MarkKind.bookmark, 'p', page: 7))!.page, 7);
    expect(placeOfMark(mark(MarkKind.note, 'c', chapter: 1))!.format, 'epub');
    expect(placeOfMark(mark(MarkKind.privateNote, 'n', note: 'x')), isNull);
  });

  group('with a library', () {
    late Directory dir;
    late LibraryRepository repo;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('vellum_marks');
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
    });
    tearDown(() async {
      await repo.db.close();
      dir.deleteSync(recursive: true);
    });

    test('lists marks and private notes, without trashed books or pen marks',
        () async {
      final kept = await repo.createCustomBook(title: 'Kept', author: 'Ana');
      final gone = await repo.createCustomBook(title: 'Gone');
      for (final id in [kept, gone]) {
        await repo.annotations.add(
            bookId: id, kind: AnnotationKind.highlight, quotedText: 'q $id');
      }
      await repo.annotations
          .add(bookId: kept, kind: AnnotationKind.ink, page: 1, ink: '{}');
      await repo.setReaderNotes(kept, 'mine');
      await repo.trashBook(gone);

      final found = await watchLibraryMarks(repo).first;
      expect(found.map((m) => (m.kind, m.title, m.quote ?? m.note)), [
        (MarkKind.highlight, 'Kept', 'q $kept'),
        (MarkKind.privateNote, 'Kept', 'mine'),
      ]);
      expect(found.first.authors, ['Ana']);
    });

    test('a page turn does not rebuild the list', () async {
      final id = await repo.createCustomBook(title: 'Kept');
      await repo.annotations
          .add(bookId: id, kind: AnnotationKind.highlight, quotedText: 'q');
      var emitted = 0;
      final sub = watchLibraryMarks(repo).listen((_) => emitted++);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final before = emitted;
      await (repo.db.update(repo.db.books)..where((b) => b.id.equals(id)))
          .write(const BooksCompanion(lastReadPage: Value(4)));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(emitted, before);
      await sub.cancel();
    });
  });

  group('the page', () {
    Future<void> pump(WidgetTester tester, List<LibraryMark> marks) async {
      tester.view.physicalSize = const Size(400, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = VellumDatabase(NativeDatabase.memory());
      final dir = Directory.systemTemp.createTempSync('vellum_marks_page');
      final repo = (await tester
          .runAsync(() => LibraryRepository.forTesting(db, dir)))!;
      addTearDown(() => dir.deleteSync(recursive: true));
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('en'),
        home: HighlightsPage(repository: repo, marks: Stream.value(marks)),
      ));
      await tester.pump();
    }

    testWidgets('leaves bookmarks off until asked, and filters as you type',
        (tester) async {
      await pump(tester, marks);
      expect(find.text('4 entries'), findsOneWidget);
      expect(find.text('Only you can see these, even in a shared library.'),
          findsOneWidget);

      await tester.tap(find.widgetWithText(FilterChip, 'Bookmarks'));
      await tester.pump();
      expect(find.text('5 entries'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'tara');
      await tester.pump();
      expect(find.text('1 entry'), findsOneWidget);
      expect(find.textContaining('Țara și oamenii'), findsOneWidget);
    });

    testWidgets('copies what is shown as Markdown', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      await pump(tester, marks);
      await tester.enterText(find.byType(TextField), 'about');
      await tester.pump();
      await tester.tap(find.byType(PopupMenuButton<VoidCallback>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy what is shown'));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
      // The marks here belong to books that are not in the database.
      expect(copied, contains('# Vellum highlights'));
    });

    testWidgets('builds only the rows in view of 10,000', (tester) async {
      await pump(tester, [
        for (var i = 0; i < 10000; i++)
          mark(MarkKind.highlight, 'Book ${i % 50}', quote: 'line $i'),
      ]);
      expect(find.text('10000 entries'), findsOneWidget);
      expect(find.byType(InkWell).evaluate().length, lessThan(80));
    });
  });
}
