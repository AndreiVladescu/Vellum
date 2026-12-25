/// From lines of print to books on shelves.
///
/// Pure geometry on what a text recogniser found: which lines are on the same
/// spine, which spines stand on the same plank, and which books lie flat. See
/// `shelf_reader.dart` for where the lines come from.
library;

import 'dart:math' as math;

import '../../add_book/cover/ocr_boxes.dart' show CorneredLine;
import 'seen_shelf.dart';

/// A line of print in the photo, with everything that was read in it.
class ReadLine {
  const ReadLine({
    required this.sideways,
    required this.letters,
    required this.box,
    this.slope = 0,
    this.readings = const [],
  });

  /// Whether it runs up or down the photo rather than across.
  final bool sideways;

  /// Height of the letters.
  final double letters;
  final PhotoBox box;

  /// Sideways pixels per pixel along the line.
  final double slope;
  final List<LineReading> readings;

  ReadLine read(List<LineReading> readings) => ReadLine(
        sideways: sideways,
        letters: letters,
        box: box,
        slope: slope,
        readings: [...readings]..sort((a, b) => b.worth.compareTo(a.worth)),
      );

  double get length => sideways ? box.height : box.width;
}

/// A long straight edge in the photo: the side of a book, or a plank.
typedef PhotoEdge = ({
  double x1,
  double y1,
  double x2,
  double y2,

  /// Whether it runs up the photo, like the side of a standing book.
  bool upright,
});

class PhotoLines {
  const PhotoLines({
    required this.width,
    required this.height,
    required this.lines,
    this.edges = const [],
  });

  final int width;
  final int height;
  final List<ReadLine> lines;
  final List<PhotoEdge> edges;
}

/// A line as ML Kit gives it, put back into the upright photo.
///
/// [turn] is how many quarters the picture it was read from had been turned to
/// the left, [scale] its size against the photo's [width] x [height].
ReadLine? lineFromCorners(
  CorneredLine line, {
  required int turn,
  required double scale,
  required int width,
  required int height,
}) {
  math.Point<double> back(math.Point<double> p) {
    final x = p.x / scale, y = p.y / scale;
    return switch (turn) {
      1 => math.Point(width - y, x),
      3 => math.Point(y, height - x),
      _ => math.Point(x, y),
    };
  }

  final c = [for (final p in line.corners) back(p)];
  if (c.length != 4) return null;
  final along = c[1] - c[0];
  final sideways = along.y.abs() > along.x.abs();
  final reading = LineReading.of([
    for (final word in line.text.split(RegExp(r'\s+')))
      (word, line.confidence ?? 0.6),
  ], upwards: sideways && along.y < 0);
  if (reading == null) return null;
  final xs = c.map((p) => p.x), ys = c.map((p) => p.y);
  return ReadLine(
    sideways: sideways,
    letters: (c[0].distanceTo(c[3]) + c[1].distanceTo(c[2])) / 2,
    box: PhotoBox(xs.reduce(math.min), ys.reduce(math.min), xs.reduce(math.max),
        ys.reduce(math.max)),
    slope: sideways
        ? (along.y == 0 ? 0 : along.x / along.y)
        : (along.x == 0 ? 0 : along.y / along.x),
    readings: [reading],
  );
}

/// Lines read more than once, from the photo turned different ways, made one
/// with all their readings.
List<ReadLine> mergeLines(List<ReadLine> lines) {
  final sorted = [...lines]
    ..sort((a, b) => b.readings.first.worth.compareTo(a.readings.first.worth));
  final kept = <ReadLine>[];
  for (final line in sorted) {
    final at = kept.indexWhere((k) =>
        k.sideways == line.sideways && _shared(k.box, line.box) > 0.5);
    if (at < 0) {
      kept.add(line);
    } else {
      kept[at] = kept[at].read([...kept[at].readings, ...line.readings]);
    }
  }
  return kept;
}

