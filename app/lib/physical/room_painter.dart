import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals, setEquals;
import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import 'room_measure.dart';
import 'prop_art.dart';
import 'room_prop.dart';

/// How tall the skirting board is, in metres. Shared with the editor, which
/// stands a new bookcase on top of it — a bookcase whose bottom shelf is buried
/// in the skirting is the giveaway that the two were drawn by different people.
const skirtingMetres = 0.09;

/// A decoration the room draws itself, because it goes behind the shelves: its
/// kind, its box in world metres from the bottom-left corner, and its own
/// colour if it has one.
typedef WallPiece = ({
  PropKind kind,
  double x,
  double y,
  double w,
  double h,
  Color? chosen,
});

/// Paints the room behind the placed books: an optional backdrop photo, a faint
/// metre grid, the floor line, and every segment drawn according to its kind
/// (plan 5 #29) — a plank for a shelf, a thin upright for a panel or divider,
/// bare text for a label.
/// [ink], or black or white where [ink] can't be told from [ground].
///
/// The wall and the floor are colours someone picked for the room, and the rest
/// comes from the theme, which knows nothing of them: a dark wall in a light
/// theme has dark names on it. A null [ground] is the theme's own. [least] is
/// the contrast to ask for, 3 being what large text and symbols need.
Color inkOn(Color? ground, Color ink, {double least = 3}) {
  if (ground == null) return ink;
  final back = ground.computeLuminance();
  double contrast(Color color) {
    final front = Color.alphaBlend(color, ground).computeLuminance();
    return (math.max(front, back) + 0.05) / (math.min(front, back) + 0.05);
  }

  if (contrast(ink) >= least) return ink;
  final light = Colors.white.withValues(alpha: 0.87);
  return contrast(light) > contrast(Colors.black87) ? light : Colors.black87;
}

class RoomPainter extends CustomPainter {
  RoomPainter({
    required this.shelves,
    required this._origin,
    this.camera,
    required this.scale,
    required this.line,
    required this.plank,
    required this.label,
    this.draggingIds = const {},
    required this.shelfDelta,
    this.backdrop,
    this.backdropSource,
    this.backdropOpacity = 0.5,
    this.backdropScale,
    this.backdropOffset = Offset.zero,
    this.measureFrom,
    this.measureTo,
    this.measureColor,
    this.wallColor,
    this.floorColor,
    this.surfaces = true,
    this.highlightIds = const {},
    this.outlines = const [],
    this.pieces = const [],
    this.pieceColor,
    this.locale,
  }) : super(
          repaint: camera == null
              ? shelfDelta
              : Listenable.merge([shelfDelta, camera]),
        );

  final List<PhysicalShelf> shelves;

  /// The reader's locale, for the decimal separator of the measure readout.
  final String? locale;

  /// The room photo, already decoded. Null when the room has none.
  final ui.Image? backdrop;

  /// The photo's original size in pixels when [backdrop] is a smaller decode
  /// of it; null when they are the same.
  final Size? backdropSource;
  final double backdropOpacity;

  /// Metres per backdrop pixel, from the two-point calibration. Null means the
  /// photo has never been calibrated — it is still drawn, at one pixel per
  /// centimetre, so it can be *seen* while being lined up rather than being
  /// invisible until the maths is done.
  final double? backdropScale;

  /// Where the photo's top-left sits, in world metres.
  final Offset backdropOffset;

  /// The measure tool's endpoints in world metres, while a measurement is in
  /// progress (plan 5 #29).
  final Offset? measureFrom;
  final Offset? measureTo;
  final Color? measureColor;
  final Offset _origin;

  /// The camera's origin as it moves, when the caller pans by updating this
  /// instead of rebuilding the painter; [origin] is then only the first value.
  final ValueListenable<Offset?>? camera;

  /// The screen offset of world (0, 0).
  Offset get origin => camera?.value ?? _origin;
  final double scale;
  final Color line;
  final Color plank;
  final Color label;

