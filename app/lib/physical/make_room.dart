/// Making room for a book that has just been given another size.
///
/// Pure, like `settle.dart` and `bulk_place.dart`: which neighbours step aside,
/// and by how much, is arithmetic that deserves tests of its own.
library;

import 'dart:math' as math;

import 'bulk_place.dart' show Occupied;
import 'stacks.dart';

/// A book as it stands: bottom-left corner and size, in metres.
typedef StandingBook = ({String id, double x, double y, double w, double h});

/// Where the books in [books] go when [id] becomes [width] × [height], or null
/// when there is no room for that. Only the ones that have to move are
/// returned, and nothing moves when nothing is in the way.
///
/// Neighbours are pushed right, no further than needed; if that would take the
/// last one off the end, the row backs up to the left. They stay in order and
/// between [left] and [right], and never cross anything in [fixed] (a divider,
/// an ornament). What is stacked on a book goes with it.
///
/// [books] are the ones on the same shelf, stacks included. A book that is
/// itself on a stack has no row to push, so it either fits or it doesn't.
Map<String, ({double x, double y})>? makeRoomFor(
  String id, {
  required double width,
  required double height,
  required List<StandingBook> books,
  required double surface,
  required double left,
  required double right,
  List<Occupied> fixed = const [],
  double epsilon = 0.0005,
}) {
  const tol = 0.02;
  final book = books.firstWhere((b) => b.id == id);
  final lying = lyingOn(books);
  bool onShelf(StandingBook b) =>
      (b.y - surface).abs() <= tol && !lying.containsKey(b.id);
  final x = {for (final b in books) b.id: b.x};
  final y = {for (final b in books) b.id: b.y};
  double wide(StandingBook b) => b.id == id ? width : b.w;
  double tall(StandingBook b) => b.id == id ? height : b.h;

  if (width > book.w + epsilon) {
    // The stretch the book stands in, between whatever can't move.
    final middle = book.x + book.w / 2;
    var from = left;
    var to = right;
    for (final o in fixed) {
      if ((o.start + o.end) / 2 <= middle) {
        from = math.max(from, o.end);
      } else {
        to = math.min(to, o.start);
      }
    }
    if (!onShelf(book)) {
      if (book.x + width > to + epsilon) return null;
    } else {
      final row = [
        for (final b in books)
          if (onShelf(b) &&
              b.x + b.w / 2 > from &&
              b.x + b.w / 2 < to)
            b,
      ]..sort((a, b) {
          final byX = a.x.compareTo(b.x);
          return byX != 0 ? byX : a.id.compareTo(b.id);
        });
      final at = row.indexWhere((b) => b.id == id);
      if (at < 0) return null;
      var end = book.x + width;
      for (final b in row.skip(at + 1)) {
        if (b.x >= end - epsilon) {
          end = double.negativeInfinity; // the push stops here
          break;
        }
        x[b.id] = end;
        end += b.w;
      }
      if (end > to + epsilon) {
        var limit = to;
        for (final b in row.reversed) {
          if (x[b.id]! + wide(b) <= limit + epsilon) break;
          limit -= wide(b);
          if (limit < from - epsilon) return null;
          x[b.id] = limit;
        }
      }
    }
  }

  // Stacks, from the bottom up: each book follows the one it lies on most.
  final upward = [...books]..sort((a, b) => a.y.compareTo(b.y));
  for (final b in upward) {
    if (onShelf(b)) continue;
    StandingBook? under;
    var most = 0.0;
    double? top;
    for (final s in upward) {
      if (s.id == b.id || (s.y + s.h - b.y).abs() > tol) continue;
      final shared = math.min(s.x + s.w, b.x + b.w) - math.max(s.x, b.x);
      if (shared <= epsilon) continue;
      final newTop = y[s.id]! + tall(s);
      if (top == null || newTop > top) top = newTop;
      if (shared > most) {
        most = shared;
        under = s;
      }
    }
    if (under == null || top == null) continue;
    x[b.id] = b.x + x[under.id]! - under.x;
    // One that comes down is left to gravity, which knows what else is there.
    if (top > b.y + epsilon) y[b.id] = top;
  }

  // Books that ran into each other before are not this change's doing.
  bool cross(double x1, double y1, double w1, double h1, double x2, double y2,
          double w2, double h2) =>
      math.min(x1 + w1, x2 + w2) - math.max(x1, x2) > 2 * epsilon &&
      math.min(y1 + h1, y2 + h2) - math.max(y1, y2) > tol;
  for (var i = 0; i < books.length; i++) {
    for (var j = i + 1; j < books.length; j++) {
      final a = books[i];
      final b = books[j];
      if (cross(x[a.id]!, y[a.id]!, wide(a), tall(a), x[b.id]!, y[b.id]!,
              wide(b), tall(b)) &&
          !cross(a.x, a.y, a.w, a.h, b.x, b.y, b.w, b.h)) {
        return null;
      }
    }
  }

  return {
    for (final b in books)
      if ((x[b.id]! - b.x).abs() > epsilon || (y[b.id]! - b.y).abs() > epsilon)
        b.id: (x: x[b.id]!, y: y[b.id]!),
  };
}