/// How much of the smaller box the two share, 0 to 1.
double _shared(PhotoBox a, PhotoBox b) {
  final w = _overlap(a.left, a.right, b.left, b.right);
  final h = _overlap(a.top, a.bottom, b.top, b.bottom);
  if (w <= 0 || h <= 0) return 0;
  return w * h / math.max(1, math.min(a.width * a.height, b.width * b.height));
}

double _overlap(double a1, double a2, double b1, double b2) =>
    math.min(a2, b2) - math.max(a1, b1);

// --- From lines to books -----------------------------------------------------

/// The books on the shelves in [photo], from the lines read in it.
SeenPhoto layOutSpines(PhotoLines photo) {
  final lines = [
    for (final line in photo.lines)
      if (_saysSomething(line)) line,
  ];
  final edges = _Edges(photo, lines);
  final upright = [for (final l in lines) if (l.sideways) l];
  final level = [for (final l in lines) if (!l.sideways) l];

  // Print across the photo is the spine of a book lying flat, or a word or two
  // across a thick spine that stands, or a face-out cover. A long line that
  // crosses no spine is the first.
  final flat = <ReadLine>[], across = <ReadLine>[];
  for (final line in level) {
    final crossed = upright
        .where((u) => u.length > 4 * u.letters && _shared(u.box, line.box) > 0.3)
        .length;
    (line.length >= 5.5 * line.letters && crossed == 0 ? flat : across).add(line);
  }
  // The other way about: short print down the photo on a book lying flat.
  final standing = <ReadLine>[];
  final onFlat = <ReadLine>[];
  for (final line in upright) {
    final short = line.length < 4 * line.letters;
    // Letters of a title that runs across, taken for a line of their own.
    if (!_solid(line) && flat.any((f) => _shared(f.box, line.box) > 0.4)) {
      continue;
    }
    (short && flat.any((f) => _beside(line, f)) ? onFlat : standing).add(line);
  }

  final shelves = <_Shelf>[
    for (final row in _rows(standing, edges))
      _Shelf([for (final spine in _spines(row, edges)) _Spine(spine, SeenPose.upright)]),
  ];

  _addAcross(across, shelves, flat);
  for (final shelf in shelves) {
    shelf.dropJunk();
  }
  shelves.removeWhere((s) => s.spines.isEmpty);
  _addFlat(flat, onFlat, shelves);
  _joinLevel(shelves);

  final seen = <SeenShelf>[];
  for (final shelf in shelves) {
    shelf.dropJunk();
    final books = shelf.toBooks();
    if (books.isEmpty) continue;
    seen.add(SeenShelf(
      box: books.map((b) => b.box).reduce((a, b) => a.union(b)),
      books: books,
    ));
  }
  seen.sort((a, b) => a.box.centerY.compareTo(b.box.centerY));
  return SeenPhoto(
    width: photo.width,
    height: photo.height,
    shelves: seen,
    by: SeenBy.device,
  );
}

/// What the straight edges of the photo say about the lines of print in it.
class _Edges {
  _Edges(PhotoLines photo, List<ReadLine> lines) {
    final sideways = [for (final l in lines) if (l.sideways) l];
    for (final e in photo.edges) {
      if (e.upright) {
        // Letters have straight stems, and a line of them makes an edge.
        final middle = (e.y1 + e.y2) / 2;
        final x = (e.x1 + e.x2) / 2;
        final print = sideways.any((l) =>
            middle > l.box.top &&
            middle < l.box.bottom &&
            (x - l.box.centerX - l.slope * (middle - l.box.centerY)).abs() <
                0.42 * l.letters);
        if (!print) sides.add(e);
      }
    }
  }

  final sides = <PhotoEdge>[];

  static double _xAt(PhotoEdge e, double y) =>
      e.x1 + (e.x2 - e.x1) * (y - e.y1) / math.max(1, e.y2 - e.y1);

