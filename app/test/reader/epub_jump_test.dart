// Jumping to a place in a paged EPUB: the page shown must be the one the words
// are on. The real reader over a small book of numbered words, so every place
// in it can be named (a chapter short enough that HtmlWidget builds in place).
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
import 'package:vellum/reader/tts/tts_engine.dart';

import '../support/tiny_epub.dart';

/// Says nothing; each sentence ends when the test says so.
class _SilentEngine implements TtsEngine {
  Completer<bool>? _sentence;
  String spoken = '';

  void finishSentence() {
    final sentence = _sentence;
    _sentence = null;
    sentence?.complete(true);
  }

  @override
  Future<bool> speak(String text) {
    spoken = text;
    return (_sentence = Completer<bool>()).future;
  }

  @override
  Future<void> stop() async {
    final sentence = _sentence;
    _sentence = null;
    if (sentence != null && !sentence.isCompleted) sentence.complete(false);
  }

  @override
  Future<bool> isAvailable() async => true;
  @override
  Future<List<TtsVoice>> voices() async => const [];
  @override
  Future<void> setRate(double multiplier) async {}
  @override
  Future<void> setLanguage(String language) async {}
  @override
  Future<void> setVoice(TtsVoice? voice) async {}
  @override
  String? get lastError => null;
  @override
  Future<void> dispose() async {}
}

/// Long paragraphs, short ones and headings, as a book has them: how far a word
/// is through the text is not how far it is down the page.
final _body = () {
  final out = StringBuffer('<p><a href="#later">Onward</a></p>');
  var word = 0;
  for (var p = 0; p < 60; p++) {
    final words = p.isEven ? 30 : 3;
    if (p == 41) out.write('<h2 id="later">Later</h2>');
    out.write('<p>');
    for (var i = 0; i < words; i++) {
      // A sentence every ten words.
      out.write('w${word.toString().padLeft(4, '0')}${i % 10 == 9 ? '.' : ''} ');
      word++;
    }
    out.write('</p>');
  }
  return out.toString();
}();

final _plain = stripHtml('<body>$_body</body>');

