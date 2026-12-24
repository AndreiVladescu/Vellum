// What is selected on an EPUB page is what gets stored, looked up and asked
// about — wherever in the chapter it is. Offsets counted on the page are not
// offsets in the chapter's text, and used to be taken for them.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/reader/annotations/annotation_locator.dart';
import 'package:vellum/reader/annotations/epub_highlight_html.dart';
import 'package:vellum/reader/epub_book.dart';
import 'package:vellum/reader/epub_reader_page.dart';
import 'package:vellum/reader/epub_selection.dart';

import '../support/tiny_epub.dart';

void main() {
  group('locateSelection', () {
    const plain = 'One fish. Two fish. Red fish, blue fish.';

    test('takes the occurrence at the place it was selected', () {
      for (final at in [4, 14, 24, 35]) {
        final found = locateSelection(
          plain: plain,
          selected: 'fish',
          lettersBefore: lettersIn(plain.substring(0, at)),
        );
        expect(found, (start: at, end: at + 4, quote: 'fish'));
      }
    });

    test('paragraphs run together on the page come back apart', () {
      expect(
        locateSelection(plain: plain, selected: 'fish.Two', lettersBefore: 3),
        (start: 4, end: 13, quote: 'fish. Two'),
      );
    });

    test('nothing selected, or words the text has not got, is null', () {
      expect(locateSelection(plain: plain, selected: ' \n', lettersBefore: 0),
          isNull);
      expect(locateSelection(plain: plain, selected: 'cat', lettersBefore: 0),
          isNull);
    });
  });

  testWidgets('the text under a chapter counts as its selection does',
      (tester) async {
    const html = '<h1>Title</h1><p>The <b>very</b><br/>best&#160;one.</p>'
        '<ul><li>First</li><li>Second</li></ul>'
        '<table><tr><td>a</td><td>b</td></tr></table><p>Last word</p>';
    final area = GlobalKey<SelectionAreaState>();
    final notifier = SelectionListenerNotifier();
    addTearDown(notifier.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SelectionArea(
          key: area,
          child: SelectionListener(
              selectionNotifier: notifier, child: HtmlWidget(html)),
        ),
      ),
    ));
    await tester.pump();
    area.currentState!.selectableRegion.selectAll();
    await tester.pump();
    final text = selectableText(area.currentContext!.findRenderObject()!);
    expect(notifier.selection.range!.endOffset, text.length);
    expect(lettersIn(text), lettersIn(stripHtml(html)));
  });

  group('the reader', () {
    late Directory dir;
    late LibraryRepository repo;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('vellum_epub_selection');
      EpubBook.invalidateCache('b');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 25; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    Future<void> open(WidgetTester tester, String body) async {
      SharedPreferences.setMockInitialValues({});
      // Wide enough for every action to be on the bar.
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late Book book;
      late File file;
      await tester.runAsync(() async {
        repo = await LibraryRepository.forTesting(
            VellumDatabase(NativeDatabase.memory()), dir);
        await repo.db
            .into(repo.db.books)
            .insert(BooksCompanion.insert(id: 'b', title: 'Moby'));
        book = (await repo.watchBook('b').first)!;
        file = writeTinyEpub(dir,
            head: '<title>Chapter One: Loomings</title>', body: body);
      });
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: EpubReaderPage(book: book, file: file, repository: repo),
      ));
      await settle(tester);
    }

    /// Drags a mouse from one end of the paragraph saying [text] to the other.
    Future<void> selectParagraph(WidgetTester tester, String text,
        {bool backwards = false}) async {
      final paragraph = find.textContaining(text, findRichText: true).last;
      await tester.ensureVisible(paragraph);
      await tester.pump();
      final box = tester.getRect(paragraph);
      final ends = [
        box.centerLeft + const Offset(1, 0),
        box.centerRight - const Offset(1, 0),
      ];
      final gesture = await tester.startGesture(
          backwards ? ends.last : ends.first,
          kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.moveTo(box.center);
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.moveTo(backwards ? ends.first : ends.last);
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<void> doubleClick(WidgetTester tester, String text) async {
      final word = find.textContaining(text, findRichText: true).last;
      await tester.ensureVisible(word);
      await tester.pump();
      final at = tester.getTopLeft(word) + const Offset(6, 10);
      final gesture =
          await tester.startGesture(at, kind: PointerDeviceKind.mouse);
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.down(at);
      await gesture.up();
      await settle(tester);
    }

    /// Marks the selection, closes the book, and returns what was stored.
    Future<Annotation> highlight(WidgetTester tester) async {
      await tester.tap(find.byIcon(Icons.format_color_text).first);
      await settle(tester);
      late List<Annotation> all;
      await tester.runAsync(() async =>
          all = await repo.db.select(repo.db.annotations).get());
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      return all.single;
    }

    // Twenty paragraphs in, all ending the same way, with entities on the way.
    final body = [
      for (var i = 0; i < 20; i++)
        '<p>Day $i&mdash;the ship sailed&#160;on. Whale ahead!</p>',
      '<p>Whale ahead, cried Ahab.</p>',
      '<p>Whale behind, said Starbuck.</p>',
    ].join('\n');

    testWidgets('highlights the word under the mouse, far down a chapter',
        (tester) async {
      await open(tester, body);
      await doubleClick(tester, 'Whale ahead, cried');
      expect(find.byTooltip('Look up “Whale”'), findsOneWidget);
      final stored = await highlight(tester);
      expect(stored.quotedText, 'Whale');

      // And at that word, not at one of the others.
      final plain = stripHtml(body);
      final at = AnnotationLocator.decode(stored.locator)! as EpubTextLocator;
      expect(at.start, plain.indexOf('Whale ahead, cried'));
      final painted = withHighlights(body, [stored], 0);
      expect(painted, contains('>Whale</mark> ahead, cried'));
      expect('<mark'.allMatches(painted), hasLength(1));
    });

    testWidgets('a passage dragged over, in either direction', (tester) async {
      await open(tester, body);
      await selectParagraph(tester, 'said Starbuck', backwards: true);
      expect((await highlight(tester)).quotedText,
          'Whale behind, said Starbuck.');
    });
  });
}
