/// Finding the lines of print on a shelf of spines, before anything reads them.
///
/// `tesseract` is made for pages. Given a photo of a bookcase it picks one
/// threshold for dark and light spines alike and loses most of them: on the
/// photos this was built with it found a third of the words. So the lines are
/// found here, cut out one by one, straightened, and handed over as a page of
/// black print on white (`shelf_reader.dart`), which finds twice as many.
///
/// Pure Dart on bytes. Everything is in the *frame* in which the print runs
/// from left to right; for upright books that is the photo turned a quarter.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// One channel of a picture.
class Plane {
  Plane(this.width, this.height, this.bytes);

  final int width;
  final int height;
  final Uint8List bytes;

  /// Turned so that print running down the photo runs left to right.
  Plane turnedLeft() {
    final out = Uint8List(bytes.length);
    // (x, y) goes to (y, width - 1 - x).
    for (var y = 0; y < height; y++) {
      final row = y * width;
      for (var x = 0; x < width; x++) {
        out[(width - 1 - x) * height + y] = bytes[row + x];
      }
    }
    return Plane(height, width, out);
  }
}

/// A line of print: its left end, height, and how much it climbs or falls.
/// The top edge runs from ([x], [y]) to ([x] + [w], [y] + [slope] * [w]).
class PrintLine {
  const PrintLine(this.x, this.y, this.w, this.h, this.slope);

  final double x, y, w, h, slope;

  double topAt(double at) => y + slope * (at - x);

  /// The middle of the line's height, halfway along.
  double get midY => topAt(x + w / 2) + h / 2;

  @override
  String toString() => 'PrintLine(${x.round()},${y.round()} '
      '${w.round()}x${h.round()} / ${slope.toStringAsFixed(2)})';
}

const _least = 9.0;
const _most = 90.0;

/// The lines of print in [plane].
///
/// Letters are upright strokes standing close together, so along a line of
/// print the brightness changes sideways all the time, and nowhere else: the
/// edge between two books runs *along* the line and does not count.
List<PrintLine> findPrintLines(Plane plane) {
  final strokes = _strokes(plane);
  final found = <PrintLine>[
    // Small print and large print.
    ..._linesIn(strokes, plane.width, plane.height, 21, 3),
    ..._linesIn(strokes, plane.width, plane.height, 45, 7),
  ]..sort((a, b) => (b.w * b.h).compareTo(a.w * a.h));

  final kept = <PrintLine>[];
  for (final line in found) {
    if (!kept.any((k) => _inside(line, k))) kept.add(line);
  }
  return kept;
}

/// Whether [a] is another view of the larger [b].
bool _inside(PrintLine a, PrintLine b) {
  final along = math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x);
  if (along <= 0.8 * a.w || a.h <= 0.6 * b.h) return false;
  final at = a.x + a.w / 2;
  final top = a.topAt(at), other = b.topAt(at);
  return math.min(top + a.h, other + b.h) - math.max(top, other) > 0.7 * a.h;
}

/// 1 where the brightness changes sideways more than it does around there.
Uint8List _strokes(Plane plane) {
  final w = plane.width, h = plane.height;
  final src = plane.bytes;
  final change = Uint8List(w * h);
  for (var y = 1; y < h - 1; y++) {
    final row = y * w;
    for (var x = 2; x < w - 2; x++) {
      final i = row + x;
      // A 1-2-1 blur in both directions, one pixel to either side.
      int column(int j) => src[j - w] + 2 * src[j] + src[j + w];
      final right = column(i) + 2 * column(i + 1) + column(i + 2);
      final left = column(i - 2) + 2 * column(i - 1) + column(i);
      final d = (right - left).abs() ~/ 16;
      change[i] = d > 255 ? 255 : d;
    }
  }

  const reach = 30;
  final out = Uint8List(w * h);
  final columns = List<int>.filled(w, 0);
  int square(int y, int x) {
    final v = change[y * w + x];
    return v * v;
  }

  for (var y = 0; y < math.min(reach, h); y++) {
    for (var x = 0; x < w; x++) {
      columns[x] += square(y, x);
    }
  }
  for (var y = 0; y < h; y++) {
    if (y + reach < h) {
      for (var x = 0; x < w; x++) {
        columns[x] += square(y + reach, x);
      }
    }
    if (y - reach - 1 >= 0) {
      for (var x = 0; x < w; x++) {
        columns[x] -= square(y - reach - 1, x);
      }
    }
    var sum = 0;
    for (var x = 0; x < math.min(reach, w); x++) {
      sum += columns[x];
    }
    const area = (2 * reach + 1) * (2 * reach + 1);
    for (var x = 0; x < w; x++) {
      if (x + reach < w) sum += columns[x + reach];
      if (x - reach - 1 >= 0) sum -= columns[x - reach - 1];
      final v = change[y * w + x];
      // 0.81 = 0.9 squared.
      if (v > 14 && v * v * area > 0.81 * sum) out[y * w + x] = 1;
    }
  }
  return out;
}