  /// How much of the height the two share has the side of a book between them.
  double sideBetween(ReadLine a, ReadLine b) {
    final left = a.box.centerX < b.box.centerX ? a : b;
    final right = identical(left, a) ? b : a;
    final top = math.min(a.box.top, b.box.top);
    final bottom = math.max(a.box.bottom, b.box.bottom);
    final reached = <(double, double)>[];
    for (final e in sides) {
      final from = math.max(top, e.y1), to = math.min(bottom, e.y2);
      if (to <= from) continue;
      final y = (from + to) / 2;
      final x = _xAt(e, y);
      final l = left.box.centerX + left.slope * (y - left.box.centerY);
      final r = right.box.centerX + right.slope * (y - right.box.centerY);
      if (x > l + 0.4 * left.letters && x < r - 0.4 * right.letters) {
        reached.add((from, to));
      }
    }
    return _covered(reached) / math.max(1, bottom - top);
  }

  /// The nearest side of a book on either hand of [box], if there is one
  /// before [most] pixels.
  double? sideOf(PhotoBox box, {required bool left, required double most}) {
    final tries = <(double, double)>[];
    for (final e in sides) {
      final shared = _overlap(box.top, box.bottom, e.y1, e.y2);
      if (shared < 0.25 * math.min(box.height, e.y2 - e.y1)) continue;
      final x = _xAt(e, (math.max(box.top, e.y1) + math.min(box.bottom, e.y2)) / 2);
      final away = left ? box.left - x : x - box.right;
      if (away > -0.15 * box.width && away < most) {
        tries.add((away, e.y2 - e.y1));
      }
    }
    if (tries.isEmpty) return null;
    // The side is a longer edge than any ornament next to the print.
    final longest = tries.map((t) => t.$2).reduce(math.max);
    final near = tries.where((t) => t.$2 > 0.6 * longest).map((t) => t.$1);
    final away = near.reduce(math.min);
    return left ? box.left - away : box.right + away;
  }
}

/// Length covered by [spans] together.
double _covered(List<(double, double)> spans) {
  spans.sort((a, b) => a.$1.compareTo(b.$1));
  var sum = 0.0, end = double.negativeInfinity;
  for (final (from, to) in spans) {
    if (to <= end) continue;
    sum += to - math.max(from, end);
    end = to;
  }
  return sum;
}

bool _saysSomething(ReadLine line) {
  if (line.readings.isEmpty) return false;
  final best = line.readings.first;
  final letters =
      RegExp(r'[\p{L}\p{N}]', unicode: true).allMatches(best.text).length;
  return letters >= 3 && best.confidence >= 0.45 ||
      letters == 2 && best.confidence >= 0.85;
}

/// Whether short sideways print sits on the same strip as a flat book's line.
bool _beside(ReadLine line, ReadLine flat) {
  final gap = math.max(line.box.left - flat.box.right,
      flat.box.left - line.box.right);
  return _overlap(line.box.top, line.box.bottom, flat.box.top, flat.box.bottom) >
          0.5 * math.min(line.box.height, flat.box.height) &&
      gap < 8 * flat.letters;
}

class _Spine {
  _Spine(this.lines, this.pose);

  final List<ReadLine> lines;
  final SeenPose pose;

  PhotoBox get box => lines.map((l) => l.box).reduce((a, b) => a.union(b));

  /// Along the spine.
  double get long => pose == SeenPose.flat ? box.width : box.height;

