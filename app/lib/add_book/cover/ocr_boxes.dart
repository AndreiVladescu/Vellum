import 'dart:math' as math;

import 'cover_text.dart';

/// A line as ML Kit reports it: four corners, clockwise from the top left **of
/// the text**, so they say which way it runs.
typedef CorneredLine = ({
  String text,
  List<math.Point<double>> corners,
  double? confidence,
});

/// Turns lines with corners into [OcrLine]s of an upright page.
///
/// A cover lying on a table is often photographed "sideways": held flat, a
/// phone cannot tell which way is up. The recogniser reads it all the same, but
/// top and bottom are then left and right. So the direction most of the text
/// runs in is taken as level, and lines that run across it (up the side of a
/// cover) come out narrow and tall.
List<OcrLine> uprightLines(List<CorneredLine> lines) {
  final turns = [0.0, 0.0, 0.0, 0.0];
  for (final line in lines) {
    turns[_quarterTurns(line.corners)] += line.text.length;
  }
  var turn = 0;
  for (var i = 1; i < 4; i++) {
    if (turns[i] > turns[turn]) turn = i;
  }

  final out = <OcrLine>[];
  for (final line in lines) {
    final c = [for (final p in line.corners) _turnBack(p, turn)];
    final left = c.map((p) => p.x).reduce(math.min);
    final right = c.map((p) => p.x).reduce(math.max);
    final top = c.map((p) => p.y).reduce(math.min);
    final bottom = c.map((p) => p.y).reduce(math.max);
    final across = _quarterTurns(line.corners) != turn;
    // Of a slanted line, the letters' height and not the box's.
    final height = across
        ? bottom - top
        : (c[0].distanceTo(c[3]) + c[1].distanceTo(c[2])) / 2;
    out.add(OcrLine(
      line.text,
      left: left,
      top: (top + bottom) / 2 - height / 2,
      width: right - left,
      height: height,
      confidence: line.confidence,
    ));
  }
  return out;
}

/// 0 for text running left to right, 1 for downwards, 2 for upside down, 3 for
/// upwards.
int _quarterTurns(List<math.Point<double>> corners) {
  final along = corners[1] - corners[0];
  return (math.atan2(along.y, along.x) / (math.pi / 2)).round() % 4;
}

math.Point<double> _turnBack(math.Point<double> p, int turn) => switch (turn) {
      1 => math.Point(p.y, -p.x),
      2 => math.Point(-p.x, -p.y),
      3 => math.Point(-p.y, p.x),
      _ => p,
    };
