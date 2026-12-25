// What the EPUB reader writes as you leave it: your place, right after a scroll
// or in the middle of an auto-scrolled chapter, and the end of the sitting. The
// real page, over a small
// book (a chapter short enough that HtmlWidget builds it in place).
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/reader/annotations/annotation_locator.dart';
import 'package:vellum/reader/epub_book.dart';
import 'package:vellum/reader/epub_reader_page.dart';

import '../support/tiny_epub.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_epub_place');
    EpubBook.invalidateCache('b');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester, [int frames = 25]) async {
    for (var i = 0; i < frames; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<ScrollPosition> open(WidgetTester tester,
      {AnnotationLocator? openAt}) async {
    SharedPreferences.setMockInitialValues({});
    // Wide enough for every action to be on the bar.
    tester.view.physicalSize = const Size(1600, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Book book;
    late File file;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
          id: 'b',
          title: 'Dune',
          readingProgress: const Value(0),
          lastReadPage: const Value(1)));
      book = (await repo.watchBook('b').first)!;
      file = writeTinyEpub(dir,
          body: [for (var i = 0; i < 120; i++) '<p>Paragraph $i.</p>'].join());
    });
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: EpubReaderPage(
          book: book, file: file, repository: repo, openAt: openAt),
    ));
    await settle(tester);
    return tester
        .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .controller!
        .position;
  }

  Future<double?> saved(WidgetTester tester) async {
    late Book book;
    await tester.runAsync(
        () async => book = (await repo.watchBook('b').first)!);
    return book.readingProgress;
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 10);
  }

  testWidgets('a look at a highlight leaves the saved place alone',
      (tester) async {
    final position = await open(tester,
        openAt: const EpubScrollLocator(chapter: 0, fraction: 0.5));
    expect(position.pixels, closeTo(position.maxScrollExtent / 2, 1));
    // A nudge to read around it is still a look.
    position.jumpTo(position.pixels + 40);
    await tester.pump(const Duration(seconds: 1));
    await leave(tester);
    expect(await saved(tester), 0);
  });

  testWidgets('reading on from a highlight saves again', (tester) async {
    final position = await open(tester,
        openAt: const EpubScrollLocator(chapter: 0, fraction: 0.2));
    position.jumpTo(position.maxScrollExtent * 0.8);
    await tester.pump(const Duration(milliseconds: 300));
    await leave(tester);
    expect(await saved(tester), closeTo(0.8, 0.01));
  });

  testWidgets('leaving right after a scroll keeps the place', (tester) async {
    final position = await open(tester);
    position.jumpTo(position.maxScrollExtent / 2);
    await tester.pump(const Duration(milliseconds: 300));
    await leave(tester);
    expect(await saved(tester), closeTo(0.5, 0.01));
  });

  testWidgets('auto-scroll saves as it goes, and on leaving', (tester) async {
    final position = await open(tester);
    await tester.tap(find.byIcon(Icons.play_circle_outline));
    for (var i = 0; i < 3 * 60 * 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final at = position.pixels / position.maxScrollExtent;
    expect(at, greaterThan(0.2), reason: 'it did scroll');
    expect(await saved(tester), closeTo(at, 0.02),
        reason: 'before leaving: an app that is killed keeps it too');
    await tester.pump(const Duration(milliseconds: 100));
    await leave(tester);
    expect(await saved(tester), closeTo(at, 0.02));
  });

  testWidgets('leaving without moving saves nothing', (tester) async {
    await open(tester);
    await leave(tester);
    expect(await saved(tester), 0);
  });

  testWidgets('the sitting ends with the app off the screen', (tester) async {
    Future<int> sittingsOpen() async {
      await settle(tester, 5);
      late List<ReadingSession> all;
      await tester.runAsync(() async =>
          all = await repo.db.select(repo.db.readingSessions).get());
      return all.where((s) => s.open).length;
    }

    void goes(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);

    await open(tester);
    expect(await sittingsOpen(), 1);
    goes([
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);
    expect(await sittingsOpen(), 0);
    goes([
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    expect(await sittingsOpen(), 1);
    await leave(tester);
    expect(await sittingsOpen(), 0);
  });
}