  SeenBook? toBook() {
    // The order in which a person reads them: along the spine first, or line
    // by line. Which one it was is not known, so both are kept.
    final along = [...lines], across = [...lines];
    if (pose == SeenPose.flat) {
      along.sort((a, b) => a.box.left.compareTo(b.box.left));
      across.sort((a, b) => a.box.top.compareTo(b.box.top));
    } else {
      final upwards = lines.first.sideways && lines.first.readings.first.upwards;
      final way = upwards ? -1 : 1;
      along.sort((a, b) => way * a.box.top.compareTo(b.box.top));
      across.sort((a, b) => way * b.box.centerX.compareTo(a.box.centerX));
    }
    final best = LineReading.join([for (final l in along) l.readings.first]);
    final readings = <LineReading>[
      best,
      if (lines.length > 1) ...[
        LineReading.join([for (final l in across) l.readings.first]),
        // Each line's next best, in case the best one slipped.
        if (lines.any((l) => l.readings.length > 1))
          LineReading.join([
            for (final l in along)
              l.readings.length > 1 ? l.readings[1] : l.readings.first,
          ]),
      ],
      for (final l in lines) ...l.readings.take(lines.length > 1 ? 4 : 6),
    ];
    return SeenBook(
      box: box,
      pose: pose,
      readings: readings,
      text: best.text,
      parts: [
        if (lines.length > 1)
          for (final l in along)
            SeenBook(
              box: l.box,
              pose: pose,
              readings: l.readings.take(6).toList(),
              text: l.readings.first.text,
            ),
      ],
    );
  }
}

class _Shelf {
  _Shelf(this.spines);

  final List<_Spine> spines;

  PhotoBox get box => spines.map((s) => s.box).reduce((a, b) => a.union(b));

  void dropJunk() {
    // A few stray letters on their own are a crease or a picture, unless they
    // stand as tall as a book's name does here.
    final sizes = [for (final s in spines) if (_words(s) >= 5) s.long]..sort();
    final usual = sizes.isEmpty ? 0 : sizes[sizes.length ~/ 2];
    spines.removeWhere(
        (s) => _words(s) < 3 || _words(s) < 5 && s.long < 0.5 * usual);
  }

  List<SeenBook> toBooks() {
    final sorted = [...spines]..sort((a, b) {
        final p = a.box, q = b.box;
        // A stack stays together, from the bottom up.
        if (a.pose == SeenPose.flat &&
            b.pose == SeenPose.flat &&
            _overlap(p.left, p.right, q.left, q.right) >
                0.4 * math.min(p.width, q.width)) {
          return q.centerY.compareTo(p.centerY);
        }
        return p.centerX.compareTo(q.centerX);
      });
    return [for (final s in sorted) ?s.toBook()];
  }
}

int _words(_Spine s) => [
      for (final l in s.lines)
        l.readings.map((r) => r.clearLetters).reduce(math.max),
    ].reduce(math.max);

/// Splits sideways lines into the shelves they stand on.
///
/// Between two shelves a straight, more or less level line can be drawn that
/// crosses hardly any print and hardly any side of a book, with plenty of both
/// above and below it. Through the middle of a shelf there is no such line.
List<List<ReadLine>> _rows(List<ReadLine> lines, _Edges edges) {
  if (lines.isEmpty) return const [];
  // The sides of books tell more than the print, which stops and starts.
  final print = edges.sides.length < 20 ? 1.0 : 0.0;
  final bars = <_Bar>[
    for (final l in lines)
      _Bar(l.box.centerX, l.box.top, l.box.bottom, _solid(l) ? print : 0, l),
    if (print == 0)
      for (final e in edges.sides)
        _Bar((e.x1 + e.x2) / 2, math.min(e.y1, e.y2), math.max(e.y1, e.y2), 1,
          null),
  ];
  final rows = <List<ReadLine>>[];
  void split(List<_Bar> some, int depth) {
    final cut = depth > 24 ? null : _bestCut(some);
    if (cut == null) {
      final row = [for (final b in some) ?b.line];
      if (row.isNotEmpty) rows.add(row);
      return;
    }
    split([for (final b in some) if (cut(b)) b], depth + 1);
    split([for (final b in some) if (!cut(b)) b], depth + 1);
  }

  split(bars, 0);
  return rows;
}

/// A line that is surely print.
bool _solid(ReadLine l) =>
    l.readings.first.confidence > 0.5 && l.length > 4 * l.letters;

