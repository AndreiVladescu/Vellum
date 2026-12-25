/// Long straight edges in a photo of a bookcase: the planks, and the gaps
/// between one spine and the next.
///
/// The print says which books there are; the edges say where one ends, which
/// two lines of print belong to one spine, and which shelf they stand on.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'line_finder.dart' show Plane;

/// An edge running from left to right: its two ends, in pixels of the plane.
typedef LongEdge = ({double x1, double y1, double x2, double y2, double strength});

const _cell = 12;

/// Edges in [plane] that run across it for at least [least] pixels, up to about
/// 15 degrees off level. Turn the plane to find the ones that run down it.
///
/// Brightness is averaged along short stretches first, which fades print
/// and pictures and keeps what is straight.
List<LongEdge> findLongEdges(Plane plane, {required double least}) {
  final w = plane.width, h = plane.height, src = plane.bytes;
  final cells = w ~/ _cell;
  if (cells < 3 || h < 8) return const [];
  // Mean change from one row to the next but one, by stretch.
  final change = [for (var c = 0; c < cells; c++) Float32List(h)];
  for (var y = 1; y < h - 1; y++) {
    for (var c = 0; c < cells; c++) {
      var sum = 0;
      final from = c * _cell;
      for (var x = from; x < from + _cell; x++) {
        sum += src[(y + 1) * w + x] - src[(y - 1) * w + x];
      }
      change[c][y] = sum / _cell;
    }
  }
  bool peak(int c, int y) {
    final v = change[c][y].abs();
    if (v < 5) return false;
    for (var d = 1; d <= 2; d++) {
      if (y - d >= 0 && change[c][y - d].abs() > v) return false;
      if (y + d < h && change[c][y + d].abs() > v) return false;
    }
    return true;
  }

  final used = [for (var c = 0; c < cells; c++) Uint8List(h)];
  final out = <LongEdge>[];
  for (var c = 0; c < cells; c++) {
    for (var y = 1; y < h - 1; y++) {
      if (used[c][y] == 1 || !peak(c, y)) continue;
      final path = <(int, int)>[(c, y)];
      final sign = change[c][y].sign;
      var at = y.toDouble(), lean = 0.0, missed = 0;
      var total = change[c][y].abs();
      for (var n = c + 1; n < cells && missed <= 1; n++) {
        final want = at + lean;
        int? next;
        var most = 0.0;
        final reach = path.length < 4 ? 3 : 2;
        for (var t = (want - reach).ceil(); t <= want + reach; t++) {
          if (t < 1 || t >= h - 1) continue;
          final v = change[n][t] * sign;
          if (v >= 5 && v > most && peak(n, t)) {
            most = v;
            next = t;
          }
        }
        if (next == null) {
          missed++;
          at = want;
          continue;
        }
        missed = 0;
        path.add((n, next));
        total += most;
        at = next.toDouble();
        final back = path[math.max(0, path.length - 7)];
        lean = ((next - back.$2) / (n - back.$1)).clamp(-3.2, 3.2);
      }
      final length = (path.last.$1 - path.first.$1 + 1) * _cell;
      if (length < least) continue;
      for (final (pc, py) in path) {
        for (var d = -1; d <= 1; d++) {
          used[pc][(py + d).clamp(0, h - 1)] = 1;
        }
      }
      // A straight line through it.
      var sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0;
      for (final (pc, py) in path) {
        final x = (pc + 0.5) * _cell;
        sx += x;
        sy += py;
        sxx += x * x;
        sxy += x * py;
      }
      final n = path.length;
      final slope = (n * sxy - sx * sy) / math.max(1e-6, n * sxx - sx * sx);
      final middle = (sy - slope * sx) / n;
      var off = 0.0;
      for (final (pc, py) in path) {
        final d = middle + slope * (pc + 0.5) * _cell - py;
        off += d * d;
      }
      // Chance puts bits of picture end to end; only what is really straight
      // is the side of something.
      if (math.sqrt(off / n) > 0.9 ||
          n * _cell < 0.85 * length ||
          total / n < 9) {
        continue;
      }
      final x1 = path.first.$1 * _cell + 0.0, x2 = (path.last.$1 + 1.0) * _cell;
      out.add((
        x1: x1,
        y1: middle + slope * x1,
        x2: x2,
        y2: middle + slope * x2,
        strength: total / path.length,
      ));
    }
  }
  return out;
}
