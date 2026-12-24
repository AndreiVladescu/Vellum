// A book with a PDF and an EPUB: each file opens at its own place, not at the
// place of whichever was read last.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/book_detail/read_button.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/reader/epub_reader_page.dart';
import 'package:vellum/reader/reader_page.dart';

import '../support/tiny_epub.dart';

/// Notes the pages pushed, and takes a reader away again before it is built:
/// the page itself is not what is tested, and a PDF needs pdfium.
class _Pushes extends NavigatorObserver {
  final pages = <MaterialPageRoute<dynamic>>[];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previous) {
    if (route is! MaterialPageRoute) return;
    pages.add(route);
    if (previous != null) {
      scheduleMicrotask(() => navigator!.removeRoute(route));
    }
  }
}

const _pages = 560;
const _chapters = 24;

void main() {
  late Directory dir;
  late LibraryRepository repo;
  setUp(() => dir = Directory.systemTemp.createTempSync('vellum_two_files'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> tick(WidgetTester tester) async {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
  }

  /// Taps Read (and [menuItem], when there is a choice of files), answers the
  /// dialog with [answer] if one is expected, and returns the reader pushed.
  Future<Widget> open(
    WidgetTester tester, {
    String? menuItem,
    Type? answer,
    List<String> formats = const ['pdf', 'epub'],
    required Future<void> Function() history,
  }) async {
    late Book book;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      writeTinyEpub(dir, name: 'x.epub', chapters: _chapters);
      final db = repo.db;
      await db.into(db.books).insert(BooksCompanion.insert(
          id: 'b', title: 'Dune', pageCount: const Value(_pages)));
      for (final f in formats) {
        await db.into(db.bookFiles).insert(BookFilesCompanion.insert(
            id: f, bookId: 'b', format: f, path: 'x.$f', sizeBytes: 1, sha256: f));
      }
      await history();
      book = (await repo.watchBook('b').first)!;
    });
    final pushes = _Pushes();
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [pushes],
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(body: ReadButton(book: book, repository: repo)),
    ));
    for (var i = 0; i < 5; i++) {
      await tick(tester);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.byWidgetPredicate((w) =>
        w is Icon && (w.icon == Icons.play_arrow || w.icon == Icons.menu_book)));
    if (menuItem != null) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.textContaining(menuItem).first);
    }
    if (answer != null) {
      for (var i = 0; i < 25; i++) {
        await tick(tester);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.tap(find.descendant(
          of: find.byType(AlertDialog), matching: find.byType(answer)));
    }
    for (var i = 0; i < 50 && pushes.pages.length < 2; i++) {
      await tick(tester);
      await tester.pump();
    }
    expect(pushes.pages, hasLength(2), reason: 'no reader was opened');
    final page =
        pushes.pages.last.builder(tester.element(find.byType(ReadButton)));
    // Lets drift close its streams outside the fake clock.
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(seconds: 1));
    return page;
  }

  // What each reader writes as you read.
  Future<void> readPdf(int page) async {
    await repo.saveReadingPosition('b', page, _pages);
    await repo.readingPositions.saveFilePosition(
        fileId: 'pdf', bookId: 'b', progress: page / _pages, page: page);
  }

  Future<void> readEpub(int chapter, double fraction) async {
    await repo.saveEpubPosition('b',
        chapterIndex: chapter - 1,
        chapterCount: _chapters,
        scrollFraction: fraction);
    await repo.readingPositions.saveFilePosition(
        fileId: 'epub',
        bookId: 'b',
        progress: (chapter - 1 + fraction) / _chapters,
        page: chapter,
        scroll: fraction);
  }

  Future<void> otherDeviceAt(String unit, int page, double progress) =>
      repo.db.into(repo.db.remoteReadingPositions).insert(
          RemoteReadingPositionsCompanion.insert(
              bookId: 'b',
              deviceId: 'phone',
              progress: Value(progress),
              page: Value(page),
              unit: Value(unit),
              updatedAt: DateTime(2026, 11)));

  int? pdfOpensAt(Widget page) =>
      (page as ReaderPage).initialPage ?? page.book.lastReadPage;

  ({int chapter, double fraction}) epubOpensAt(Widget page) {
    final book = (page as EpubReaderPage).book;
    final at = epubPositionFrom(
        progress: book.readingProgress,
        lastReadPage: book.lastReadPage,
        chapterCount: _chapters);
    return (chapter: at.chapter + 1, fraction: at.fraction);
  }

  testWidgets('the PDF reopens at its page after some of the EPUB',
      (tester) async {
    final page = await open(tester, menuItem: 'PDF', history: () async {
      await readPdf(214);
      await readEpub(3, 0.5);
    });
    expect(pdfOpensAt(page), 214);
  });

  testWidgets('the EPUB reopens in its chapter after some of the PDF',
      (tester) async {
    final page = await open(tester, menuItem: 'EPUB', history: () async {
      await readEpub(3, 0.5);
      await readPdf(214);
    });
    final at = epubOpensAt(page);
    expect(at.chapter, 3);
    expect(at.fraction, closeTo(0.5, 1e-6));
  });

  testWidgets('"Start at the beginning" does', (tester) async {
    final page = await open(tester,
        menuItem: 'EPUB', answer: TextButton, history: () => readPdf(214));
    expect(epubOpensAt(page), (chapter: 1, fraction: 0.0));
  });

  testWidgets('the offered place in the other file is where it opens',
      (tester) async {
    final page = await open(tester,
        menuItem: 'EPUB', answer: FilledButton, history: () => readPdf(214));
    // 214 of 560 pages is 38% of 24 chapters.
    final at = epubOpensAt(page);
    expect(at.chapter, 9);
    expect(at.fraction, closeTo(0, 1e-6));
  });

  testWidgets('a jump accepted from another device beats the file\'s place',
      (tester) async {
    final page = await open(tester, menuItem: 'PDF', answer: FilledButton,
        history: () async {
      await readPdf(214);
      await readEpub(3, 0.5);
      await otherDeviceAt('page', 300, 300 / _pages);
    });
    expect(pdfOpensAt(page), 300);
    late FilePosition? kept;
    await tester.runAsync(
        () async => kept = await repo.readingPositions.positionOf('pdf'));
    expect(kept?.lastReadPage, 300, reason: 'and it is not asked again');
  });

  testWidgets('a book with one file opens at the book\'s place',
      (tester) async {
    final page = await open(tester,
        formats: ['epub'], history: () async {
      // No place for the file, as for a book read before those were kept.
      await repo.saveEpubPosition('b',
          chapterIndex: 6, chapterCount: _chapters, scrollFraction: 0.25);
    });
    expect(epubOpensAt(page).chapter, 7);
  });

  testWidgets('two files, neither with a place: the book\'s place stands',
      (tester) async {
    final page = await open(tester,
        menuItem: 'PDF',
        history: () => repo.saveReadingPosition('b', 214, _pages));
    expect(pdfOpensAt(page), 214);
  });
}