/// Something that runs up the photo: a line of print or the side of a book.
class _Bar {
  const _Bar(this.x, this.top, this.bottom, this.weight, this.line);

  final double x;
  final double top;
  final double bottom;
  final double weight;
  final ReadLine? line;
}

/// The best place to cut [bars] in two, as a test for the first half: between
/// two shelves, or between two bookcases side by side.
bool Function(_Bar)? _bestCut(List<_Bar> bars) {
  final lines = [for (final b in bars) ?b.line];
  if (lines.length < 4) return null;
  final letters = lines.map((l) => l.letters).toList()..sort();
  final size = letters[letters.length * 2 ~/ 3];

  // An empty strip from top to bottom, much wider than a book.
  final byX = [...lines]..sort((a, b) => a.box.left.compareTo(b.box.left));
  var reach = byX.first.box.right;
  final empty = math.max(14 * size,
      0.2 * (byX.last.box.right - byX.first.box.left));
  for (final l in byX.skip(1)) {
    if (l.box.left - reach > empty) {
      final at = (l.box.left + reach) / 2;
      return (b) => b.x < at;
    }
    reach = math.max(reach, l.box.right);
  }

  final from = byX.first.box.left, across = math.max(1.0, reach - from);
  final count = (across / (1.5 * size)).ceil().clamp(6, 48);
  final strips = List.generate(count, (_) => <_Bar>[]);
  for (final b in bars) {
    final at = ((b.x - from) / across * count).floor();
    if (at >= 0 && at < count) strips[at].add(b);
  }
  // Only where there are books; a picture on the wall has edges too. The sides
  // of a thick book are a little way from its print.
  final printed = [
    for (final s in strips) s.any((b) => b.line != null && _solid(b.line!)),
  ];
  for (var i = count - 1; i >= 0; i--) {
    if (!printed.sublist(math.max(0, i - 1), math.min(count, i + 2)).contains(true)) {
      strips.removeAt(i);
    }
  }
  final counted = [for (final s in strips) for (final b in s) if (b.weight > 0) b];
  if (counted.isEmpty) return null;

  final lengths = lines.map((l) => l.length).toList()..sort();
  final step = math.max(2.0, lengths[lengths.length ~/ 2] / 24);
  final byPrint = !bars.any((b) => b.line == null);
  var best = byPrint ? 0.15 : 0.4;
  double? bestSlope, bestAt;
  for (var s = -10; s <= 10; s++) {
    final slope = s * 0.035;
    var low = double.infinity, high = double.negativeInfinity;
    for (final b in counted) {
      low = math.min(low, b.top - slope * b.x);
      high = math.max(high, b.bottom - slope * b.x);
    }
    final n = ((high - low) / step).ceil() + 1;
    if (n < 6 || n > 20000) continue;
    // How much is crossed at each height, strip by strip across the photo: the
    // post of a bookcase is a lot of edges, but all in one place.
    final crossed = List<double>.filled(n + 1, 0);
    for (final strip in strips) {
      final here = List<double>.filled(n + 1, 0);
      for (final b in strip) {
        final trim = 0.06 * (b.bottom - b.top);
        final from = ((b.top + trim - slope * b.x - low) / step).round();
        final to = ((b.bottom - trim - slope * b.x - low) / step).round();
        for (var i = from.clamp(0, n); i < to.clamp(0, n); i++) {
          here[i] = math.min(2, here[i] + b.weight);
        }
      }
      for (var i = 0; i <= n; i++) {
        crossed[i] += here[i];
      }
    }
    final above = List<double>.filled(n + 1, 0), below = [...above];
    for (var i = 1; i <= n; i++) {
      above[i] = math.max(above[i - 1], crossed[i - 1]);
    }
    for (var i = n - 1; i >= 0; i--) {
      below[i] = math.max(below[i + 1], crossed[i + 1]);
    }
    for (var i = 1; i < n; i++) {
      final least = math.min(above[i], below[i]);
      if (least < (byPrint ? 4 : 2)) continue;
      // The middle of the emptiest stretch, and flat before slanted.
      final wide = (crossed[math.max(0, i - 1)] + crossed[i] + crossed[i + 1]) / 3;
      final score = (wide + 0.15) / least + 0.002 * s.abs();
      if (score < best) {
        best = score;
        bestSlope = slope;
        bestAt = low + i * step;
      }
    }
  }
  if (bestSlope == null) return null;
  final slope = bestSlope, at = bestAt!;
  bool first(_Bar b) => (b.top + b.bottom) / 2 - slope * b.x < at;
  // Books on both sides are about as tall. Where one side has only short bits,
  // it is the foot of the same books, with the publishers' names.
  double tall(Iterable<_Bar> some) {
    final sizes = [for (final b in some) b.bottom - b.top]..sort();
    return sizes.isEmpty ? 0 : sizes[(sizes.length * 0.8).floor()];
  }

  final a = tall(counted.where(first));
  final b = tall(counted.where((b) => !first(b)));
  if (math.min(a, b) < 0.4 * math.max(a, b)) return null;
  return first;
}

