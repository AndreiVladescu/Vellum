// Lines of print to books on shelves, on made-up lines: what a recogniser
// would give for a bookcase with known books in known places.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/physical/photo/seen_shelf.dart';
import 'package:vellum/physical/photo/spine_layout.dart';

LineReading reading(String text, {double sure = 0.9, bool upwards = false}) =>
    LineReading.of([for (final w in text.split(' ')) (w, sure)],
        upwards: upwards)!;

/// Print down a standing spine around [x], from [top] to [bottom].
ReadLine down(String text, double x, double top, double bottom,
        {double letters = 20, bool upwards = false}) =>
    ReadLine(
      sideways: true,
      letters: letters,
      box: PhotoBox(x - letters / 2, top, x + letters / 2, bottom),
      readings: [reading(text, upwards: upwards)],
    );

ReadLine across(String text, double left, double right, double y,
        {double letters = 20}) =>
    ReadLine(
      sideways: false,
      letters: letters,
      box: PhotoBox(left, y - letters / 2, right, y + letters / 2),
      readings: [reading(text)],
    );

PhotoEdge side(double x, double top, double bottom) =>
    (x1: x, y1: top, x2: x, y2: bottom, upright: true);

SeenPhoto layOut(List<ReadLine> lines, [List<PhotoEdge> edges = const []]) =>
    layOutSpines(
        PhotoLines(width: 1000, height: 1400, lines: lines, edges: edges));

List<List<String>> texts(SeenPhoto photo) => [
      for (final s in photo.shelves) [for (final b in s.books) b.text],
    ];

void main() {
  test('two shelves, each from left to right', () {
    final photo = layOut([
      for (var i = 11; i >= 0; i--) ...[
        down('Upper number$i', 60 + i * 70, 100, 420),
        down('Lower number$i', 60 + i * 70, 600, 930),
      ],
    ], [
      for (var i = 0; i <= 12; i++) ...[
        side(25 + i * 70, 80, 460),
        side(25 + i * 70, 580, 960),
      ],
    ]);
    expect(texts(photo), [
      [for (var i = 0; i < 12; i++) 'Upper number$i'],
      [for (var i = 0; i < 12; i++) 'Lower number$i'],
    ]);
  });

  test('shelves seen at a slant stay apart', () {
    double y(double x) => 0.25 * x;
    final photo = layOut([
      for (var i = 0; i < 12; i++) ...[
        down('Upper number$i', 60 + i * 70, 100 + y(i * 70), 330 + y(i * 70)),
        down('Lower number$i', 60 + i * 70, 420 + y(i * 70), 650 + y(i * 70)),
      ],
    ], [
      for (var i = 0; i <= 12; i++) ...[
        side(25 + i * 70, 80 + y(i * 70), 360 + y(i * 70)),
        side(25 + i * 70, 400 + y(i * 70), 680 + y(i * 70)),
      ],
    ]);
    expect(photo.shelves.map((s) => s.books.length), [12, 12]);
  });

  test('author and title on one spine are one book, whichever way it runs', () {
    final photo = layOut([
      down('Steinbeck', 100, 100, 250),
      down('The Grapes of Wrath', 100, 280, 600),
      down('Moromeții', 200, 100, 330, upwards: true),
      down('Marin Preda', 200, 360, 600, upwards: true),
      down('Third spine here', 300, 100, 600),
    ]);
    expect(texts(photo), [
      ['Steinbeck The Grapes of Wrath', 'Marin Preda Moromeții', 'Third spine here'],
    ]);
    expect(photo.books.first.parts, hasLength(2));
  });

  test('two rows of print side by side are one book unless an edge is between',
      () {
    final lines = [
      down('The Iowa Baseball', 100, 100, 500),
      down('Confederacy Kinsella', 122, 110, 500),
      down('Another title', 200, 100, 500),
    ];
    expect(layOut(lines).books, hasLength(2));
    expect(layOut(lines, [side(111, 90, 510)]).books, hasLength(3));
  });

  test('a pile is read from the bottom up', () {
    final photo = layOut([
      across('Top of pile', 100, 500, 100),
      across('Middle of pile', 110, 520, 150),
      across('Bottom of pile', 90, 500, 200),
    ]);
    expect(texts(photo), [
      ['Bottom of pile', 'Middle of pile', 'Top of pile'],
    ]);
    expect(photo.books.map((b) => b.pose).toSet(), {SeenPose.flat});
  });

  test('stray letters are not books', () {
    final photo = layOut([
      down('A proper title', 100, 100, 500),
      down('Another proper title', 160, 100, 500),
      ReadLine(
        sideways: true,
        letters: 10,
        box: const PhotoBox(300, 200, 310, 230),
        readings: [reading('ie', sure: 0.5)],
      ),
    ]);
    expect(photo.books, hasLength(2));
  });

  test('no lines, no shelves', () => expect(layOut(const []).isEmpty, isTrue));

  test('lines from a turned picture come back to their place', () {
    // A spine at x 200..240, y 100..500 in a photo of 1000 x 800. Turned a
    // quarter to the left, (x, y) is at (y, 1000 - x), at twice the size here.
    Point<double> turned(double x, double y) => Point(y * 2, (1000 - x) * 2);
    final line = lineFromCorners(
      (
        text: 'Down the spine',
        corners: [
          turned(240, 100), turned(240, 500), turned(200, 500), turned(200, 100), //
        ],
        confidence: 0.9,
      ),
      turn: 1,
      scale: 2,
      width: 1000,
      height: 800,
    )!;
    expect(line.sideways, isTrue);
    expect(line.readings.single.upwards, isFalse);
    expect(line.letters, closeTo(40, 0.1));
    expect('${line.box}', '[200,100 240,500]');
  });

  test('a line read from two pictures is one line with both readings', () {
    final merged = mergeLines([
      down('Grapes 0f Wralh', 100, 100, 500),
      down('The Grapes of Wrath', 101, 98, 505),
      down('Other book', 160, 100, 500),
    ]);
    expect(merged, hasLength(2));
    expect(merged.expand((l) => l.readings), hasLength(3));
  });
}