  // ---- the room's own surfaces (next features #10) ------------------------
  //
  // A room drawn as segments on a grid reads as a diagram. Wall, floor,
  // skirting and a contact shadow under each plank are what make it read as a
  // room instead — the cheapest third of the cosmetics work by a distance.
  //
  // Null colours mean "let the theme decide", which is what every room created
  // before this had.
  final Color? wallColor;
  final Color? floorColor;

  /// Whether to draw the floor, skirting and shelf shadows at all. Off returns
  /// the plain grid, for anyone who preferred it.
  final bool surfaces;

  /// Segments to tick individually. Used *only* while picking the parts of a
  /// new group by hand, where the whole question is which parts are in.
  final Set<String> highlightIds;

  /// A box around each **unlocked** bookcase, in world metres.
  ///
  /// Two decisions live in that sentence. One box per bookcase rather than one
  /// per segment, because a bookcase moves as a single object. And the lock
  /// rather than a selection, so the box always answers "this will move if you
  /// drag it" — locked furniture is not going anywhere, and outlining it would
  /// be decoration.
  final List<WorldBox> outlines;

  /// What hangs on the wall and stands on the floor, behind the furniture.
  final List<WallPiece> pieces;

  /// The room's own colour, for the ones that have none. Null falls back to
  /// [plank].
  final Color? pieceColor;

  /// Every segment moving with the drag — a whole bookcase, or the single
  /// shelf that isn't part of one. It used to be a single id, so dragging a
  /// bookcase showed one plank sliding away from the rest and the others only
  /// caught up when the click was released.
  final Set<String> draggingIds;
  // A live drag offset for [draggingIds]; drives repaints without rebuilding
  // the widget while a shelf is dragged.
  final ValueListenable<Offset> shelfDelta;

  Offset _w2s(Offset w) =>
      Offset(origin.dx + w.dx * scale, origin.dy - w.dy * scale);

