// Two pages side by side, in the real reader over a real PDF. The arithmetic is
// in page_spreads_test.dart; this is whether the view, the counter and what is
// saved agree with it.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/reader/annotations/annotation_locator.dart';
import 'package:vellum/reader/annotations/annotation_store.dart';
import 'package:vellum/reader/tts/tts_engine.dart';

import '../support/pdf_reader.dart';

const _two = {'reader.pdfMode': 'paged', 'reader.pdfPages': 'two'};
const _auto = {'reader.pdfMode': 'paged', 'reader.pdfPages': 'auto'};
const _onItsSide = Size(1280, 800);
const _upright = Size(800, 1280);

/// A voice that says a sentence until told it has finished.
class _Voice implements TtsEngine {
  String said = '';
  Completer<bool>? _saying;

  void finish() => _saying?.complete(true);

  @override
  String? get lastError => null;
  @override
  Future<bool> speak(String text) {
    said = text;
    return (_saying = Completer<bool>()).future;
  }

  @override
  Future<void> stop() async {
    if (_saying case final saying? when !saying.isCompleted) {
      saying.complete(false);
    }
  }

  @override
  Future<void> dispose() => stop();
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
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> done(PdfReader reader) async {
    await reader.close();
    await reader.closeDatabase();
  }

  /// Both pages whole and nothing else in the middle of the window.
  void expectShown(PdfReader reader, List<int> pages) {
    expect(reader.onScreen, pages);
    for (final page in pages) {
      expect(reader.shows(page), isTrue, reason: 'page $page is cut off');
    }
  }

  testWidgets('turning by key, edge and swipe goes a pair at a time',
      (tester) async {
    final reader =
        await PdfReader.open(tester, sizes: List.filled(9, a4), prefs: _two);
    expectShown(reader, [1]);
    final alone = reader.controller.currentZoom;

    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await reader.settle();
    expectShown(reader, [2, 3]);
    expect(find.text('2–3 / 9'), findsOneWidget);
    // Drawn as finely as shown and hardly more: pdfrx's own 200 dpi (2.8) for
    // six pages at a time is what a phone or a tablet has no memory for.
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
    final scale = viewer.params.getPageRenderingScale!(
        tester.element(find.byType(PdfViewer)),
        reader.controller.pages[1],
        reader.controller,
        200 / 72);
    expect(scale, inInclusiveRange(alone, alone + 0.25));
    expect(reader.controller.currentZoom, closeTo(alone, 1e-6),
        reason: 'the cover is drawn at the size of the pages after it');

    await tester.tap(find.byIcon(Icons.chevron_right));
    await reader.settle();
    expectShown(reader, [4, 5]);

    final centre = tester.getCenter(find.byType(Scaffold).first);
    await tester.dragFrom(centre, const Offset(-200, 0));
    await reader.settle();
    expectShown(reader, [6, 7]);
    await tester.dragFrom(centre, const Offset(200, 0));
    await reader.settle();
    expectShown(reader, [4, 5]);
    expect((await reader.book()).lastReadPage, 4);

    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await reader.settle();
    expectShown(reader, [8, 9]);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await reader.settle();
    expectShown(reader, [1]);
    await done(reader);
  });