List<PrintLine> _linesIn(Uint8List strokes, int w, int h, int bw, int bh) {
  var mask = _dense(strokes, w, h, bw, bh);
  // Across the gaps between words, then without the specks.
  mask = _spread(mask, w, h, bw, 0);
  mask = _shrink(mask, w, h, bw, 0);
  mask = _shrink(mask, w, h, bw ~/ 2, bh ~/ 2);
  mask = _spread(mask, w, h, bw ~/ 2, bh ~/ 2);
  return _components(mask, w, h);
}

/// 1 where a [bw] x [bh] box around the pixel is at least 22% strokes.
Uint8List _dense(Uint8List src, int w, int h, int bw, int bh) {
  final rx = bw ~/ 2, ry = bh ~/ 2;
  final least = 0.22 * bw * bh;
  final columns = List<int>.filled(w, 0);
  final out = Uint8List(w * h);
  for (var y = 0; y < math.min(ry, h); y++) {
    for (var x = 0; x < w; x++) {
      columns[x] += src[y * w + x];
    }
  }
  for (var y = 0; y < h; y++) {
    final enter = y + ry, leave = y - ry - 1;
    for (var x = 0; x < w; x++) {
      if (enter < h) columns[x] += src[enter * w + x];
      if (leave >= 0) columns[x] -= src[leave * w + x];
    }
    var sum = 0;
    for (var x = 0; x < math.min(rx, w); x++) {
      sum += columns[x];
    }
    for (var x = 0; x < w; x++) {
      if (x + rx < w) sum += columns[x + rx];
      if (x - rx - 1 >= 0) sum -= columns[x - rx - 1];
      if (sum > least) out[y * w + x] = 1;
    }
  }
  return out;
}

/// Every set pixel grows by [rx] and [ry].
Uint8List _spread(Uint8List src, int w, int h, int rx, int ry) =>
    _slide(src, w, h, rx, ry, (sum, _) => sum > 0);

/// Only pixels whose whole surroundings are set stay; the edge of the picture
/// counts as set.
Uint8List _shrink(Uint8List src, int w, int h, int rx, int ry) =>
    _slide(src, w, h, rx, ry, (sum, count) => sum == count);

Uint8List _slide(Uint8List src, int w, int h, int rx, int ry,
    bool Function(int sum, int count) keep) {
  var from = src;
  if (rx > 0) {
    final out = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      final row = y * w;
      var sum = 0, count = 0;
      for (var x = 0; x < math.min(rx, w); x++) {
        sum += from[row + x];
        count++;
      }
      for (var x = 0; x < w; x++) {
        if (x + rx < w) {
          sum += from[row + x + rx];
          count++;
        }
        if (x - rx - 1 >= 0) {
          sum -= from[row + x - rx - 1];
          count--;
        }
        if (keep(sum, count)) out[row + x] = 1;
      }
    }
    from = out;
  }
  if (ry > 0) {
    final out = Uint8List(w * h);
    final sums = List<int>.filled(w, 0);
    var count = 0;
    for (var y = 0; y < math.min(ry, h); y++) {
      count++;
      for (var x = 0; x < w; x++) {
        sums[x] += from[y * w + x];
      }
    }
    for (var y = 0; y < h; y++) {
      final enter = y + ry, leave = y - ry - 1;
      if (enter < h) count++;
      if (leave >= 0) count--;
      for (var x = 0; x < w; x++) {
        if (enter < h) sums[x] += from[enter * w + x];
        if (leave >= 0) sums[x] -= from[leave * w + x];
        if (keep(sums[x], count)) out[y * w + x] = 1;
      }
    }
    from = out;
  }
  return from;
}

typedef _Run = ({int y, int from, int to, int id});

/// The connected blobs of [mask] that have the shape of a line of print.
List<PrintLine> _components(Uint8List mask, int w, int h) {
  final runs = <_Run>[];
  final parent = <int>[];
  int root(int i) {
    while (parent[i] != i) {
      parent[i] = parent[parent[i]];
      i = parent[i];
    }
    return i;
  }

  var above = 0, aboveEnd = 0;
  for (var y = 0; y < h; y++) {
    final start = runs.length;
    var x = 0;
    final row = y * w;
    var a = above;
    while (x < w) {
      if (mask[row + x] == 0) {
        x++;
        continue;
      }
      final from = x;
      while (x < w && mask[row + x] == 1) {
        x++;
      }
      final id = parent.length;
      parent.add(id);
      while (a < aboveEnd && runs[a].to <= from) {
        a++;
      }
      for (var b = a; b < aboveEnd && runs[b].from < x; b++) {
        final r1 = root(runs[b].id), r2 = root(id);
        if (r1 != r2) parent[math.max(r1, r2)] = math.min(r1, r2);
      }
      runs.add((y: y, from: from, to: x, id: id));
    }
    above = start;
    aboveEnd = runs.length;
  }

  final blobs = <int, List<_Run>>{};
  for (final run in runs) {
    blobs.putIfAbsent(root(run.id), () => []).add(run);
  }
  return [for (final blob in blobs.values) ?_asLine(blob)];
}

