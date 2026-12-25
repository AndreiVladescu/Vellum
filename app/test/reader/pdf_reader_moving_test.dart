// Moving through a PDF one page at a time, in the real reader: the keys, the
// page box and a search hit have to land where they say.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/pdf_reader.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('paged: keys, the page box and search turn the page',
      (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(12, a4),
        lastReadPage: 3,
        prefs: {'reader.pdfMode': 'paged'});
    expect(reader.onScreen, [3]);

    for (final (key, page) in [
      (LogicalKeyboardKey.pageDown, 4),
      (LogicalKeyboardKey.arrowRight, 5),
      (LogicalKeyboardKey.pageUp, 4),
      (LogicalKeyboardKey.end, 12),
      (LogicalKeyboardKey.home, 1),
      (LogicalKeyboardKey.space, 2),
      (LogicalKeyboardKey.arrowDown, 3),
    ]) {
      await tester.sendKeyEvent(key);
      await reader.settle();
      expect([reader.page, ...reader.onScreen], [page, page], reason: '$key');
      expect(reader.shows(page), isTrue);
    }

    await tester.tap(find.text('3 / 12'));
    await reader.settle();
    await tester.enterText(find.byType(TextField), '9');
    await tester.tap(find.text('Go'));
    await reader.settle();
    expect([reader.page, ...reader.onScreen], [9, 9]);

    await tester.tap(find.byIcon(Icons.search));
    await reader.settle();
    await tester.enterText(find.byType(TextField), 'Page 2 words');
    await reader.settle(60);
    expect([reader.page, ...reader.onScreen], [2, 2]);
    expect((await reader.book()).lastReadPage, 2);
    await reader.close();
    await reader.closeDatabase();
  });

  testWidgets('paged, fitted to the width: the foot of the page can be reached',
      (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(3, a4),
        prefs: {'reader.pdfMode': 'paged', 'reader.pdfFit': 'width'});
    final centre = tester.getCenter(find.byType(Scaffold).first);
    for (var i = 0; i < 6; i++) {
      await tester.dragFrom(centre, const Offset(0, -300));
      await reader.settle(10);
    }
    expect(reader.page, 1, reason: 'dragging down a page does not turn it');
    expect(reader.controller.visibleRect.bottom,
        closeTo(reader.rectOf(1).bottom, 1));
    await tester.dragFrom(centre, const Offset(-300, 0));
    await reader.settle();
    expect(reader.page, 2, reason: 'a sideways swipe does');
    await reader.close();
    await reader.closeDatabase();
  });

  testWidgets('scrolling: Page Down moves most of a screen, never past one',
      (tester) async {
    final reader = await PdfReader.open(tester,
        sizes: List.filled(6, a4), prefs: {'reader.pdfFit': 'width'});
    final height = reader.controller.visibleRect.height;
    final from = reader.controller.visibleRect.top;
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await reader.settle();
    expect(reader.controller.visibleRect.top - from, closeTo(height * 0.9, 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await reader.settle();
    expect(reader.controller.visibleRect.top, closeTo(from, 1));
    await reader.close();
    await reader.closeDatabase();
  });
}