  testWidgets('the last pair is the end of the book, and the sitting counts it',
      (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(9, a4), lastReadPage: 4, prefs: _two);
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await reader.settle(15);
    }
    expectShown(reader, [8, 9]);
    final book = await reader.book();
    expect(book.lastReadPage, 9);
    expect(book.readingProgress, 1.0);
    await reader.close();
    final sittings = (await tester.runAsync(
        () => reader.repo.db.select(reader.repo.db.readingSessions).get()))!;
    expect(sittings, hasLength(1));
    expect([sittings.single.startPage, sittings.single.endPage], [4, 9],
        reason: 'what one page at a time would have counted');
    await reader.closeDatabase();
  });

  testWidgets('a last page alone', (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(6, a4), lastReadPage: 5, prefs: _two);
    expectShown(reader, [4, 5]);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await reader.settle();
    expectShown(reader, [6]);
    expect((await reader.book()).readingProgress, 1.0);
    await done(reader);
  });

  testWidgets('a place from a one-page device is not moved by looking at it',
      (tester) async {
    for (final page in [4, 5]) {
      final reader = await PdfReader.open(tester,
          sizes: List.filled(9, a4), lastReadPage: page, prefs: _two);
      expectShown(reader, [4, 5]);
      final book = await reader.book();
      expect(book.lastReadPage, page);
      expect(book.readingProgress, page / 9);
      final file = await tester
          .runAsync(() => reader.repo.readingPositions.positionOf('f'));
      expect(file!.lastReadPage, page);
      await done(reader);
    }
  });

  testWidgets('Automatic follows the window, and turning a tablet keeps the '
      'place', (tester) async {
    final reader = await PdfReader.open(tester,
        window: _upright,
        sizes: List.filled(9, a4),
        lastReadPage: 5,
        prefs: _auto);
    expectShown(reader, [5]);
    final alone = reader.controller.currentZoom;
    for (var i = 0; i < 3; i++) {
      await reader.resize(_onItsSide);
      expectShown(reader, [4, 5]);
      expect(reader.page, 5);
      expect(reader.controller.currentZoom, closeTo((800 - 56) / 858, 1e-3));
      await reader.resize(_upright);
      expectShown(reader, [5]);
      expect(reader.controller.currentZoom, closeTo(alone, 1e-3));
      expect(reader.page, 5);
    }
    expect((await reader.book()).lastReadPage, 5);

    // And a window's edge dragged about without crossing the line.
    await reader.resize(_onItsSide);
    for (final width in [1240.0, 1100.0, 1000.0, 1150.0]) {
      await reader.resize(Size(width, 800));
      expectShown(reader, [4, 5]);
    }
    await done(reader);
  });

  testWidgets('the last pair stays read when the tablet is turned',
      (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(9, a4), lastReadPage: 7, prefs: _auto);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await reader.settle();
    await reader.resize(_upright);
    expectShown(reader, [8]);
    expect((await reader.book()).readingProgress, 1.0);
    await done(reader);
  });

  testWidgets('looking at a search hit saves nothing until the page is turned',
      (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(9, a4),
        lastReadPage: 2,
        initialPage: 7,
        prefs: _two);
    expectShown(reader, [6, 7]);
    expect((await reader.book()).lastReadPage, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await reader.settle();
    expect((await reader.book()).lastReadPage, 4);
    await done(reader);
  });

  testWidgets('changing the choices keeps the page', (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(9, a4),
        lastReadPage: 5,
        prefs: {'reader.pdfMode': 'paged'});
    expectShown(reader, [5]);
    await tester.tap(find.byTooltip('More'));
    await reader.settle(10);
    await tester.tap(find.textContaining('Reading options'));
    await reader.settle(10);
    Future<void> tap(String text) async {
      await tester.ensureVisible(find.text(text));
      await reader.settle(5);
      await tester.tap(find.text(text));
      await reader.settle();
    }

    expect(find.text('First page is a cover'), findsNothing);
    await tap('Two pages');
    expectShown(reader, [4, 5]);
    await tap('First page is a cover');
    expectShown(reader, [5, 6]);
    await tap('One page');
    expectShown(reader, [5]);
    expect((await reader.book()).lastReadPage, 5);
    await done(reader);
  });

  testWidgets('a search hit on the right-hand page, and in another pair',
      (tester) async {
    final reader =
        await PdfReader.open(tester, sizes: List.filled(9, a4), prefs: _two);
    await tester.tap(find.byIcon(Icons.search));
    await reader.settle(10);
    await tester.enterText(find.byType(TextField), 'Page 7 words');
    await reader.settle(60);
    expectShown(reader, [6, 7]);
    expect(reader.page, 7);
    await done(reader);
  });

  testWidgets('a bookmark on either page shows, and comes off', (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(9, a4), lastReadPage: 2, prefs: _two);
    await tester.runAsync(() => reader.repo.annotations.add(
        bookId: 'b',
        kind: AnnotationKind.bookmark,
        page: 5,
        locator: const PdfPageLocator(page: 5)));
    expect(find.byIcon(Icons.bookmark), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await reader.settle();
    expect(find.byIcon(Icons.bookmark), findsOneWidget);
    await tester.tap(find.byIcon(Icons.bookmark));
    await reader.settle();
    expect(find.byIcon(Icons.bookmark), findsNothing);
    await done(reader);
  });

  testWidgets('the pen writes on the page it is over, and undo takes it back',
      (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(9, a4), lastReadPage: 2, prefs: _two);
    Future<List<Annotation>> marks() async => (await tester.runAsync(
        () => reader.repo.annotations.watchForBook('b').first))!;
    await tester.tap(find.byTooltip('Write on the page'));
    await reader.settle(10);
    final viewer = tester.getRect(find.byType(Scaffold).first);
    await tester.dragFrom(
        Offset(viewer.width * 0.65, 400), const Offset(80, 40));
    await reader.settle();
    expect([for (final mark in await marks()) mark.page], [3]);
    await tester.tap(find.byIcon(Icons.undo));
    await reader.settle();
    expect(await marks(), isEmpty);
    await done(reader);
  });

  testWidgets('read aloud goes on to the page beside, then turns',
      (tester) async {
    final voice = _Voice();
    final reader = await PdfReader.open(tester,
        sizes: List.filled(9, a4),
        lastReadPage: 2,
        prefs: _two,
        speechEngine: voice);
    await tester.tap(find.byIcon(Icons.record_voice_over_outlined));
    await reader.settle();
    expect(voice.said, contains('Page 2'));
    final view = reader.controller.visibleRect;
    voice.finish();
    await reader.settle();
    expect(voice.said, contains('Page 3'));
    expect(reader.page, 3);
    expect(reader.controller.visibleRect, view, reason: 'it is in view already');
    voice.finish();
    await reader.settle();
    expect(voice.said, contains('Page 4'));
    expectShown(reader, [4, 5]);
    expect((await reader.book()).lastReadPage, 4);
    await done(reader);
  });

  testWidgets('pages of different sizes: every pair fits the window',
      (tester) async {
    const wide = Size(842, 595), small = Size(420, 595);
    final reader = await PdfReader.open(tester,
        sizes: [a4, a4, wide, small, small, a4, a4], prefs: _two);
    for (final pages in [
      [1],
      [2, 3],
      [4, 5],
      [6, 7],
    ]) {
      expectShown(reader, pages);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await reader.settle();
    }
    await done(reader);

    // The same book one page at a time: a big page must not leave the small
    // ones after it shrunk.
    final one = await PdfReader.open(tester,
        sizes: [small, wide, small], prefs: {'reader.pdfMode': 'paged'});
    final before = one.controller.currentZoom;
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await one.settle();
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await one.settle();
    expect(one.controller.currentZoom, closeTo(before, 1e-6));
    await done(one);
  });

  testWidgets('zoomed in, a drag can reach both pages and no further',
      (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(9, a4), lastReadPage: 2, prefs: _two);
    final controller = reader.controller;
    unawaited(controller.setZoom(controller.centerPosition, 2));
    await reader.settle();
    final centre = tester.getCenter(find.byType(Scaffold).first);
    Future<void> drag(Offset by) async {
      for (var i = 0; i < 8; i++) {
        await tester.timedDragFrom(
            centre, by, const Duration(milliseconds: 400));
        await reader.settle(3);
      }
      await reader.settle();
    }

    await drag(const Offset(-500, 0));
    expect(controller.visibleRect.right, closeTo(reader.rectOf(3).right, 1));
    await drag(const Offset(500, 0));
    expect(controller.visibleRect.left, closeTo(reader.rectOf(2).left, 1));
    await drag(const Offset(0, -500));
    expect(controller.visibleRect.bottom, closeTo(reader.rectOf(2).bottom, 1));
    expect(reader.page, 2);
    await done(reader);
  });

  group('scrolling', () {
    const prefs = {'reader.pdfPages': 'two', 'reader.pdfFit': 'width'};

    testWidgets('goes by rows, and the end is the end', (tester) async {
      final reader = await PdfReader.open(tester,
          sizes: List.filled(9, a4), lastReadPage: 5, prefs: prefs);
      final controller = reader.controller;
      expect(reader.page, 5);
      expect(controller.visibleRect.width, closeTo(1190, 1));
      expect(controller.visibleRect.top, closeTo(reader.rectOf(4).top, 9));
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await reader.settle();
      expect(reader.page, 6);
      for (var i = 0; i < 6; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await reader.settle(10);
      }
      expect((await reader.book()).readingProgress, 1.0);
      expect(find.text('8–9 / 9'), findsOneWidget);
      await done(reader);
    });

    testWidgets('resizing refits without going back to the top of the page',
        (tester) async {
      final reader = await PdfReader.open(tester,
          sizes: List.filled(9, a4), lastReadPage: 4, prefs: prefs);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await reader.settle();
      final top = reader.controller.visibleRect.top;
      await reader.resize(const Size(1100, 800));
      expect(reader.controller.visibleRect.width, closeTo(1190, 1));
      expect(reader.controller.visibleRect.top, closeTo(top, 2));
      expect(reader.page, 4);
      await done(reader);
    });

    testWidgets('the self-scroller counts both pages of a row', (tester) async {
      Future<double> travel(Map<String, Object> prefs) async {
        final reader = await PdfReader.open(tester,
            sizes: List.filled(9, a4),
            lastReadPage: 2,
            prefs: {...prefs, 'reader.autoScrollPagesPerMinute': 30.0});
        await tester.tap(find.byIcon(Icons.play_circle_outline));
        await tester.pump();
        final from = reader.controller.visibleRect.top;
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 25));
        }
        final travelled = reader.controller.visibleRect.top - from;
        await tester.tap(find.byIcon(Icons.pause_circle_outline).first);
        await done(reader);
        return travelled;
      }

      // Thirty pages a minute is half a page in the second measured.
      expect(await travel({'reader.pdfPages': 'one'}), closeTo(421, 15));
      expect(await travel({'reader.pdfPages': 'two'}), closeTo(210, 8));
    });
  });
}