/// Splits the lines of one shelf into spines.
List<List<ReadLine>> _spines(List<ReadLine> row, _Edges edges) {
  final sorted = [...row]..sort((a, b) => b.length.compareTo(a.length));
  final spines = <List<ReadLine>>[];
  for (final line in sorted) {
    List<ReadLine>? best;
    var most = 0.0;
    for (final spine in spines) {
      for (final other in spine) {
        // Where the other line would be at this one's height, if it went on.
        final away = other.slope * (line.box.centerY - other.box.centerY);
        final half = math.max(other.letters, 1) / 2, mine = line.letters / 2;
        final center = other.box.centerX + away;
        final shared = _overlap(center - half, center + half,
                line.box.centerX - mine, line.box.centerX + mine) /
            math.min(2 * half, 2 * mine);
        final clear = _overlap(other.box.top, other.box.bottom, line.box.top,
                line.box.bottom) <
            0.25 * math.min(other.box.height, line.box.height);
        if (clear && shared > 0.55 && shared > most) {
          most = shared;
          best = spine;
        }
        // Two lines side by side: one title in two rows, unless there is the
        // side of a book between them.
        if (!clear || shared <= 0.55) {
          final gap = (line.box.centerX - center).abs() - half - mine;
          final beside = _overlap(other.box.top, other.box.bottom, line.box.top,
                  line.box.bottom) /
              math.min(other.box.height, line.box.height);
          if (most == 0 &&
              gap < 0.7 * math.max(other.letters, line.letters) &&
              beside > 0.5 &&
              edges.sideBetween(other, line) < 0.25) {
            most = 0.01;
            best = spine;
          }
        }
      }
    }
    best == null ? spines.add([line]) : best.add(line);
  }
  return spines;
}

/// Words printed across standing spines, one under the other.
void _addAcross(
    List<ReadLine> lines, List<_Shelf> shelves, List<ReadLine> flat) {
  final columns = <List<ReadLine>>[];
  final sorted = [...lines]..sort((a, b) => a.box.top.compareTo(b.box.top));
  for (final line in sorted) {
    if (line.length > 9 * line.letters) continue;
    final column = columns.where((c) {
      final last = c.last;
      return _overlap(last.box.left, last.box.right, line.box.left, line.box.right) >
              0.6 * math.min(last.box.width, line.box.width) &&
          line.box.top - last.box.bottom < 2.5 * math.max(last.letters, line.letters);
    }).firstOrNull;
    column == null ? columns.add([line]) : column.add(line);
  }
  for (final column in columns) {
    final box = column.map((l) => l.box).reduce((a, b) => a.union(b));
    // On a spine that is already there, or a spine of its own.
    _Spine? on;
    for (final shelf in shelves) {
      for (final spine in shelf.spines) {
        final s = spine.box;
        if (_overlap(s.left, s.right, box.left, box.right) >
                0.8 * math.min(s.width, box.width) &&
            box.top < s.bottom + s.height &&
            box.bottom > s.top - s.height) {
          on = spine;
        }
      }
    }
    if (on != null) {
      on.lines.addAll(column);
      continue;
    }
    if (column.length < 2 && column.first.readings.first.worth < 1.8) continue;
    final spine = _Spine(column, SeenPose.upright);
    final shelf = shelves
        .where((s) => s.spines.any((o) =>
            _overlap(o.box.top, o.box.bottom, box.top, box.bottom) >
            0.5 * math.min(o.box.height, box.height)))
        .firstOrNull;
    shelf == null ? shelves.add(_Shelf([spine])) : shelf.spines.add(spine);
  }
}

