// Decorations and the rest of the room: one undo step each, and out of the way
// of gravity when they hang on the wall or stand on the floor.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/physical/room_prop.dart';

import '../support/room_editor.dart';

void main() {
  Future<List<RoomProp>> rows(RoomEditor room) =>
      room.run(() => room.layout.watchProps(room.env).first);

  testWidgets('every change to a decoration is one step back and one forward',
      (tester) async {
    final room = await RoomEditor.open(tester, (r) async {
      await r.shelf();
      await r.layout.addProp(r.env, kind: PropKind.vase, x: 0.5, y: 1);
      await r.layout.addProp(r.env, kind: PropKind.framedPicture, x: 1, y: 1.4);
    });
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await room.settle();
    }

    /// Runs [change], takes it back in one press and puts it back in another.
    Future<void> oneStep(String what, Future<void> Function() change) async {
      final before = await rows(room);
      await change();
      final after = await rows(room);
      expect(after, isNot(before), reason: what);
      await press(LogicalKeyboardKey.keyZ);
      expect(await rows(room), before, reason: '$what, taken back');
      await press(LogicalKeyboardKey.keyY);
      expect(await rows(room), after, reason: '$what, put back');
    }

    Offset middleOf(RoomProp p) =>
        room.at(p.x + p.widthM / 2, p.y + p.heightM / 2);
    Future<RoomProp> prop(PropKind kind) async =>
        (await rows(room)).firstWhere((p) => p.kind == kind.name);

    await oneStep('adding', () async {
      await tester.tap(find.byIcon(Icons.more_vert));
      await room.settle();
      await tester.tap(find.text('Add a decoration…'));
      await room.settle();
      await tester.scrollUntilVisible(find.text('Armchair'), 200,
          scrollable: find
              .descendant(
                  of: find.byType(CustomScrollView),
                  matching: find.byType(Scrollable))
              .first);
      await tester.tap(find.text('Armchair'));
      await room.settle();
    });
    for (final kind in [PropKind.vase, PropKind.framedPicture]) {
      await oneStep('moving the ${kind.name}', () async {
        final from = middleOf(await prop(kind));
        await room.drag(from, from + const Offset(60, 0));
      });
      await oneStep('restyling the ${kind.name}', () async {
        await room.menuAt(middleOf(await prop(kind)), 'Colour and size…');
        await tester.tap(find.text('Sea'));
        await room.settle();
        // The slider, back and forth.
        for (final by in [80.0, -40.0, 120.0]) {
          await tester.drag(find.byType(Slider), Offset(by, 0));
          await room.settle();
        }
        await tester.tapAt(const Offset(20, 20));
        await room.settle();
        final now = await prop(kind);
        expect(now.color, PropColor.sea.argb);
        expect(now.widthM, isNot(closeTo(kind.width, 1e-6)));
      });
      await oneStep('bringing the ${kind.name} to the front', () async {
        await room.menuAt(
            middleOf(await prop(kind)),
            kind.blocksBooks
                ? 'Bring in front of the books'
                : 'Bring in front of the shelves');
        expect((await prop(kind)).inFront, isTrue);
      });
      await oneStep('removing the ${kind.name}', () async {
        final at = middleOf(await prop(kind));
        await tester.tapAt(at, buttons: 2);
        await room.settle();
        await tester.tap(find.textContaining('Remove the '));
        await room.settle();
      });
    }

    // And from the last of them all the way to the start: colour, size, depth.
    await press(LogicalKeyboardKey.keyZ);
    final picture = await prop(PropKind.framedPicture);
    expect((picture.color, picture.inFront), (PropColor.sea.argb, true));
    for (var i = 0; i < 20; i++) {
      await press(LogicalKeyboardKey.keyZ);
    }
    expect({
      for (final p in await rows(room)) p.kind: (p.x, p.color, p.widthM, p.inFront),
    }, {
      'framedPicture': (
        1.0,
        PropKind.framedPicture.natural.argb,
        PropKind.framedPicture.width,
        false,
      ),
      'vase': (0.5, PropKind.vase.natural.argb, PropKind.vase.width, false),
    });
    await room.close();
  });

  testWidgets('wall and floor pieces keep out of what gravity and stacks do',
      (tester) async {
    final room = await RoomEditor.open(tester, (r) async {
      await r.shelf(locked: false);
      await r.book(0, x: 0.5, flat: true);
      // Its foot exactly on the book, as an ornament's would be.
      await r.layout.addProp(r.env,
          kind: PropKind.framedPicture, x: 0.4, y: 1 + bookThickness);
      await r.layout.addProp(r.env, kind: PropKind.armchair, x: 0.4, y: 0);
      await r.layout.addProp(r.env, kind: PropKind.vase, x: 1.2, y: 1);
    });
    final from = room.at(1.7, 1);
    await room.drag(from, from + const Offset(0, -60));
    expect((await room.boxes())['b0']!.top, closeTo(1.2, 0.01));
    var props = await room.props();
    expect(props['framedPicture'], const Offset(0.4, 1 + bookThickness));
    expect(props['armchair'], const Offset(0.4, 0));
    expect(props['vase']!.dy, closeTo(1.2, 0.01));

    // Without the shelf the book lands on the floor, right through the chair.
    await room.menuAt(room.at(1.7, 1.2), 'Delete this segment');
    expect((await room.boxes())['b0']!.top, 0);
    props = await room.props();
    expect(props['framedPicture'], const Offset(0.4, 1 + bookThickness));
    expect(props['armchair'], const Offset(0.4, 0));
    expect(props['vase']!.dy, 0);
    await room.close();
  });
}
