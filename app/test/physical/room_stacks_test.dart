// Books lying in stacks, bookcases, dividers and groups on the real editor:
// what one change does to everything that depends on it.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/physical/bookcase_template.dart';
import 'package:vellum/physical/room_measure.dart';
import 'package:vellum/physical/room_prop.dart';

import '../support/room_editor.dart';

void main() {
  group('a stack', () {
    /// Books 0 and 1 lying on each other at 0.6 m, book 2 standing at 1 m.
    Future<void> stack(RoomEditor r) async {
      await r.book(0, x: 0.6, flat: true);
      await r.book(1, x: 0.65, y: 1 + bookThickness, flat: true);
      await r.book(2, x: 1.2);
    }

    testWidgets('rides the shelf it is on, all of it', (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf(y: 0.3);
        await r.shelf(locked: false);
        await stack(r);
        await r.layout.addProp(r.env,
            kind: PropKind.clock, x: 0.7, y: 1 + 2 * bookThickness);
      });
      final from = room.at(1.6, 1);
      await room.drag(from, from + const Offset(0, -60));
      final after = await room.boxes();
      expect(after['b0']!.top, closeTo(1.2, 0.01));
      expect(after['b1']!.top, closeTo(after['b0']!.bottom, 1e-6));
      expect(
          (await room.props())['clock']!.dy, closeTo(after['b1']!.bottom, 1e-6));
      await room.close();
    });

    testWidgets('and goes along when the shelf is moved in its dialog',
        (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf();
        await stack(r);
      });
      await room.menuAt(room.at(1.6, 1), 'Edit this segment…');
      await tester.enterText(
          find
              .descendant(
                  of: find.byType(AlertDialog),
                  matching: find.byType(TextField))
              .at(2),
          '1.4');
      await room.settle();
      await tester.tap(find.byType(FilledButton).last);
      await room.settle();
      final after = await room.boxes();
      expect(after['b0']!.top, closeTo(1.4, 1e-6));
      expect(after['b1']!.top, closeTo(1.4 + bookThickness, 1e-6));
      await room.close();
    });

    testWidgets('stays one when the shelf is tidied', (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf();
        await stack(r);
        await r.book(3, x: 1.5);
      });
      await room.menuAt(room.at(1.7, 1), 'Tidy this shelf…');
      await tester.tap(find.text('By title'));
      await room.settle();
      final after = await room.boxes();
      room.expectNoOverlap(after);
      expect(after['b0']!.top, 1);
      expect(after['b1']!.top, closeTo(1 + bookThickness, 1e-6));
      expect(after['b1']!.left - after['b0']!.left, closeTo(0.05, 1e-6));
      expect(after['b2']!.left, closeTo(after['b1']!.right, 1e-6));
      await room.close();
    });

    testWidgets('of thin books is tidied as one as well', (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf();
        await r.book(0, x: 0.6, flat: true, thick: 0.012);
        await r.book(1, x: 0.6, y: 1.012, flat: true, thick: 0.012);
        await r.book(2, x: 1.2);
      });
      await room.menuAt(room.at(1.7, 1), 'Tidy this shelf…');
      await tester.tap(find.text('By title'));
      await room.settle();
      final after = await room.boxes();
      room.expectNoOverlap(after);
      expect((after['b0']!.top, after['b1']!.top), (1, 1.012));
      expect(after['b0']!.left, 0);
      await room.close();
    });

    testWidgets('that overhangs keeps new books out from under it',
        (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf(x2: 0.5);
        // 5 cm of the upper book hang over the free end.
        await r.book(0, x: 0, flat: true);
        await r.book(1, x: 0.05, y: 1 + bookThickness, flat: true);
      });
      await room.menuAt(room.at(0.45, 1), 'Add books to this shelf…');
      await tester.tap(find.text('Select these 2'));
      await room.settle();
      await tester.tap(find.text('Add 2'));
      await room.settle();
      final after = await room.boxes();
      expect(after, hasLength(4));
      room.expectNoOverlap(after);
      await room.close();
    });
  });

  testWidgets('a book beside a thin one lying down stays on the shelf',
      (tester) async {
    final room = await RoomEditor.open(tester, (r) async {
      await r.shelf();
      await r.shelf(y: 2);
      await r.book(0, x: 0.1, flat: true, thick: 0.008);
      // Bulk adding allows half a millimetre, as shelves are measured by hand.
      await r.book(1, x: 0.2996);
      await r.book(2, x: 1.5, y: 2);
    });
    await room.select(2);
    await tester.tap(find.byIcon(Icons.delete_outline).last);
    await room.settle();
    expect((await room.boxes())['b1']!.top, 1);
    await room.close();
  });

  group('a shelf', () {
    testWidgets('that snaps into a bookcase takes its books exactly along',
        (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.upright(2, 0.5, 2);
        await r.upright(2.8, 0.5, 2);
        await r.shelf(x2: 0.8, locked: false);
        await r.book(0, x: 0);
        await r.book(1, x: 0.8 - bookThickness);
      });
      // 6 cm too far to the right.
      final from = room.at(0.4, 1);
      await room.drag(from, from + const Offset(618, 0));
      final shelf = (await room.shelves()).last;
      expect((shelf.x1, shelf.x2), (2, 2.8), reason: 'it snapped');
      final after = await room.boxes();
      expect(after['b0']!.left, closeTo(2, 1e-6));
      expect(after['b1']!.right, closeTo(2.8, 1e-6));
      await room.close();
    });
  });

  group('a bookcase', () {
    Future<void> bookcase(RoomEditor r,
        {BookcaseStyle style = BookcaseStyle.low, bool locked = false}) async {
      final group = await r.layout.addBookcase(
          r.env, bookcaseSegments(style: style, x: 0.5, y: 0.2, label: 'Poetry'));
      await r.layout.setAnchored(
          r.env, [for (final s in await r.layout.shelvesInGroup(group)) s.id],
          anchored: locked);
    }

    Future<void> save(RoomEditor room) async {
      await room.settle(); // the button takes what the last frame read
      await room.tester.tap(find.byType(FilledButton).last);
      await room.settle();
    }

    testWidgets('cannot be dragged into the floor by an upper shelf',
        (tester) async {
      final room = await RoomEditor.open(tester, bookcase);
      final top = room.at(0.9, (await room.shelves())
          .where((s) => s.kind == 'shelf')
          .map((s) => s.y1)
          .reduce((a, b) => a > b ? a : b));
      await room.drag(top, top + const Offset(0, 150));
      final lowest = (await room.shelves())
          .map((s) => s.y1)
          .reduce((a, b) => a < b ? a : b);
      expect(lowest, 0);
      await room.close();
    });

    testWidgets('given another name is otherwise the same bookcase',
        (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await bookcase(r);
        final shelves = await r.layout.watchShelves(r.env).first;
        await r.layout.updateShelf(shelves[1].id, label: const Value('Rilke'));
        // And a divider of its own.
        await r.upright(0.9, 0.2, 0.5, kind: ShelfKind.divider);
        final all = await r.layout.watchShelves(r.env).first;
        await r.layout.groupShelves(r.env, [for (final s in all) s.id]);
      });
      final before = await room.shelves();
      await room.menuAt(room.at(0.6, 0.2), 'Edit this bookcase…');
      await tester.enterText(
          find
              .descendant(
                  of: find.byType(AlertDialog),
                  matching: find.byType(TextField))
              .last,
          'Prose');
      await save(room);
      final after = await room.shelves();
      expect(after.map((s) => s.id).toSet(), before.map((s) => s.id).toSet(),
          reason: 'printed shelf labels carry these ids');
      for (final s in after) {
        final was = before.firstWhere((b) => b.id == s.id);
        expect(
            s,
            was.label == 'Poetry'
                ? was.copyWith(label: const Value('Prose'))
                : was);
      }
      await room.close();
    });

    testWidgets('made wider keeps its shelves, their names and its lock',
        (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await bookcase(r);
        final shelves = await r.layout.watchShelves(r.env).first;
        await r.layout.updateShelf(shelves[1].id, label: const Value('Rilke'));
      });
      final before = await room.shelves();
      await room.menuAt(room.at(0.6, 0.2), 'Edit this bookcase…');
      await tester.enterText(
          find
              .descendant(
                  of: find.byType(AlertDialog),
                  matching: find.byType(TextField))
              .first,
          '1.2');
      await save(room);
      final after = await room.shelves();
      expect(after, hasLength(before.length));
      expect(after.every((s) => !s.anchored), isTrue);
      final rilke = after.firstWhere((s) => s.label == 'Rilke');
      expect(rilke.id, before[1].id);
      expect(rilke.x2, closeTo(1.7, 1e-9));
      await room.close();
    });

    testWidgets('made taller lifts its books with its shelves',
        (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await bookcase(r);
        for (final (i, s) in (await r.layout.watchShelves(r.env).first)
            .where((s) => s.kind == 'shelf')
            .indexed) {
          await r.book(i, x: 0.8, y: s.y1);
        }
      });
      await room.menuAt(room.at(0.6, 0.2), 'Edit this bookcase…');
      await tester.enterText(
          find
              .descendant(
                  of: find.byType(AlertDialog),
                  matching: find.byType(TextField))
              .at(1),
          '1.5');
      await save(room);
      final after = await room.boxes();
      for (final i in [0, 1, 2]) {
        expect(after['b$i']!.top, closeTo(0.2 + 0.5 * i, 1e-6));
      }
      await room.close();
    });

    testWidgets('given another shelf keeps the ones it had', (tester) async {
      final room = await RoomEditor.open(tester, bookcase);
      final before = await room.shelves();
      await room.menuAt(room.at(0.6, 0.2), 'Edit this bookcase…');
      await tester.enterText(
          find
              .descendant(
                  of: find.byType(AlertDialog),
                  matching: find.byType(TextField))
              .at(2),
          '4');
      await save(room);
      final after = await room.shelves();
      expect(after, hasLength(before.length + 1));
      expect(after.map((s) => s.id), containsAll(before.map((s) => s.id)));
      expect({for (final s in after) (s.groupId, s.anchored)}, hasLength(1));
      await room.close();
    });

    testWidgets('without sides stays without, and as tall as it was',
        (tester) async {
      final room = await RoomEditor.open(
          tester, (r) => bookcase(r, style: BookcaseStyle.floating));
      final before = await room.shelves();
      await room.menuAt(room.at(0.6, 0.2), 'Edit this bookcase…');
      await tester.enterText(
          find
              .descendant(
                  of: find.byType(AlertDialog),
                  matching: find.byType(TextField))
              .first,
          '1.5');
      await save(room);
      final after = await room.shelves();
      expect(after.map((s) => s.kind).toSet(), {'shelf'});
      expect(after.first.x2, closeTo(2, 1e-9));
      expect([for (final s in after) s.y1.toStringAsFixed(4)],
          [for (final s in before) s.y1.toStringAsFixed(4)]);
      await room.close();
    });
  });

  group('grouping by hand', () {
    testWidgets('locks the parts together', (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        final a = await r.shelf(x2: 1);
        final b = await r.shelf(x2: 1, y: 1.5, locked: false);
        await r.layout.groupShelves(r.env, [a, b]);
      });
      // Dragging the one that wasn't locked took the locked one with it.
      final from = room.at(0.5, 1.5);
      await room.drag(from, from + const Offset(0, -60));
      expect({for (final s in await room.shelves()) (s.y1, s.anchored)},
          {(1.0, true), (1.5, true)});
      await room.close();
    });

    testWidgets('picks the parts with a tap, as it says', (tester) async {
      final room = await RoomEditor.open(tester, (r) async {
        await r.shelf(x2: 1);
        await r.shelf(x2: 1, y: 1.5);
      });
      await room.menuAt(room.at(0.5, 1), 'Group into a bookcase…');
      await tester.tapAt(room.at(0.5, 1.5));
      await room.settle();
      await tester.tap(find.widgetWithText(FilledButton, 'Group'));
      await room.settle();
      final groups = {for (final s in await room.shelves()) s.groupId};
      expect(groups, hasLength(1));
      expect(groups.single, isNotNull);
      await room.close();
    });
  });

  testWidgets('a right-click reaches an ornament standing before the books',
      (tester) async {
    final room = await RoomEditor.open(tester, (r) async {
      await r.shelf();
      for (var i = 0; i < 4; i++) {
        await r.book(i, x: 0.5 + bookThickness * i);
      }
      final id = await r.layout.addProp(r.env,
          kind: PropKind.boxes, x: 0.45, y: 1);
      await r.layout.setPropInFront(id, true);
    });
    await room.menuAt(room.at(0.54, 1.05), 'Send behind the books');
    await room.close();
  });
}