  @override
  void paint(Canvas canvas, Size size) {
    // The photo goes first, under everything: it is a tracing aid, and anything
    // drawn beneath the grid and the shelves would be hidden by them.
    if (surfaces) _paintWallAndFloor(canvas, size);
    _paintBackdrop(canvas);

    // Faint metre grid.
    final grid = Paint()
      ..color = line.withValues(alpha: 0.25)
      ..strokeWidth = 1;
    final leftWorld = (0 - origin.dx) / scale;
    final rightWorld = (size.width - origin.dx) / scale;
    for (var x = leftWorld.floorToDouble(); x <= rightWorld; x += 1) {
      final sx = origin.dx + x * scale;
      canvas.drawLine(Offset(sx, 0), Offset(sx, size.height), grid);
    }
    final bottomWorld = (origin.dy - size.height) / scale;
    final topWorld = origin.dy / scale;
    for (var y = bottomWorld.floorToDouble(); y <= topWorld; y += 1) {
      final sy = origin.dy - y * scale;
      canvas.drawLine(Offset(0, sy), Offset(size.width, sy), grid);
    }

    // Floor (world y = 0).
    final floor = Paint()
      ..color = line
      ..strokeWidth = 2;
    canvas.drawLine(Offset(0, origin.dy), Offset(size.width, origin.dy), floor);

    if (surfaces) _paintSkirting(canvas, size);
    for (final piece in pieces) {
      paintProp(
        canvas,
        _w2s(Offset(piece.x, piece.y + piece.h)) &
            Size(piece.w * scale, piece.h * scale),
        piece.kind,
        room: pieceColor ?? this.plank,
        chosen: piece.chosen,
      );
    }
    if (surfaces) _paintShelfShadows(canvas);

    // Segments, drawn by kind (the one being dragged is shifted live).
    final label = inkOn(wallColor, this.label);
    final plank = inkOn(wallColor, this.plank, least: 1.5);
    final plankPaint = Paint()..color = plank.withValues(alpha: 0.85);
    final structurePaint = Paint()..color = plank.withValues(alpha: 0.45);
    for (final s in shelves) {
      final d = draggingIds.contains(s.id) ? shelfDelta.value : Offset.zero;
      final p1 = _w2s(Offset(s.x1 + d.dx, s.y1 + d.dy));
      final p2 = _w2s(Offset(s.x2 + d.dx, s.y2 + d.dy));
      final left = math.min(p1.dx, p2.dx);
      final right = math.max(p1.dx, p2.dx);
      final top = math.min(p1.dy, p2.dy);
      final bottom = math.max(p1.dy, p2.dy);
      final kind = ShelfKind.parse(s.kind);

      switch (kind) {
        case ShelfKind.shelf:
          canvas.drawRect(
              Rect.fromLTWH(left, top, right - left, 5), plankPaint);
        case ShelfKind.panel:
        case ShelfKind.divider:
          // Structure reads as an upright: a bookcase side is defined by the
          // *span* between its endpoints, which for these is usually vertical.
          canvas.drawRect(
            Rect.fromLTRB(left, top, math.max(right, left + 3),
                math.max(bottom, top + 3)),
            structurePaint,
          );
        case ShelfKind.marker:
          break; // text only — see below
      }

      if (highlightIds.contains(s.id)) {
        canvas.drawRect(
          Rect.fromLTRB(left - 3, top - 3, math.max(right, left + 3) + 3,
                  math.max(bottom, top + 3) + 3)
              .inflate(1),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = label,
        );
      }

      final name = s.label;
      if (name != null && name.isNotEmpty) {
        final tp = TextPainter(
          text: TextSpan(
            text: name,
            style: TextStyle(
              color: label,
              fontSize: kind == ShelfKind.marker ? 13 : 11,
              fontWeight:
                  kind == ShelfKind.marker ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(left + 2, top + (kind == ShelfKind.marker ? -4 : 7)));
      }
    }

    _paintSelection(canvas);
    _paintMeasure(canvas);
  }

  /// A rounded rectangle around each unlocked bookcase, offset a little so it
  /// reads as a box *containing* the thing rather than as another shelf.
  void _paintSelection(Canvas canvas) {
    if (outlines.isEmpty) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = inkOn(wallColor, label);
    final lifted = unlockedBoxes([
      for (final s in shelves)
        if (draggingIds.contains(s.id)) s,
    ]);
    for (final box in outlines) {
      final d = lifted.contains(box) ? shelfDelta.value : Offset.zero;
      // World box -> screen. World Y is up, so the screen's top-left corner
      // comes from the world's *top*.
      final topLeft = _w2s(Offset(box.left, box.top) + d);
      final bottomRight = _w2s(Offset(box.right, box.bottom) + d);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromPoints(topLeft, bottomRight).inflate(6),
          const Radius.circular(6),
        ),
        paint,
      );
    }
  }

  /// Wall above the floor line, floor below it. Drawn before the backdrop, so a
  /// room with a photo of its actual wall still gets one over the top.
  void _paintWallAndFloor(Canvas canvas, Size size) {
    final wall = wallColor;
    final ground = floorColor;
    if (wall == null && ground == null) return;
    final horizon = origin.dy.clamp(0.0, size.height);
    if (wall != null) {
      canvas.drawRect(
        Rect.fromLTRB(0, 0, size.width, horizon),
        Paint()..color = wall,
      );
    }
    if (ground != null) {
      canvas.drawRect(
        Rect.fromLTRB(0, horizon, size.width, size.height),
        Paint()..color = ground,
      );
    }
  }

  /// The skirting board: a band above the floor line, in metres so it scales
  /// with zoom.
  void _paintSkirting(Canvas canvas, Size size) {
    final skirtingPx = skirtingMetres * scale;
    if (skirtingPx > 2) {
      canvas.drawRect(
        Rect.fromLTRB(0, origin.dy - skirtingPx, size.width, origin.dy),
        Paint()..color = plank.withValues(alpha: 0.16),
      );
      canvas.drawLine(
        Offset(0, origin.dy - skirtingPx),
        Offset(size.width, origin.dy - skirtingPx),
        Paint()
          ..color = line.withValues(alpha: 0.6)
          ..strokeWidth = 1,
      );
    }
  }

