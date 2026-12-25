// What the room's painter draws, and when it draws again.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/physical/room_measure.dart';
import 'package:vellum/physical/room_painter.dart';

void main() {
  final shelves = [
    PhysicalShelf(
      id: 's',
      environmentId: 'e',
      x1: 1,
      y1: 1,
      x2: 2,
      y2: 1,
      kind: 'shelf',
      anchored: false,
      createdAt: DateTime(2026),
    ),
  ];
  RoomPainter painter({
    Color plank = Colors.brown,
    Color label = Colors.black87,
    Color line = Colors.grey,
    Color? wall,
    Offset delta = Offset.zero,
  }) =>
      RoomPainter(
        shelves: shelves,
        origin: const Offset(0, 300),
        scale: 100,
        line: line,
        plank: plank,
        label: label,
        wallColor: wall,
        draggingIds: {if (delta != Offset.zero) 's'},
        shelfDelta: AlwaysStoppedAnimation(delta),
        outlines: unlockedBoxes(shelves),
      );
  void Function(Canvas) paint(RoomPainter p) =>
      (canvas) => p.paint(canvas, const Size(400, 400));

  test('draws again in the colours of another theme', () {
    expect(painter().shouldRepaint(painter()), isFalse);
    expect(painter(plank: Colors.white).shouldRepaint(painter()), isTrue);
    expect(painter(label: Colors.white).shouldRepaint(painter()), isTrue);
    expect(painter(line: Colors.white).shouldRepaint(painter()), isTrue);
  });

  test('the box round an unlocked shelf goes along while it is dragged', () {
    RRect box(double left, double top) => RRect.fromRectAndRadius(
          Rect.fromLTWH(left, top, 100, 0).inflate(6),
          const Radius.circular(6),
        );
    expect(paint(painter()), paints..rrect(rrect: box(100, 200)));
    expect(paint(painter(delta: const Offset(0.5, 0.4))),
        paints..rrect(rrect: box(150, 160)));
  });

  test('names and boxes can be read on whatever colour the wall is', () {
    const dark = Color(0xFF26303A), light = Color(0xFFF7F0E4);
    for (final (wall, ink) in [(dark, Colors.black87), (light, Colors.white)]) {
      expect(paint(painter(wall: wall, label: ink)),
          isNot(paints..rrect(color: ink)));
    }
    // One that can be read already is left alone.
    expect(paint(painter(wall: light, label: Colors.brown.shade900)),
        paints..rrect(color: Colors.brown.shade900));
  });
}
