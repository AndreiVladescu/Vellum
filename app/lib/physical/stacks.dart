/// Books lying on books: which one is on which.
///
/// Pure, like `settle.dart`. Moving, tidying and measuring a shelf all have to
/// treat a stack as one thing, and "its bottom is at the plank" is not enough
/// to tell: the second of two thin books lies a centimetre up, within what
/// counts as standing on the shelf.
library;

import 'dart:math' as math;

import 'make_room.dart' show StandingBook;

/// How far two books beside each other may run into one another, in metres.
/// Packing lets half a millimetre through, as shelves are measured by hand;
/// that much is not lying on top.
const stackOverlap = 0.0006;

/// For every book in [books] that lies on another, the id of the one under it:
/// the nearest one down, and of several the one it covers most.
Map<String, String> lyingOn(Iterable<StandingBook> books, {double tol = 0.02}) {
  final byLeft = [...books]..sort((a, b) => a.x.compareTo(b.x));
  final under = <String, String>{};
  for (final b in byLeft) {
    double? nearest;
    var most = 0.0;
    for (final s in byLeft) {
      if (s.x >= b.x + b.w) break;
      if (s.y > b.y - 0.001) continue; // beside it, or above; or itself
      final gap = (s.y + s.h - b.y).abs();
      final shared = math.min(s.x + s.w, b.x + b.w) - math.max(s.x, b.x);
      if (gap > tol || shared <= stackOverlap) continue;
      final nearer = nearest == null || gap < nearest - 0.0005;
      if (nearer || (gap < nearest + 0.0005 && shared > most)) {
        nearest = gap;
        most = shared;
        under[b.id] = s.id;
      }
    }
  }
  return under;
}

/// [bases] and everything lying on them, directly or further up.
Set<String> withStacks(Iterable<String> bases, Map<String, String> lyingOn) {
  final above = <String, List<String>>{};
  lyingOn.forEach((id, under) => (above[under] ??= []).add(id));
  final all = <String>{};
  final open = [...bases];
  while (open.isNotEmpty) {
    final id = open.removeLast();
    if (all.add(id)) open.addAll(above[id] ?? const []);
  }
  return all;
}