  /// A soft contact shadow under every plank, falling on whatever hangs behind
  /// it as well.
  ///
  /// The shadow is drawn by the room rather than baked into anything, so every
  /// shelf sits on the same imagined light. That consistency does more for the
  /// picture than the shadow itself.
  void _paintShelfShadows(Canvas canvas) {
    for (final s in shelves) {
      if (!ShelfKind.parse(s.kind).holdsBooks) continue;
      final d = draggingIds.contains(s.id) ? shelfDelta.value : Offset.zero;
      final p1 = _w2s(Offset(s.x1 + d.dx, s.y1 + d.dy));
      final p2 = _w2s(Offset(s.x2 + d.dx, s.y2 + d.dy));
      final left = math.min(p1.dx, p2.dx);
      final right = math.max(p1.dx, p2.dx);
      final top = math.max(p1.dy, p2.dy);
      // Under the plank, fading down — the contact shadow of a board with a
      // wall behind it.
      final rect = Rect.fromLTRB(left, top, right, top + math.max(3, 0.04 * scale));
      canvas.drawRect(
        rect,
        Paint()
          ..shader = ui.Gradient.linear(
            rect.topLeft,
            rect.bottomLeft,
            [
              const Color(0x33000000),
              const Color(0x00000000),
            ],
          ),
      );
    }
  }

  void _paintBackdrop(Canvas canvas) {
    final image = backdrop;
    if (image == null || backdropOpacity <= 0) return;
    // Uncalibrated: a centimetre per pixel, which is roughly a phone photo of a
    // wall and puts the image on screen at a workable size to line up.
    final metresPerPixel = backdropScale ?? 0.01;
    final topLeft = _w2s(backdropOffset);
    final source = backdropSource ?? Size(image.width + 0.0, image.height + 0.0);
    final width = source.width * metresPerPixel * scale;
    final height = source.height * metresPerPixel * scale;
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(topLeft.dx, topLeft.dy, width, height),
      Paint()..color = Color.fromRGBO(255, 255, 255, backdropOpacity.clamp(0, 1)),
    );
  }

  void _paintMeasure(Canvas canvas) {
    final from = measureFrom;
    final to = measureTo;
    if (from == null || to == null) return;
    final colour = inkOn(wallColor, measureColor ?? plank);
    final a = _w2s(from);
    final b = _w2s(to);
    final paint = Paint()
      ..color = colour
      ..strokeWidth = 2;
    canvas.drawLine(a, b, paint);
    // End caps, so a short measurement is still visibly a measurement.
    for (final point in [a, b]) {
      canvas.drawCircle(point, 4, paint);
    }

    final metres = (to - from).distance;
    final tp = TextPainter(
      text: TextSpan(
        text: formatDistance(metres, locale: locale),
        style: TextStyle(
          color: colour,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final mid = Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
    tp.paint(canvas, mid + const Offset(8, -18));
  }

  @override
  bool shouldRepaint(covariant RoomPainter old) =>
      old.locale != locale ||
      old.wallColor != wallColor ||
      old.floorColor != floorColor ||
      old.line != line ||
      old.plank != plank ||
      old.label != label ||
      old.measureColor != measureColor ||
      old.surfaces != surfaces ||
      !setEquals(old.highlightIds, highlightIds) ||
      !listEquals(old.outlines, outlines) ||
      !listEquals(old.pieces, pieces) ||
      old.pieceColor != pieceColor ||
      old.shelves != shelves ||
      old._origin != _origin ||
      old.camera != camera ||
      old.scale != scale ||
      !setEquals(old.draggingIds, draggingIds) ||
      old.backdrop != backdrop ||
      old.backdropSource != backdropSource ||
      old.backdropOpacity != backdropOpacity ||
      old.backdropScale != backdropScale ||
      old.backdropOffset != backdropOffset ||
      old.measureFrom != measureFrom ||
      old.measureTo != measureTo;
  // shelfDelta drives repaints via `repaint:` (a Listenable), so it's not
  // compared here.
}
