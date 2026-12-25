/// Bookcases as a *generator*, not a container (next features #11).
///
/// **The decision this encodes.** A bookcase is not a new kind of object here.
/// It is a template that emits the shelf and panel segments it is made of, and
/// then gets out of the way. Making it a first-class row with child shelves
/// would be conceptually tidier and is a trap: it invalidates everything that
/// reasons about a flat list of segments — fill, tidy, stocktake, the printed
/// labels, the accessible room summary, the published room document, the
/// console's renderer — and it immediately raises "what happens when I drag one
/// shelf out of a bookcase", which has no good answer.
///
/// So the substrate is untouched, and the payoff is the same one the bulk book
/// add delivered a layer up: **a room built in four gestures instead of forty.**
library;

import 'dart:math' as math;

import '../data/database.dart';
import 'room_measure.dart';

/// A segment a template wants written, in world metres.
typedef TemplateSegment = ({
  double x1,
  double y1,
  double x2,
  double y2,
  String? label,
  ShelfKind kind,
});

/// A style of bookcase, with the dimensions that make it that style.
///
/// Sizes are the real ones, because the room is drawn to scale and a bookcase
/// that is nearly right looks worse than one that is obviously stylised.
enum BookcaseStyle {
  billy(
    'Billy-style unit',
    width: 0.80,
    height: 2.02,
    shelves: 6,
    hasSides: true,
  ),
  tall(
    'Tall bookcase',
    width: 0.90,
    height: 2.30,
    shelves: 7,
    hasSides: true,
  ),
  low(
    'Low bookcase',
    width: 0.80,
    height: 1.06,
    shelves: 3,
    hasSides: true,
  ),
  cube(
    'Cube shelving',
    width: 1.47,
    height: 1.47,
    shelves: 4,
    hasSides: true,
  ),
  /// Planks on brackets: no sides, so books can run off either end.
  floating(
    'Floating shelves',
    width: 1.20,
    height: 1.20,
    shelves: 3,
    hasSides: false,
  );

  const BookcaseStyle(
    this.label, {
    required this.width,
    required this.height,
    required this.shelves,
    required this.hasSides,
  });

  final String label;

  /// Defaults, in metres — every one of them is editable before it is written.
  final double width;
  final double height;
  final int shelves;

  /// Whether the unit has uprights at its ends. They are barriers, so books
  /// stop at them rather than sliding off (the machinery dividers use).
  final bool hasSides;
}

/// The segments a bookcase of this shape is made of, with its bottom-left
/// corner at ([x], [y]).
///
/// Shelves are spaced evenly from the floor of the unit up, and the *top* of
/// the case is not a shelf — a bookcase with six shelves has six surfaces you
/// can put books on, which is what someone counting shelves in a shop means.
List<TemplateSegment> bookcaseSegments({
  required BookcaseStyle style,
  required double x,
  required double y,
  double? width,
  double? height,
  int? shelves,
  String? label,
}) {
  final w = width ?? style.width;
  final h = height ?? style.height;
  // At least one shelf, or the template produces a box with nothing in it.
  final count = math.max(1, shelves ?? style.shelves);

  final segments = <TemplateSegment>[];

  // Evenly spaced, the lowest at the base. The gap is what's left over after
  // the top shelf, so the tallest books go on the top shelf — which is where
  // they go in a real bookcase, for the same reason.
  final spacing = h / count;
  for (var i = 0; i < count; i++) {
    segments.add((
      x1: x,
      y1: y + i * spacing,
      x2: x + w,
      y2: y + i * spacing,
      // Only the whole unit is named; naming every shelf "Billy 1..6" is noise
      // on the drawing and in the printed labels.
      label: i == 0 ? label : null,
      kind: ShelfKind.shelf,
    ));
  }

  if (style.hasSides) {
    for (final sideX in [x, x + w]) {
      segments.add((
        x1: sideX,
        y1: y,
        x2: sideX,
        y2: y + h,
        label: null,
        kind: ShelfKind.panel,
      ));
    }
  }

  return segments;
}

/// The numbers a bookcase in the room would have been made from, for opening
/// its dialog on what is there.
class BookcaseShape {
  const BookcaseShape._({
    required this.left,
    required this.bottom,
    required this.width,
    required this.height,
    required this.shelves,
    required this.hasSides,
    this.label,
  });