void main() {
  late Directory dir;
  late LibraryRepository repo;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_epub_jump');
    EpubBook.invalidateCache('b');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester, [int frames = 12]) async {
    for (var i = 0; i < frames; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> open(
    WidgetTester tester, {
    double fontSize = 17,
    String layout = 'paged',
    TtsEngine? engine,
    AnnotationLocator? openAt,
    Future<void> Function()? seed,
  }) async {
    SharedPreferences.setMockInitialValues({
      'reader.epubLayout': layout,
      'reader.fontSize': fontSize,
    });
    tester.view.physicalSize = const Size(1600, 700);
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
      await seed?.call();
      book = (await repo.watchBook('b').first)!;
      file = writeTinyEpub(dir, body: _body);
    });
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: EpubReaderPage(
          book: book,
          file: file,
          repository: repo,
          ttsEngine: engine,
          openAt: openAt),
    ));
    await settle(tester, 25);
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 10);
  }

  RenderPagedViewport viewport(WidgetTester tester) =>
      tester.allRenderObjects.whereType<RenderPagedViewport>().toSet().single;

  /// Whether the first letter of [words] is on the page being shown.
  bool onPage(WidgetTester tester, String words) {
    final page = viewport(tester);
    final visible = page.describeApproximatePaintClip(page.child!)!;
    for (final p in tester.allRenderObjects.whereType<RenderParagraph>()) {
      final at = p.text.toPlainText().indexOf(words.split(' ').first);
      if (at < 0) continue;
      final box = p
          .getBoxesForSelection(
              TextSelection(baseOffset: at, extentOffset: at + 1))
          .first
          .toRect();
      final y = MatrixUtils.transformRect(p.getTransformTo(page.child), box)
          .center
          .dy;
      return y >= visible.top && y <= visible.bottom;
    }
    fail('$words is not in the chapter');
  }

  Future<void> search(WidgetTester tester, String query) async {
    if (find.byType(TextField).evaluate().isEmpty) {
      await tester.tap(find.byIcon(Icons.search));
      await settle(tester, 3);
    }
    await tester.enterText(find.byType(TextField), query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
  }

  /// The words either side of each page break, found by turning every page.
  Future<List<String>> straddling(WidgetTester tester) async {
    final starts = <double>[];
    while (true) {
      final page = viewport(tester);
      final top = page.describeApproximatePaintClip(page.child!)!.top;
      if (starts.isNotEmpty && top == starts.last) break;
      starts.add(top);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester, 6);
    }
    final page = viewport(tester);
    final tops = <String, double>{};
    for (final p in tester.allRenderObjects.whereType<RenderParagraph>()) {
      for (final m in RegExp(r'w\d{4}').allMatches(p.text.toPlainText())) {
        final box = p
            .getBoxesForSelection(
                TextSelection(baseOffset: m.start, extentOffset: m.start + 1))
            .first
            .toRect();
        tops[m[0]!] = MatrixUtils.transformRect(
                p.getTransformTo(page.child), box)
            .center
            .dy;
      }
    }
    final words = tops.keys.toList()..sort();
    final out = <String>[];
    for (final start in starts.skip(1)) {
      final next = words.indexWhere((w) => tops[w]! >= start);
      if (next <= 0) continue;
      final from = _plain.indexOf(words[next - 1]);
      out.add(_plain.substring(
          from, _plain.indexOf(words[next]) + words[next].length));
    }
    return out;
  }

  for (final layout in ['paged', 'scrolled']) {
    testWidgets('a book opened at a highlight shows it, $layout, unsaved',
        (tester) async {
      for (final word in ['w0300', 'w0610', 'w0900']) {
        final start = _plain.indexOf(word);
        await open(tester,
            layout: layout,
            openAt: EpubTextLocator(chapter: 0, start: start, end: start + 5));
        if (layout == 'paged') {
          expect(onPage(tester, word), isTrue, reason: word);
        } else {
          final view = tester.getRect(find.byType(SingleChildScrollView));
          final at = tester.allRenderObjects
              .whereType<RenderParagraph>()
              .firstWhere((p) => p.text.toPlainText().contains(word));
          final i = at.text.toPlainText().indexOf(word);
          final box = at
              .getBoxesForSelection(
                  TextSelection(baseOffset: i, extentOffset: i + 1))
              .first
              .toRect();
          final y = at.localToGlobal(box.center).dy;
          // A quarter of the way down, unless the chapter ends first.
          expect(y, inInclusiveRange(view.top, view.top + view.height * 0.6),
              reason: word);
        }
        await leave(tester);
        final book = await tester.runAsync(() => repo.watchBook('b').first);
        expect(book!.readingProgress, 0);
      }
    });
  }

  for (final fontSize in [14.0, 20.0, 28.0]) {
    testWidgets('a search result opens on its page, at size $fontSize',
        (tester) async {
      await open(tester, fontSize: fontSize);
      final total = RegExp(r'w\d{4}').allMatches(_plain).length;
      final missed = <String>[];
      for (var n = 7; n < total; n += 37) {
        final word = 'w${n.toString().padLeft(4, '0')}';
        await search(tester, word);
        if (!onPage(tester, word)) missed.add(word);
      }
      expect(missed, isEmpty);
      await leave(tester);
    });
  }

  testWidgets('a match across two pages opens on the one it starts on',
      (tester) async {
    await open(tester);
    final pairs = await straddling(tester);
    expect(pairs, isNotEmpty);
    for (final words in pairs) {
      await search(tester, words);
      expect(onPage(tester, words), isTrue, reason: words);
    }
    await leave(tester);
  });

  testWidgets('a highlight in the list opens on its page', (tester) async {
    final places = ['w0214', 'w0460', 'w0733', 'w0871'];
    await open(tester, seed: () async {
      for (final word in places) {
        final at = _plain.indexOf(word);
        await repo.annotations.add(
          bookId: 'b',
          kind: AnnotationKind.highlight,
          chapter: 0,
          locator: EpubTextLocator(chapter: 0, start: at, end: at + 5),
          quotedText: word,
        );
      }
    });
    for (final word in places) {
      await tester.tap(find.byIcon(Icons.list_alt));
      await settle(tester);
      await tester.tap(find.textContaining(word).last);
      await settle(tester);
      expect(onPage(tester, word), isTrue, reason: word);
    }
    await leave(tester);
  });

  testWidgets('a bookmark opens on the page it was made on', (tester) async {
    await open(tester, fontSize: 24);
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester, 6);
    }
    final there = viewport(tester).anchor;
    final shown = viewport(tester)
        .describeApproximatePaintClip(viewport(tester).child!)!
        .top;
    await tester.tap(find.byIcon(Icons.bookmark_outline));
    await settle(tester);
    await search(tester, 'w0900');
    await tester.tap(find.byIcon(Icons.close));
    await settle(tester);
    await tester.tap(find.byIcon(Icons.list_alt));
    await settle(tester);
    await tester.tap(find.byType(ListTile).first);
    await settle(tester);
    expect(viewport(tester).anchor, isNot(there));
    expect(
      viewport(tester)
          .describeApproximatePaintClip(viewport(tester).child!)!
          .top,
      shown,
    );
    await leave(tester);
  });

  testWidgets('a link to a place in the chapter turns to it', (tester) async {
    await open(tester);
    expect(onPage(tester, 'Later'), isFalse);
    await tester.tapOnText(find.textRange.ofSubstring('Onward'));
    await settle(tester);
    expect(onPage(tester, 'Later'), isTrue);
    await leave(tester);
  });

  testWidgets('scrolled mode puts a search result on screen', (tester) async {
    await open(tester, layout: 'scrolled');
    final position = tester
        .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .controller!
        .position;
    for (final word in ['w0214', 'w0562', 'w0858']) {
      await search(tester, word);
      final p = tester.allRenderObjects
          .whereType<RenderParagraph>()
          .firstWhere((p) => p.text.toPlainText().contains(word));
      final at = p.text.toPlainText().indexOf(word);
      final box = p
          .getBoxesForSelection(
              TextSelection(baseOffset: at, extentOffset: at + 1))
          .first
          .toRect();
      final y = p.localToGlobal(box.center).dy;
      // A quarter of the way down the view, under the bar.
      expect(y, closeTo(56 + position.viewportDimension * 0.25, 40),
          reason: word);
    }
    await leave(tester);
  });

  testWidgets('read aloud keeps the sentence being spoken on the page',
      (tester) async {
    final engine = _SilentEngine();
    await open(tester, engine: engine);
    await tester.tap(find.byIcon(Icons.record_voice_over_outlined));
    await settle(tester);
    final missed = <String>[];
    for (var i = 0; i < 70; i++) {
      final first = RegExp(r'w\d{4}|Later|Onward').firstMatch(engine.spoken)?[0];
      if (first != null && !onPage(tester, first)) missed.add(first);
      engine.finishSentence();
      await settle(tester, 6);
    }
    expect(missed, isEmpty);
    await leave(tester);
  });

  testWidgets('read aloud starts from the top of the page', (tester) async {
    final engine = _SilentEngine();
    await open(tester, engine: engine);
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester, 6);
    }
    final page = viewport(tester)
        .describeApproximatePaintClip(viewport(tester).child!)!;
    await tester.tap(find.byIcon(Icons.record_voice_over_outlined));
    await settle(tester);
    final words =
        RegExp(r'w\d{4}').allMatches(engine.spoken).map((m) => m[0]!).toList();
    expect(words.any((w) => onPage(tester, w)), isTrue,
        reason: 'spoke "${engine.spoken}" with the page at ${page.top}');
    await tester.tap(find.byIcon(Icons.stop_circle_outlined));
    await leave(tester);
  });
}
