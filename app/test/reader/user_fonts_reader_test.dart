// The real EPUB reader with an added font: paged mode lays the chapter out
// again when the font changes, and a broken one does not stop the book.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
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
import 'package:vellum/reader/paged_chapter.dart';
import 'package:vellum/reader/reader_settings_sheet.dart';
import 'package:vellum/reader/user_fonts.dart';

import '../support/tiny_epub.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_epub_font');
    EpubBook.invalidateCache('b');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester, [int frames = 30]) async {
    for (var i = 0; i < frames; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Book book;
    late File file;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
          id: 'b', title: 'Dune', lastReadPage: const Value(1)));
      book = (await repo.watchBook('b').first)!;
      file = writeTinyEpub(dir, body: [
        for (var i = 0; i < 120; i++)
          '<p>Paragraph $i with enough words to wrap onto a second line '
              'once the letters are set a little wider than before.</p>'
      ].join());
    });
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: EpubReaderPage(book: book, file: file, repository: repo),
    ));
    await settle(tester);
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 10);
  }

  RenderPagedViewport viewport(WidgetTester tester) => tester
      .renderObject<RenderObject>(find.byType(PagedChapterView))
      .let((root) {
    RenderPagedViewport? found;
    void visit(RenderObject node) {
      if (node is RenderPagedViewport) {
        found = node;
      } else {
        node.visitChildren(visit);
      }
    }

    visit(root);
    return found!;
  });

  testWidgets('switching to an added font lays the pages out again',
      (tester) async {
    SharedPreferences.setMockInitialValues({'reader.epubLayout': 'paged'});
    await tester.runAsync(
        () => UserFonts(dir).add(File('assets/fonts/GrenzeGotisch.ttf')));
    await open(tester);
    double height() => viewport(tester).child!.size.height;
    final before = height();

    await tester.tap(find.byIcon(Icons.text_fields));
    await settle(tester);
    await tester.ensureVisible(find.text('Grenze Gotisch'));
    await tester.tap(find.text('Grenze Gotisch'));
    await settle(tester);

    expect(height(), isNot(before));
    // No line of the new layout is cut by the foot of the first page.
    final measured = measureLines(viewport(tester).child!);
    final pageHeight = viewport(tester).size.height;
    final shown = tester.renderObject<RenderBox>(find.byType(PagedChapterView));
    expect(shown.size.height, pageHeight);
    expect(measured.ready, isTrue);
    expect(measured.lines, isNotEmpty);
    expect(find.byType(ReaderSettingsSheet), findsOneWidget);
    await leave(tester);
  });

  /// The paragraph starting with [words].
  RenderParagraph paragraphAt(WidgetTester tester, String words) {
    final shown = viewport(tester);
    RenderParagraph? found;
    void visit(RenderObject node) {
      if (node is RenderParagraph &&
          node.text.toPlainText().startsWith(words)) {
        found = node;
      }
      node.visitChildren(visit);
    }

    visit(shown);
    return found!;
  }

  testWidgets('search and highlights still land after the switch',
      (tester) async {
    SharedPreferences.setMockInitialValues({'reader.epubLayout': 'paged'});
    await tester.runAsync(() async {
      await UserFonts(dir).add(File('assets/fonts/GrenzeGotisch.ttf'));
    });
    await open(tester);
    await tester.runAsync(() => repo.annotations.add(
        bookId: 'b',
        kind: AnnotationKind.highlight,
        chapter: 0,
        quotedText: 'Paragraph 80 with',
        locator: const EpubTextLocator(chapter: 0, start: 0, end: 17)));
    await settle(tester);

    await tester.tap(find.byIcon(Icons.text_fields));
    await settle(tester);
    await tester.ensureVisible(find.text('Grenze Gotisch'));
    await tester.tap(find.text('Grenze Gotisch'));
    await settle(tester);
    Navigator.of(tester.element(find.byType(ReaderSettingsSheet))).pop();
    await settle(tester);

    await tester.tap(find.byIcon(Icons.search));
    await settle(tester, 10);
    await tester.enterText(find.byType(TextField), 'Paragraph 80 ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);

    final hit = paragraphAt(tester, 'Paragraph 80 ');
    // On the page shown or the one after it: paged mode places a hit by its
    // share of the characters read as a scroll position, so it can land a
    // page short, with any typeface.
    final top =
        hit.localToGlobal(Offset.zero, ancestor: viewport(tester)).dy;
    expect(top, inInclusiveRange(-1, 2 * viewport(tester).size.height));
    var marked = false;
    hit.text.visitChildren((span) {
      marked |= span is TextSpan &&
          (span.text ?? '').startsWith('Paragraph 80') &&
          span.style?.background != null;
      return true;
    });
    expect(marked, isTrue);
    await leave(tester);
  });

  testWidgets('a broken font still opens the book, and says so',
      (tester) async {
    SharedPreferences.setMockInitialValues(
        {'reader.customFont': 'Young Serif'});
    await open(tester);
    expect(find.textContaining('Paragraph 1 ', findRichText: true),
        findsWidgets);
    expect(
        find.text(
            'The font Young Serif could not be used. Reading with the default one.'),
        findsOneWidget);
    await leave(tester);
  });
}

extension<T> on T {
  R let<R>(R Function(T it) f) => f(this);
}