  factory BookcaseShape.of(List<PhysicalShelf> parts) {
    final planks = _planksOf(parts);
    final bottom = parts.map((s) => math.min(s.y1, s.y2)).reduce(math.min);
    final top = parts.map((s) => math.max(s.y1, s.y2)).reduce(math.max);
    final hasSides = parts.any((s) => ShelfKind.parse(s.kind) == ShelfKind.panel);
    final left = parts.map((s) => math.min(s.x1, s.x2)).reduce(math.min);
    final right = parts.map((s) => math.max(s.x1, s.x2)).reduce(math.max);
    return BookcaseShape._(
      left: left,
      bottom: bottom,
      width: _millimetres(right - left),
      // Without sides nothing marks the top, and what is there ends at the
      // highest plank: one gap short of the height it was made with.
      height: _millimetres(hasSides || top - bottom < 0.01
          ? math.max(top - bottom, 0.3)
          : (top - bottom) * planks.length / math.max(1, planks.length - 1)),
      shelves: planks.length,
      hasSides: hasSides,
      label: _namedPart(parts)?.label,
    );
  }

  final double left;
  final double bottom;
  final double width;
  final double height;
  final int shelves;
  final bool hasSides;
  final String? label;

  /// 1.1 - 0.3 is 0.8000000000000002, which nobody typed.
  static double _millimetres(double metres) => (metres * 1000).round() / 1000;
}

/// The shelves of a bookcase, from the bottom up.
List<PhysicalShelf> _planksOf(List<PhysicalShelf> parts) => [
      for (final s in parts)
        if (ShelfKind.parse(s.kind).holdsBooks) s,
    ]..sort((a, b) => a.y1.compareTo(b.y1));

/// The part that carries the bookcase's name: its lowest named shelf.
PhysicalShelf? _namedPart(List<PhysicalShelf> parts) => [
      ..._planksOf(parts),
      ...parts,
    ].where((s) => s.label?.trim().isNotEmpty ?? false).firstOrNull;

/// What becomes of the segments of a bookcase given new numbers: the ones that
/// stay, by id, the ones to add, and the ids to delete.
typedef BookcasePlan = ({
  Map<String, TemplateSegment> kept,
  List<TemplateSegment> added,
  List<String> removed,
});

/// Gives the bookcase made of [parts] another size, in place: its bottom-left
/// corner stays where it is.
///
/// With as many shelves as before it is stretched, so shelves someone spaced
/// unevenly stay that way. Otherwise the shelves are spaced anew, and the
/// lowest ones keep who they were. Dividers and labels are stretched with it.
BookcasePlan reshapeBookcase(
  List<PhysicalShelf> parts, {
  required BookcaseStyle style,
  required double width,
  required double height,
  required int shelves,
  String? label,
}) {
  final now = BookcaseShape.of(parts);
  final byX = width / now.width;
  final byY = height / now.height;
  TemplateSegment stretched(PhysicalShelf s) => (
        x1: byX == 1 ? s.x1 : now.left + (s.x1 - now.left) * byX,
        y1: byY == 1 ? s.y1 : now.bottom + (s.y1 - now.bottom) * byY,
        x2: byX == 1 ? s.x2 : now.left + (s.x2 - now.left) * byX,
        y2: byY == 1 ? s.y2 : now.bottom + (s.y2 - now.bottom) * byY,
        label: s.label,
        kind: ShelfKind.parse(s.kind),
      );

  final kept = {for (final s in parts) s.id: stretched(s)};
  final added = <TemplateSegment>[];
  final removed = <String>[];
  final fresh = bookcaseSegments(
    style: style,
    x: now.left,
    y: now.bottom,
    width: width,
    height: height,
    shelves: shelves,
  );
  void replace(List<PhysicalShelf> old, List<TemplateSegment> segments) {
    for (var i = 0; i < math.max(old.length, segments.length); i++) {
      if (i >= segments.length) {
        removed.add(old[i].id);
        kept.remove(old[i].id);
      } else if (i >= old.length) {
        added.add(segments[i]);
      } else {
        final s = segments[i];
        kept[old[i].id] = (
          x1: s.x1,
          y1: s.y1,
          x2: s.x2,
          y2: s.y2,
          label: old[i].label,
          kind: s.kind,
        );
      }
    }
  }

  if (shelves != now.shelves) {
    replace(_planksOf(parts), [
      for (final s in fresh)
        if (s.kind.holdsBooks) s,
    ]);
  }
  if (style.hasSides != now.hasSides) {
    replace([
      for (final s in parts)
        if (ShelfKind.parse(s.kind) == ShelfKind.panel) s,
    ], [
      for (final s in fresh)
        if (s.kind == ShelfKind.panel) s,
    ]);
  }

  // The name is on the part that had it, or on the lowest shelf.
  final named = _namedPart(parts)?.id;
  final on = kept.containsKey(named) ? named : _planksOf(parts).firstOrNull?.id;
  final part = kept[on];
  if (on != null && part != null) {
    kept[on] = (
      x1: part.x1,
      y1: part.y1,
      x2: part.x2,
      y2: part.y2,
      label: label,
      kind: part.kind,
    );
  }
  return (kept: kept, added: added, removed: removed);
}