/// A pile or a few books next to a row, at the same height, stand on the same
/// plank.
void _joinLevel(List<_Shelf> shelves) {
  shelves.sort((a, b) => b.spines.length.compareTo(a.spines.length));
  for (var i = 0; i < shelves.length; i++) {
    for (var j = shelves.length - 1; j > i; j--) {
      final a = shelves[i].box, b = shelves[j].box;
      bool pile(_Shelf s) => s.spines.every((b) => b.pose == SeenPose.flat);
      final small = shelves[j].spines.length < 3 ||
          pile(shelves[i]) ||
          pile(shelves[j]);
      if (small &&
          _overlap(a.top, a.bottom, b.top, b.bottom) >
              0.6 * math.min(a.height, b.height)) {
        shelves[i].spines.addAll(shelves.removeAt(j).spines);
      }
    }
  }
}

/// Books lying down: on their own, or on top of a row.
void _addFlat(
    List<ReadLine> flat, List<ReadLine> onFlat, List<_Shelf> shelves) {
  final books = <List<ReadLine>>[];
  final sorted = [...flat]..sort((a, b) => b.length.compareTo(a.length));
  for (final line in [...sorted, ...onFlat]) {
    final book = books.where((b) => b.any((other) {
          final away = other.slope * (line.box.centerX - other.box.centerX);
          final mine = line.sideways ? line.length : line.letters;
          final center = other.box.centerY + away;
          final shared = _overlap(center - other.letters / 2,
                  center + other.letters / 2, line.box.centerY - mine / 2,
                  line.box.centerY + mine / 2) /
              math.min(other.letters, mine);
          final gap = math.max(line.box.left - other.box.right,
              other.box.left - line.box.right);
          return shared > 0.55 && gap < 14 * math.max(other.letters, line.letters);
        })).firstOrNull;
    book == null ? books.add([line]) : book.add(line);
  }
  final loose = <_Spine>[];
  for (final book in books) {
    final spine = _Spine(book, SeenPose.flat);
    final box = spine.box;
    final shelf = shelves.where((s) {
      final near = s.spines.where((o) =>
          o.pose == SeenPose.upright &&
          _overlap(o.box.left - 6 * book.first.letters,
                  o.box.right + 6 * book.first.letters, box.left, box.right) >
              0);
      return near.isNotEmpty &&
          near.any((o) =>
              box.bottom > o.box.top - 0.6 * o.box.height &&
              box.top < o.box.bottom);
    }).firstOrNull;
    shelf == null ? loose.add(spine) : shelf.spines.add(spine);
  }
  // What is left is piles standing by themselves.
  loose.sort((a, b) => a.box.top.compareTo(b.box.top));
  final piles = <List<_Spine>>[];
  for (final book in loose) {
    final pile = piles.where((p) {
      final last = p.last.box;
      return _overlap(last.left, last.right, book.box.left, book.box.right) > 0 &&
          // Room for a few books that could not be read.
          book.box.top - last.bottom < 14 * math.max(last.height, book.box.height);
    }).firstOrNull;
    pile == null ? piles.add([book]) : pile.add(book);
  }
  shelves.addAll([for (final p in piles) _Shelf(p)]);
}