PrintLine? _asLine(List<_Run> blob) {
  var left = blob.first.from, right = blob.first.to;
  var n = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0;
  for (final r in blob) {
    left = math.min(left, r.from);
    right = math.max(right, r.to);
    final len = (r.to - r.from).toDouble();
    final mid = (r.from + r.to - 1) / 2;
    n += len;
    sx += len * mid;
    sy += len * r.y;
    sxx += len * (mid * mid + (len * len - 1) / 12);
    sxy += len * mid * r.y;
  }
  final width = (right - left).toDouble();
  final height = blob.last.y - blob.first.y + 1;
  if (width < 2 * _least || n < 60) return null;
  var slope = 0.0;
  final spread = sxx - sx * sx / n;
  if (width > 3 * math.min(height, 30) && spread > 0) {
    slope = ((sxy - sx * sy / n) / spread).clamp(-0.25, 0.25);
  }

  // How high it is once the slope is taken out, without the odd tall bit.
  final low = <int, double>{};
  for (final r in blob) {
    // In pieces, as a long run of a sloping line crosses several heights.
    for (var x = r.from; x < r.to; x += 8) {
      final end = math.min(x + 8, r.to);
      final key = (r.y - slope * ((x + end) / 2 - left)).floor();
      low[key] = (low[key] ?? 0) + end - x;
    }
  }
  final keys = low.keys.toList()..sort();
  double at(double share) {
    var sum = 0.0;
    for (final k in keys) {
      sum += low[k]!;
      if (sum >= share * n) return k.toDouble();
    }
    return keys.last.toDouble();
  }

  final top = at(0.03), bottom = at(0.97);
  final tall = bottom - top;
  if (tall < _least || tall > _most || width < 1.3 * tall) return null;
  return PrintLine(left.toDouble(), top, width, tall, slope);
}

/// The letters of a line once cut out are this high.
const cutHeight = 36;
const _pad = 0.15;

/// Cuts [line] out of [plane], straightened, stretched to full contrast and
/// scaled so that the letters are [cutHeight] high. With [upsideDown] it is
/// turned half round, for spines printed the other way up.
Plane cutOut(Plane plane, PrintLine line, {bool upsideDown = false}) {
  final f = cutHeight / line.h; // cut pixels per picture pixel
  final pad = _pad * line.h;
  final w = math.min(5200, ((line.w + 4 * pad) * f).ceil());
  final h = ((line.h + 2 * pad) * f).ceil();
  final x0 = line.x - 2 * pad, y0 = line.y - pad;
  // Averaged over as many points as pixels fall together.
  final steps = math.max(1, (1 / f).ceil());
  final values = Uint8List(w * h);
  final histogram = List<int>.filled(256, 0);
  final src = plane.bytes;
  final maxX = plane.width - 1, maxY = plane.height - 1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var sum = 0.0;
      for (var j = 0; j < steps; j++) {
        for (var i = 0; i < steps; i++) {
          final px = x0 + (x + (i + 0.5) / steps) / f - 0.5;
          final py =
              y0 + (y + (j + 0.5) / steps) / f - 0.5 + line.slope * (px - line.x);
          final cx = px.clamp(0, maxX).toDouble(), cy = py.clamp(0, maxY).toDouble();
          final ix = cx.floor(), iy = cy.floor();
          final ax = cx - ix, ay = cy - iy;
          final jx = ix < maxX ? ix + 1 : ix, jy = iy < maxY ? iy + 1 : iy;
          final a = src[iy * plane.width + ix], b = src[iy * plane.width + jx];
          final c = src[jy * plane.width + ix], d = src[jy * plane.width + jx];
          sum += (a + (b - a) * ax) * (1 - ay) + (c + (d - c) * ax) * ay;
        }
      }
      final v = (sum / (steps * steps)).round().clamp(0, 255);
      histogram[v]++;
      values[(upsideDown ? h - 1 - y : y) * w + (upsideDown ? w - 1 - x : x)] = v;
    }
  }
  int at(double share) {
    var sum = 0;
    for (var v = 0; v < 256; v++) {
      sum += histogram[v];
      if (sum >= share * w * h) return v;
    }
    return 255;
  }

  final dark = at(0.03), light = at(0.97);
  final range = math.max(20, light - dark);
  final stretched = Uint8List.fromList(
      [for (var v = 0; v < 256; v++) ((v - dark) * 255 / range).round().clamp(0, 255)]);
  for (var i = 0; i < values.length; i++) {
    values[i] = stretched[values[i]];
  }
  return Plane(w, h, values);
}
