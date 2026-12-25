// Fingers, trackpad, wheel and keyboard on the real room editor.
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/physical/placement_toolbar.dart';
import 'package:vellum/physical/room_prop.dart';
import 'package:vellum/shelf/shelf_view.dart' show SpineFace;

import '../support/room_editor.dart';

void main() {
  group('a finger', () {
    testWidgets('drags the selected book it was put down on', (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf();
        await r.book(0, x: 0.1);
        await r.book(1, x: 0.5);
      });
      await room.select(0);
      // Sideways: a finger is recognised as dragging 36 px on, long past a
      // spine that is 7 px wide.
      final from = tester.getCenter(room.spine(0));
      await room.drag(from, from + const Offset(300, -4),
          kind: PointerDeviceKind.touch);
      expect((await room.boxes())['b0']!.left, closeTo(1.1, 0.02));
      await room.close();
    });

    testWidgets('drags an unlocked shelf by its plank', (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf(locked: false);
      });
      final from = room.at(1.5, 1);
      await room.drag(from, from + const Offset(0, -90),
          kind: PointerDeviceKind.touch);
      expect((await room.shelves()).single.y1, closeTo(1.3, 0.02));
      await room.close();
    });
  });

  group('two fingers', () {
    Future<void> pinch(WidgetTester tester, Offset at,
        {double by = 30, bool rest = false}) async {
      final a = await tester.startGesture(at - const Offset(40, 0), pointer: 7);
      final b = await tester.startGesture(at + const Offset(40, 0), pointer: 8);
      for (var i = 0; i < 6; i++) {
        await a.moveBy(Offset(-by / 6, 0));
        await b.moveBy(Offset(by / 6, 0));
        await tester.pump();
      }
      await b.up();
      if (rest) {
        // The finger still down drifts a little before it is lifted.
        for (var i = 0; i < 4; i++) {
          await a.moveBy(const Offset(4, 0));
          await tester.pump();
        }
      }
      await a.up();
    }

    testWidgets('leave a selected book on the floor alone', (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.book(0, x: 0.5, y: 0);
      });
      await room.select(0);
      final before = await room.boxes();
      await pinch(tester, tester.getCenter(room.spine(0)));
      await room.settle();
      expect(room.painter.scale, greaterThan(350), reason: 'it did zoom');
      expect(await room.boxes(), before);
      await room.close();
    });

    testWidgets('still zoom, and nothing more, when one is lifted first',
        (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf(locked: false);
        await r.book(0, x: 0.5);
      });
      // The finger that stays down is on the plank.
      final before = (await room.shelves()).single;
      await pinch(tester, room.at(1.4, 1) + const Offset(40, 0), rest: true);
      await room.settle();
      expect(room.painter.scale, greaterThan(350));
      final after = (await room.shelves()).single;
      expect((after.x1, after.y1), (before.x1, before.y1));
      await room.close();
    });

    testWidgets('put a book being dragged back, not down in mid-air',
        (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf(x2: 0.5);
        await r.book(0, x: 0.1);
      });
      await room.select(0);
      final before = await room.boxes();
      final from = tester.getCenter(room.spine(0));
      final a = await tester.startGesture(from, pointer: 7);
      for (var i = 0; i < 12; i++) {
        await a.moveBy(const Offset(25, 0));
        await tester.pump();
      }
      final b = await tester.startGesture(from + const Offset(0, 200),
          pointer: 8);
      await b.moveBy(const Offset(0, 10));
      await tester.pump();
      await b.up();
      await a.up();
      await room.settle();
      expect(await room.boxes(), before);
      await room.close();
    });

    testWidgets('on a trackpad pan the room over a selected book',
        (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.book(0, x: 0.5, y: 0);
      });
      await room.select(0);
      final before = await room.boxes();
      final origin = room.painter.origin;
      final at = tester.getCenter(room.spine(0));
      final pad = TestPointer(3, PointerDeviceKind.trackpad);
      await tester.sendEventToBinding(pad.panZoomStart(at));
      for (var i = 1; i <= 6; i++) {
        await tester
            .sendEventToBinding(pad.panZoomUpdate(at, pan: Offset(20.0 * i, 0)));
        await tester.pump();
      }
      await tester.sendEventToBinding(pad.panZoomEnd());
      await room.settle();
      expect(room.painter.origin.dx, greaterThan(origin.dx + 50));
      expect(await room.boxes(), before);
      await room.close();
    });
  });

  group('the camera', () {
    testWidgets('does not zoom on a sideways wheel', (tester) async {
      final room = await RoomEditor.open(tester, (r) => r.shelf());
      final before = room.painter.scale;
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(const Offset(500, 400)));
      await tester.sendEventToBinding(mouse.scroll(const Offset(40, 0)));
      await tester.pump();
      expect(room.painter.scale, before);
      await room.close();
    });

    testWidgets('zooms out as far as it goes without a spine spilling over',
        (tester) async {
      final room = await RoomEditor.open(tester, books: 12, (r) async {
        await r.shelf();
        for (var i = 0; i < 12; i++) {
          await r.book(i, x: 0.1 * i, flat: i > 8);
        }
      });
      expect(find.text('Book 0'), findsOneWidget);
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(const Offset(500, 400)));
      while (room.painter.scale > 40) {
        await tester.sendEventToBinding(mouse.scroll(const Offset(0, 40)));
        await tester.pump();
      }
      expect(find.byType(SpineFace), findsNWidgets(12));
      await room.close(); // looks at the exceptions
    });

    testWidgets('keeps the floor in view when the window gets shorter',
        (tester) async {
      final room = await RoomEditor.open(tester, (r) => r.shelf());
      final up = 800 - room.at(0, 0).dy;
      tester.view.physicalSize = const Size(1000, 420);
      await room.settle();
      expect(420 - room.at(0, 0).dy, closeTo(up, 0.5));
      tester.view.physicalSize = const Size(1000, 800);
      await room.settle();
      expect(800 - room.at(0, 0).dy, closeTo(up, 0.5));
      await room.close();
    });

    testWidgets('finds a copy, points at it, and stops pointing',
        (tester) async {
      final room = await RoomEditor.open(
        tester,
        (r) async {
          await r.shelf();
          await r.book(0, x: 1.6);
        },
        focus: (r) async =>
            (await r.layout.watchPlacedBooks(r.env).first).single.placement.id,
      );
      expect(tester.getCenter(room.spine(0)).dx, closeTo(500, 1));
      final ring = find.descendant(
        of: find.byType(Scaffold),
        matching: find.byWidgetPredicate((w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            ((w.decoration as BoxDecoration).boxShadow ?? const []).isNotEmpty),
      );
      expect(ring, findsWidgets);
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(ring, findsNothing);
      await room.close();
    });
  });

  group('the keyboard', () {
    testWidgets('selects a book from the room contents, and removes it',
        (tester) async {
      final semantics = tester.ensureSemantics();
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf(label: 'Top');
        await r.book(0, x: 0.5);
        await r.book(1, x: 1.6);
      });
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await room.settle();
      }

      /// Tab until the focus is somewhere inside [target].
      Future<void> tabTo(Finder target) async {
        for (var i = 0; i < 30; i++) {
          await press(LogicalKeyboardKey.tab);
          final focus = FocusManager.instance.primaryFocus?.context;
          final inside = focus != null &&
              find
                  .descendant(
                      of: target,
                      matching: find.byElementPredicate((e) => e == focus),
                      matchRoot: true)
                  .evaluate()
                  .isNotEmpty;
          if (inside) return;
        }
        fail('$target is out of reach of the keyboard');
      }

      await tester.tap(find.byIcon(Icons.more_vert));
      await room.settle();
      await tester.tap(find.text('Room contents'));
      await room.settle();
      expect(find.semantics.byLabel('Book 1'), findsOne);
      await tabTo(find.widgetWithText(ListTile, 'Book 1'));
      await press(LogicalKeyboardKey.enter);
      final bar = find.byType(SelectionBar);
      expect(find.descendant(of: bar, matching: find.text('Book 1')),
          findsOneWidget);
      expect(tester.getCenter(room.spine(1)).dx, closeTo(500, 2),
          reason: 'and it is in view');
      await tabTo(find.descendant(
          of: bar,
          matching: find.widgetWithIcon(IconButton, Icons.delete_outline)));
      await press(LogicalKeyboardKey.enter);
      expect((await room.boxes()).keys, ['b0']);
      semantics.dispose();
      await room.close();
    });

    testWidgets('Esc lets a book go, also after a search', (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf();
        await r.book(0, x: 0.5);
      });
      await tester.tap(find.byIcon(Icons.search));
      await room.settle();
      await tester.enterText(find.byType(TextField), 'book');
      await tester.tap(find.byIcon(Icons.close));
      await room.settle();
      await room.select(0);
      expect(find.byType(SelectionBar), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await room.settle();
      expect(find.byType(SelectionBar), findsNothing);
      await room.close();
    });
  });

  testWidgets('a screen reader reaches the buttons under a selected book',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final room = await RoomEditor.open(tester, (r) async {
      await r.shelf();
      await r.book(0, x: 0.5);
    });
    expect(find.semantics.byLabel(RegExp('Book 0')), findsOne,
        reason: 'the room, described once');
    await room.select(0);
    expect(
        find.semantics.byPredicate((node) {
          final data = node.getSemanticsData();
          return data.tooltip == 'Remove' &&
              data.hasAction(SemanticsAction.tap);
        }),
        findsOne);
    semantics.dispose();
    await room.close();
  });

  testWidgets('a selected book that goes away gives the button back',
      (tester) async {
    final room = await RoomEditor.open(tester, (r) async {
      await r.shelf();
      await r.book(0, x: 0.5);
      await r.book(1, x: 0.9);
    });
    await room.select(0);
    expect(find.byType(FloatingActionButton), findsNothing);
    await room.run(() => room.repo.trashBook('b0'));
    await room.settle();
    expect(find.byType(SelectionBar), findsNothing);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    await room.close();
  });

  testWidgets('a book that goes away while it is dragged is simply gone',
      (tester) async {
    final room = await RoomEditor.open(tester, (r) async {
      await r.shelf();
      await r.book(0, x: 0.5);
    });
    await room.select(0);
    final g = await tester.startGesture(tester.getCenter(room.spine(0)),
        kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(3, 0));
    await g.moveBy(const Offset(30, 0));
    await tester.pump();
    await room.run(() => room.repo.trashBook('b0'));
    await room.settle();
    await g.up();
    await room.settle();
    await room.close();
  });

  testWidgets('an ornament on the floor can be moved along it',
      (tester) async {
    final room = await RoomEditor.open(tester, (r) async {
      await r.shelf();
      await r.layout.addProp(r.env, kind: PropKind.plant, x: 0.5, y: 0);
    });
    final from = room.at(0.58, 0.05);
    await room.drag(from, from + const Offset(150, 6));
    expect((await room.props())['plant']!.dx, closeTo(1.0, 0.02));
    expect((await room.props())['plant']!.dy, 0);
    // Let go in mid-air it still goes back where it came from.
    final at = room.at(1.08, 0.05);
    await room.drag(at, at + const Offset(600, -60));
    expect((await room.props())['plant']!.dx, closeTo(1.0, 0.02));
    await room.close();
  });
}
