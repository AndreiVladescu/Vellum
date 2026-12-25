import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'room_prop.dart';

/// Paints one decoration inside the box it was given.
///
/// The box is its real footprint; a kind with an `overhang` also draws below
/// it, which nothing here clips.
class PropArt extends StatelessWidget {
  const PropArt({
    super.key,
    required this.kind,
    required this.color,
    this.chosen,
  });

  final PropKind kind;

  /// The room's own colour, used for all of it unless [chosen] is set.
  final Color color;

  /// The colour picked for this one, if any.
  final Color? chosen;

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _PropPainter(kind, color, chosen),
        size: Size.infinite,
      );
}

class _PropPainter extends CustomPainter {
  _PropPainter(this.kind, this.color, this.chosen);

  final PropKind kind;
  final Color color;
  final Color? chosen;

  @override
  void paint(Canvas canvas, Size size) =>
      paintProp(canvas, Offset.zero & size, kind, room: color, chosen: chosen);

  @override
  bool shouldRepaint(covariant _PropPainter old) =>
      old.kind != kind || old.color != color || old.chosen != chosen;
}

/// Draws [kind] in [box], which may be any size: the shapes below are written
/// in centimetres at the kind's own size and scaled to fit.
void paintProp(
  Canvas canvas,
  Rect box,
  PropKind kind, {
  required Color room,
  Color? chosen,
}) {
  if (box.isEmpty) return;
  final sx = box.width / (kind.width * 100);
  final sy = box.height / (kind.height * 100);
  canvas.save();
  canvas.translate(box.left, box.top);
  canvas.scale(sx, sy);
  _draw(_Pen(canvas, math.min(sx, sy)), _Tones(room, chosen), kind);
  canvas.restore();
}

/// The colours one decoration is drawn in.
///
/// Matching the room, all of them come from the one colour, so a shelf of
/// ornaments reads as one scene instead of a collection of stickers. Once a
/// colour is picked it goes on the made part (the pot, the frame, the cover)
/// and the rest gets its natural one: green leaves, a yellow flame.
class _Tones {
  _Tones(Color room, Color? chosen)
      : base = chosen ?? room,
        _own = chosen != null;

  final Color base;
  final bool _own;

  Color _dark(double t) => Color.lerp(base, Colors.black, t)!;
  Color _pale(double t) => Color.lerp(base, Colors.white, t)!;
  Color _natural(int argb, double tint, Color otherwise) =>
      _own ? Color.lerp(Color(argb), base, tint)! : otherwise;

  /// Parts that are behind, inside, or turned from the light.
  late final shade = _dark(0.22);
  late final deep = _dark(0.50);
  late final light = _pale(0.28);
  late final pale = _pale(0.62);

  late final paper = _natural(0xFFF1E7D2, 0.10, pale);
  late final flame = _natural(0xFFE79A34, 0, base);
  late final glow = _natural(0xFFFFE7A6, 0, pale);
  late final leaf = _natural(0xFF6E8F57, 0.08, base);
  late final leafDark = _natural(0xFF50703F, 0.08, shade);
  late final leafLight = _natural(0xFF8FAD74, 0.08, light);

  /// A pot has to stand apart from its leaves when both share one colour.
  late final pot = _own ? base : deep;
  late final potLight = _own ? light : _dark(0.34);
}

/// A canvas in centimetres, Y down, with the few shapes everything is made of.
class _Pen {
  _Pen(this.canvas, this._pxPerCm);

  final Canvas canvas;
  final double _pxPerCm;

  void fill(Path path, Color c) => canvas.drawPath(path, Paint()..color = c);

  /// A stroke [w] thick, but never too thin to see.
  void stroke(Path path, double w, Color c) => canvas.drawPath(
        path,
        Paint()
          ..color = c
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = math.max(w, 0.9 / _pxPerCm),
      );

  void line(double x1, double y1, double x2, double y2, double w, Color c) =>
      stroke(
        Path()
          ..moveTo(x1, y1)
          ..lineTo(x2, y2),
        w,
        c,
      );

  void rect(double x, double y, double w, double h, Color c, [double r = 0]) =>
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
        Paint()..color = c,
      );

  void oval(double cx, double cy, double rx, double ry, Color c) =>
      canvas.drawOval(
        Rect.fromCenter(center: Offset(cx, cy), width: rx * 2, height: ry * 2),
        Paint()..color = c,
      );

  /// A straight-sided shape through [points]: x, y, x, y…
  void poly(List<double> points, Color c) => fill(
        Path()
          ..addPolygon([
            for (var i = 0; i < points.length; i += 2)
              Offset(points[i], points[i + 1]),
          ], true),
        c,
      );

  /// Runs [draw] with everything outside [shape] cut off.
  void inside(Path shape, void Function() draw) {
    canvas.save();
    canvas.clipPath(shape);
    draw();
    canvas.restore();
  }

  /// The unlit edge of a ball, down its lower right side.
  void crescent(double cx, double cy, double r) => fill(
        Path.combine(
          PathOperation.difference,
          Path()..addOval(Rect.fromCircle(center: Offset(cx, cy), radius: r)),
          Path()
            ..addOval(Rect.fromCircle(
                center: Offset(cx - r * 0.22, cy - r * 0.18), radius: r)),
        ),
        const Color(0x26000000),
      );

  /// What a thing standing on the floor leaves under itself.
  void groundShadow(double cx, double y, double rx) =>
      oval(cx, y, rx, 1.6, const Color(0x2E000000));

  /// A leaf from its stalk (x1, y1) to its tip (x2, y2), [w] across at the
  /// widest, arching to one side by [bend], with a midrib in [rib].
  void leaf(double x1, double y1, double x2, double y2, double w, Color c,
      {double bend = 0, Color? rib}) {
    final dx = x2 - x1, dy = y2 - y1;
    final length = math.sqrt(dx * dx + dy * dy);
    if (length == 0) return;
    final nx = -dy / length, ny = dx / length;
    // A little past the stalk end, so a leaf is fullest near its base.
    final mx = x1 + dx * 0.42, my = y1 + dy * 0.42;
    fill(
      Path()
        ..moveTo(x1, y1)
        ..quadraticBezierTo(
            mx + nx * (bend + w), my + ny * (bend + w), x2, y2)
        ..quadraticBezierTo(
            mx + nx * (bend - w), my + ny * (bend - w), x1, y1),
      c,
    );
    if (rib != null) {
      stroke(
        Path()
          ..moveTo(x1, y1)
          ..quadraticBezierTo(mx + nx * bend, my + ny * bend,
              x1 + dx * 0.86, y1 + dy * 0.86),
        w * 0.07,
        rib,
      );
    }
  }

  /// A hanging stem with leaves of [size] down both sides of it.
  void vine(Path stem, double size, _Tones t) {
    stroke(stem, size * 0.12, t.leafDark);
    for (final metric in stem.computeMetrics()) {
      var side = 1.0;
      var i = 0;
      for (var d = size * 0.6; d < metric.length; d += size * 0.62) {
        final at = metric.getTangentForOffset(d)!;
        final along = at.vector, p = at.position;
        // Out to the side, and down: leaves hang.
        final tip = p +
            Offset(-along.dy * side, along.dx * side) * size * 0.75 +
            Offset(0, size * 0.55);
        leaf(p.dx, p.dy, tip.dx, tip.dy, size * 0.62,
            i % 3 == 2 ? t.leafLight : t.leaf);
        side = -side;
        i++;
      }
      final end = metric.getTangentForOffset(metric.length)!.position;
      leaf(end.dx, end.dy, end.dx, end.dy + size, size * 0.6, t.leaf);
    }
  }

  /// Twelve ticks and two hands, at ten past ten: the time a clock is drawn at
  /// because the hands frame the face instead of cutting it.
  void clockFace(double cx, double cy, double r, _Tones t) {
    oval(cx, cy, r, r, t.paper);
    for (var i = 0; i < 12; i++) {
      final a = i * math.pi / 6;
      final inner = i % 3 == 0 ? 0.74 : 0.84;
      line(cx + math.sin(a) * r * inner, cy - math.cos(a) * r * inner,
          cx + math.sin(a) * r * 0.92, cy - math.cos(a) * r * 0.92,
          r * (i % 3 == 0 ? 0.08 : 0.045), t.deep);
    }
    line(cx, cy, cx - r * 0.42, cy - r * 0.28, r * 0.10, t.deep);
    line(cx, cy, cx + r * 0.52, cy - r * 0.40, r * 0.075, t.deep);
    oval(cx, cy, r * 0.09, r * 0.09, t.deep);
  }
}

void _draw(_Pen p, _Tones t, PropKind kind) {
  switch (kind) {
    case PropKind.statuette:
      p.rect(0.6, 16.4, 6.8, 1.6, t.deep, 0.2);
      p.rect(1.5, 13.2, 5.0, 3.3, t.shade);
      p.rect(1.0, 12.4, 6.0, 0.9, t.deep, 0.2);
      p.fill(
        Path()
          ..moveTo(0.9, 12.4)
          ..cubicTo(0.9, 10.2, 2.0, 9.5, 3.1, 9.0)
          ..lineTo(3.1, 6.6)
          ..lineTo(4.9, 6.6)
          ..lineTo(4.9, 9.0)
          ..cubicTo(6.0, 9.5, 7.1, 10.2, 7.1, 12.4)
          ..close(),
        t.base,
      );
      // Under the chin, and the fold of the robe.
      p.poly([3.1, 7.4, 4.9, 7.0, 4.9, 8.9], t.shade);
      p.stroke(
        Path()
          ..moveTo(2.4, 9.6)
          ..quadraticBezierTo(4.2, 11.6, 6.6, 11.4),
        0.3,
        t.shade,
      );
      p.oval(4.0, 4.5, 2.0, 2.8, t.base);
      p.fill(
        Path()
          ..moveTo(1.8, 5.4)
          ..cubicTo(1.0, 0.4, 7.0, 0.4, 6.2, 5.4)
          ..cubicTo(5.9, 3.9, 5.2, 3.2, 4.0, 3.2)
          ..cubicTo(2.8, 3.2, 2.1, 3.9, 1.8, 5.4)
          ..close(),
        t.deep,
      );
      p.oval(4.0, 0.9, 1.0, 0.8, t.deep);
      p.line(4.0, 4.3, 3.8, 5.3, 0.25, t.shade);

    case PropKind.plant:
      const x = 8.0, y = 15.8;
      p.leaf(x, y, 1.8, 5.8, 3.6, t.leafDark, bend: -1.2);
      p.leaf(x, y, 14.3, 5.4, 3.6, t.leafDark, bend: 1.2);
      p.leaf(x, y, 0.3, 11.6, 3.0, t.leaf, bend: -1.8, rib: t.leafDark);
      p.leaf(x, y, 15.7, 11.4, 3.0, t.leaf, bend: 1.8, rib: t.leafDark);
      p.leaf(x, y, 4.9, 1.6, 3.8, t.leaf, bend: -0.6, rib: t.leafDark);
      p.leaf(x, y, 11.6, 2.0, 3.8, t.leaf, bend: 0.6, rib: t.leafDark);
      p.leaf(x, y, 8.2, 0.2, 3.9, t.leafLight, rib: t.leaf);
      p.poly([4.7, 17.0, 11.3, 17.0, 10.4, 24.0, 5.6, 24.0], t.pot);
      p.rect(4.1, 15.2, 7.8, 2.0, t.potLight, 0.3);

    case PropKind.vase:
      final body = Path()
        ..moveTo(3.7, 22)
        ..cubicTo(-0.2, 17.0, -0.2, 9.4, 4.3, 6.4)
        ..cubicTo(4.9, 5.2, 4.6, 3.2, 3.4, 1.1)
        ..lineTo(7.6, 1.1)
        ..cubicTo(6.4, 3.2, 6.1, 5.2, 6.7, 6.4)
        ..cubicTo(11.2, 9.4, 11.2, 17.0, 7.3, 22)
        ..close();
      p.fill(body, t.base);
      p.inside(body, () {
        p.rect(0, 10.6, 11, 3.4, t.shade);
        p.rect(0, 9.8, 11, 0.45, t.pale);
        p.rect(0, 14.4, 11, 0.45, t.pale);
        for (var x = 0.4; x < 11; x += 1.7) {
          p.poly([x, 13.6, x + 0.85, 11.0, x + 1.7, 13.6], t.light);
        }
        p.rect(8.2, 0, 3, 22, const Color(0x1F000000));
      });
      p.oval(5.5, 1.1, 2.1, 0.75, t.deep);

    case PropKind.clock:
      p.line(3.4, 10.8, 2.3, 12.5, 0.9, t.deep);
      p.line(9.6, 10.8, 10.7, 12.5, 0.9, t.deep);
      p.rect(5.6, 0, 1.8, 1.4, t.deep, 0.4);
      p.oval(6.5, 6.7, 6.0, 6.0, t.base);
      p.crescent(6.5, 6.7, 6.0);
      p.clockFace(6.5, 6.7, 4.7, t);

    case PropKind.boxes:
      p.rect(0.5, 7.0, 18.0, 7.0, t.base, 0.2);
      p.rect(0, 5.4, 19.0, 2.6, t.shade, 0.3);
      p.rect(6.6, 9.4, 5.8, 2.8, t.paper, 0.2);
      p.line(7.6, 10.8, 11.4, 10.8, 0.3, t.deep);
      p.rect(5.1, 1.4, 15.8, 4.0, t.light);
      p.rect(4.6, 0, 16.8, 2.2, t.base, 0.3);
      p.rect(11.9, 0, 2.0, 5.4, t.deep);

    case PropKind.bookend:
      // An L: the upright books lean on, and the foot that slides under them.
      p.rect(0, 14.3, 5.0, 0.7, t.shade, 0.2);
      p.rect(0, 0, 2.0, 15.0, t.base, 0.6);
      p.rect(0.3, 0.6, 0.45, 13.6, t.light, 0.2);

    case PropKind.photoFrame:
      p.rect(0, 0, 13, 18, t.base, 0.4);
      p.rect(1.2, 1.2, 10.6, 15.6, t.deep);
      p.rect(1.6, 1.6, 9.8, 14.8, t.paper);
      final photo = Path()..addRect(const Rect.fromLTWH(3.0, 3.2, 7.0, 11.6));
      p.fill(photo, t.light);
      p.inside(photo, () {
        p.oval(6.5, 15.2, 3.4, 4.0, t.deep);
        p.rect(5.8, 9.2, 1.4, 2.6, t.shade);
        p.oval(6.5, 7.6, 2.3, 2.7, t.deep);
        p.oval(6.5, 8.2, 1.6, 2.0, t.shade);
      });

    case PropKind.candle:
      p.canvas.drawCircle(
        const Offset(8.5, 14.8),
        1.1,
        Paint()
          ..color = t.shade
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.6,
      );
      p.rect(3.0, 6.0, 2.8, 8.6, t.light, 0.3);
      p.rect(3.0, 6.4, 0.8, 8.2, t.pale, 0.3);
      // Wax that ran down and set.
      p.rect(4.9, 6.2, 0.9, 3.2, t.pale, 0.45);
      p.line(4.4, 6.0, 4.4, 5.0, 0.25, t.deep);
      p.fill(_drop(4.4, 0.6, 1.35, 4.9), t.flame);
      p.fill(_drop(4.4, 2.3, 0.7, 3.0), t.glow);
      p.rect(2.5, 13.2, 3.8, 1.5, t.shade, 0.2);
      p.fill(
        Path()
          ..moveTo(0.3, 14.4)
          ..lineTo(8.5, 14.4)
          ..cubicTo(8.2, 16.4, 7.0, 17, 5.8, 17)
          ..lineTo(3.0, 17)
          ..cubicTo(1.8, 17, 0.6, 16.4, 0.3, 14.4)
          ..close(),
        t.base,
      );

    case PropKind.tableLamp:
      p.rect(9.3, 13, 1.4, 5.2, t.deep);
      p.fill(
        Path()
          ..moveTo(8.4, 17.4)
          ..cubicTo(2.4, 19.4, 2.8, 28.2, 7.2, 31.4)
          ..lineTo(12.8, 31.4)
          ..cubicTo(17.2, 28.2, 17.6, 19.4, 11.6, 17.4)
          ..close(),
        t.base,
      );
      p.stroke(
        Path()
          ..moveTo(6.6, 20.4)
          ..quadraticBezierTo(4.6, 24.0, 6.6, 27.6),
        0.7,
        t.light,
      );
      p.rect(6.0, 31.2, 8.0, 1.8, t.deep, 0.4);
      _lampShade(p, t, top: 5.4, bottom: 0.2, width: 20, height: 13.8);

    case PropKind.globe:
      p.fill(
        Path()
          ..moveTo(3.4, 28)
          ..cubicTo(3.6, 25.0, 8.6, 25.4, 9.0, 20.2)
          ..lineTo(11.0, 20.2)
          ..cubicTo(11.4, 25.4, 16.4, 25.0, 16.6, 28)
          ..close(),
        t.deep,
      );
      final ball = Path()
        ..addOval(Rect.fromCircle(center: const Offset(10, 10.6), radius: 8.2));
      // The meridian it turns in, tilted like the real axis.
      p.canvas.drawArc(
        Rect.fromCircle(center: const Offset(10, 10.6), radius: 9.5),
        -0.37 * math.pi,
        math.pi,
        false,
        Paint()
          ..color = t.shade
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 0.9,
      );
      p.line(13.9, 1.9, 6.1, 19.3, 0.6, t.shade);
      p.fill(ball, t.light);
      p.inside(ball, () {
        p.fill(
          Path()
            ..moveTo(2.4, 6.2)
            ..cubicTo(4.2, 3.4, 7.6, 2.4, 8.6, 4.2)
            ..cubicTo(9.0, 5.8, 6.4, 6.4, 6.2, 8.0)
            ..cubicTo(6.8, 9.0, 8.8, 10.0, 8.4, 12.2)
            ..cubicTo(8.0, 14.4, 6.8, 16.6, 6.0, 16.6)
            ..cubicTo(5.0, 15.0, 5.6, 12.8, 4.6, 11.2)
            ..cubicTo(3.4, 9.8, 1.8, 9.0, 2.4, 6.2)
            ..close(),
          t.shade,
        );
        p.fill(
          Path()
            ..moveTo(12.2, 4.8)
            ..cubicTo(14.4, 3.4, 17.0, 5.0, 19.0, 7.4)
            ..lineTo(19.0, 9.4)
            ..cubicTo(17.4, 9.4, 16.8, 10.4, 16.6, 12.0)
            ..cubicTo(16.2, 14.0, 15.2, 15.6, 14.4, 15.4)
            ..cubicTo(13.2, 14.8, 13.8, 12.4, 12.8, 11.2)
            ..cubicTo(11.2, 10.8, 10.4, 9.2, 11.2, 7.6)
            ..cubicTo(11.6, 6.4, 11.4, 5.4, 12.2, 4.8)
            ..close(),
          t.shade,
        );
      });
      p.crescent(10, 10.6, 8.2);

    case PropKind.sleepingCat:
      p.fill(
        Path()
          ..moveTo(6, 16)
          ..cubicTo(3.6, 9.0, 9.0, 2.4, 18.0, 1.8)
          ..cubicTo(27.4, 1.4, 33.6, 7.0, 33.6, 12.4)
          ..cubicTo(33.6, 14.8, 32.4, 16, 30.4, 16)
          ..close(),
        t.base,
      );
      for (final (x1, y1, x2, y2) in const [
        (14.6, 2.4, 15.6, 6.0),
        (18.6, 1.9, 19.2, 5.6),
        (22.6, 2.2, 22.8, 5.6),
      ]) {
        p.line(x1, y1, x2, y2, 1.1, t.shade);
      }
      p.stroke(
        Path()
          ..moveTo(21.0, 13.0)
          ..cubicTo(20.4, 8.8, 25.0, 6.8, 28.6, 9.0),
        0.5,
        t.shade,
      );
      p.stroke(
        Path()
          ..moveTo(32.2, 11.6)
          ..cubicTo(32.4, 15.2, 26.0, 14.6, 15.4, 14.6),
        2.6,
        t.shade,
      );
      // The head lies on its paws, over the body.
      p.oval(9.0, 11.0, 6.0, 4.9, t.shade);
      p.poly([3.2, 9.4, 2.8, 3.8, 7.0, 6.6], t.base);
      p.poly([9.2, 6.4, 13.0, 3.4, 13.0, 9.0], t.base);
      p.poly([4.0, 8.0, 3.7, 5.2, 5.8, 6.8], t.deep);
      p.poly([10.4, 6.7, 12.3, 5.0, 12.2, 8.0], t.deep);
      p.oval(8.1, 10.9, 5.6, 4.7, t.base);
      p.oval(8.6, 15.0, 4.4, 1.0, t.light);
      for (final x in const [5.6, 10.6]) {
        p.stroke(
          Path()
            ..moveTo(x - 1.1, 10.6)
            ..quadraticBezierTo(x, 11.9, x + 1.1, 10.6),
          0.45,
          t.deep,
        );
      }
      p.poly([7.5, 12.2, 8.7, 12.2, 8.1, 12.9], t.deep);

    case PropKind.mug:
      p.stroke(
        Path()
          ..moveTo(8.4, 2.6)
          ..cubicTo(12.4, 1.8, 12.4, 8.0, 8.4, 7.4),
        1.1,
        t.shade,
      );
      final cup = Path()
        ..moveTo(0.4, 0.7)
        ..lineTo(9.0, 0.7)
        ..lineTo(8.7, 8.6)
        ..quadraticBezierTo(8.6, 10, 7.2, 10)
        ..lineTo(2.2, 10)
        ..quadraticBezierTo(0.8, 10, 0.7, 8.6)
        ..close();
      p.fill(cup, t.base);
      p.inside(cup, () {
        p.rect(0, 3.6, 9.4, 0.5, t.pale);
        p.rect(0, 4.7, 9.4, 1.5, t.light);
        p.rect(0, 6.8, 9.4, 0.5, t.pale);
        p.rect(7.0, 0, 3, 10, const Color(0x1F000000));
      });
      p.oval(4.7, 0.75, 4.3, 0.7, t.deep);

    case PropKind.trailingPlant:
      p.vine(
        Path()
          ..moveTo(9.0, 8.0)
          ..cubicTo(2.4, 3.6, 2.8, 12.0, 3.4, 19.0)
          ..cubicTo(3.8, 24.0, 2.6, 27.0, 3.4, 30.0),
        2.9,
        t,
      );
      p.vine(
        Path()
          ..moveTo(15.0, 8.0)
          ..cubicTo(21.6, 3.8, 21.0, 11.0, 20.4, 16.0)
          ..cubicTo(20.0, 19.0, 21.0, 21.0, 20.6, 23.0),
        2.9,
        t,
      );
      p.leaf(12, 9, 6.2, 1.6, 3.2, t.leafDark, bend: -0.8);
      p.leaf(12, 9, 17.6, 1.4, 3.2, t.leafDark, bend: 0.8);
      p.leaf(12, 9, 9.6, 0.3, 3.4, t.leaf, rib: t.leafDark);
      p.leaf(12, 9, 14.4, 0.8, 3.4, t.leaf, rib: t.leafDark);
      p.poly([6.6, 9.4, 17.4, 9.4, 16.0, 17.0, 8.0, 17.0], t.pot);
      p.rect(6.0, 7.8, 12.0, 2.0, t.potLight, 0.4);
      // One over the front of the pot, so the stems belong to it.
      p.vine(
        Path()
          ..moveTo(12.6, 8.4)
          ..cubicTo(13.6, 10.0, 14.0, 13.0, 13.4, 16.4)
          ..cubicTo(13.2, 18.4, 14.0, 20.0, 13.6, 21.0),
        2.5,
        t,
      );

    case PropKind.hourglass:
      final glass = Path()
        ..moveTo(2.0, 1.4)
        ..lineTo(7.0, 1.4)
        ..cubicTo(7.4, 5.4, 5.1, 7.2, 4.9, 8.5)
        ..cubicTo(5.1, 9.8, 7.4, 11.6, 7.0, 15.6)
        ..lineTo(2.0, 15.6)
        ..cubicTo(1.6, 11.6, 3.9, 9.8, 4.1, 8.5)
        ..cubicTo(3.9, 7.2, 1.6, 5.4, 2.0, 1.4)
        ..close();
      p.fill(glass, t.pale);
      p.inside(glass, () {
        p.rect(0, 4.8, 9, 3.7, t.shade);
        p.fill(
          Path()
            ..moveTo(1.4, 15.6)
            ..quadraticBezierTo(3.6, 11.8, 4.5, 11.4)
            ..quadraticBezierTo(5.4, 11.8, 7.6, 15.6)
            ..close(),
          t.shade,
        );
        p.line(4.5, 8.4, 4.5, 11.8, 0.3, t.shade);
      });
      p.stroke(glass, 0.25, t.base);
      p.rect(0.9, 1.4, 0.8, 14.2, t.deep);
      p.rect(7.3, 1.4, 0.8, 14.2, t.deep);
      p.rect(0.1, 0, 8.8, 1.7, t.base, 0.5);
      p.rect(0.1, 15.3, 8.8, 1.7, t.base, 0.5);

    case PropKind.radio:
      p.stroke(
        Path()
          ..moveTo(5.0, 5.0)
          ..quadraticBezierTo(5.2, 0.9, 8.0, 0.9)
          ..lineTo(19.0, 0.9)
          ..quadraticBezierTo(21.8, 0.9, 22.0, 5.0),
        1.3,
        t.deep,
      );
      p.rect(3.0, 17.0, 3.4, 2.0, t.deep, 0.4);
      p.rect(20.6, 17.0, 3.4, 2.0, t.deep, 0.4);
      p.rect(0, 4.2, 27.0, 13.8, t.base, 2.8);
      p.rect(1.8, 6.0, 13.0, 10.2, t.deep, 1.4);
      for (var y = 7.4; y < 15.4; y += 1.7) {
        p.rect(3.0, y, 10.6, 0.8, t.light, 0.4);
      }
      p.oval(20.4, 9.4, 3.5, 3.5, t.deep);
      p.oval(20.4, 9.4, 2.9, 2.9, t.paper);
      p.line(20.4, 9.4, 22.0, 7.5, 0.4, t.deep);
      p.oval(20.4, 9.4, 0.5, 0.5, t.deep);
      p.oval(18.4, 15.0, 1.2, 1.2, t.deep);
      p.oval(22.6, 15.0, 1.2, 1.2, t.deep);

    case PropKind.camera:
      p.poly([4.2, 1.8, 5.0, 0, 9.0, 0, 9.8, 1.8], t.shade);
      p.rect(5.9, 0.5, 2.2, 0.9, t.paper, 0.2);
      p.rect(11.0, 0.6, 1.8, 1.4, t.deep, 0.3);
      final body = Path()
        ..addRRect(RRect.fromRectAndRadius(
            const Rect.fromLTWH(0, 1.6, 14, 8.4), const Radius.circular(1.1)));
      p.fill(body, t.light);
      p.inside(body, () => p.rect(0, 3.7, 14, 4.9, t.base));
      p.rect(1.2, 2.2, 2.2, 1.0, t.paper, 0.2);
      p.oval(7.0, 6.1, 3.5, 3.5, t.deep);
      p.oval(7.0, 6.1, 2.8, 2.8, t.pale);
      p.oval(7.0, 6.1, 2.2, 2.2, t.deep);
      p.oval(7.0, 6.1, 1.3, 1.3, t.shade);
      p.oval(6.1, 5.2, 0.6, 0.6, t.pale);

    case PropKind.framedPicture:
      p.rect(0.8, 1.2, 50, 40, const Color(0x22000000), 0.5);
      p.rect(0, 0, 50, 40, t.base, 0.4);
      p.rect(2.4, 2.4, 45.2, 35.2, t.deep);
      p.rect(3.0, 3.0, 44.0, 34.0, t.paper);
      final view = Path()..addRect(const Rect.fromLTWH(8, 8, 34, 24));
      p.fill(view, t.light);
      p.inside(view, () {
        p.oval(33.0, 14.6, 3.4, 3.4, t.glow);
        p.fill(
          Path()
            ..moveTo(6, 27)
            ..lineTo(16.0, 14.0)
            ..lineTo(22.6, 21.4)
            ..lineTo(27.0, 17.6)
            ..lineTo(44, 30)
            ..lineTo(44, 34)
            ..lineTo(6, 34)
            ..close(),
          t.shade,
        );
        p.fill(
          Path()
            ..moveTo(6, 27.0)
            ..cubicTo(14, 23.4, 22, 25.0, 28, 28.0)
            ..cubicTo(33, 30.4, 38, 27.4, 44, 26.0)
            ..lineTo(44, 34)
            ..lineTo(6, 34)
            ..close(),
          t.deep,
        );
      });

    case PropKind.wallClock:
      p.oval(15.6, 16.0, 14.8, 14.8, const Color(0x22000000));
      p.oval(15, 15, 15, 15, t.base);
      p.crescent(15, 15, 15);
      p.oval(15, 15, 12.6, 12.6, t.deep);
      p.clockFace(15, 15, 12.0, t);

    case PropKind.bunting:
      double sag(double x) => 1.0 + 12.0 * 4 * (x / 120) * (1 - x / 120);
      final string = Path()..moveTo(0, sag(0));
      for (var x = 4.0; x <= 120; x += 4) {
        string.lineTo(x, sag(x));
      }
      const flags = 7;
      for (var i = 0; i < flags; i++) {
        final l = (i + 0.08) * 120 / flags, r = (i + 0.92) * 120 / flags;
        final m = (l + r) / 2;
        final c = [t.base, t.light, t.shade][i % 3];
        p.poly([l, sag(l), m, sag(m), r, sag(r), m, sag(m) + 15.0], c);
        p.oval(m, sag(m) + 5.0, 1.6, 1.6, [t.pale, t.shade, t.light][i % 3]);
      }
      p.stroke(string, 0.7, t.deep);
      p.oval(0.8, 1.2, 1.1, 1.1, t.deep);
      p.oval(119.2, 1.2, 1.1, 1.1, t.deep);

    case PropKind.hangingPlant:
      p.oval(19, 1.2, 1.2, 1.2, t.deep);
      p.line(19, 1.4, 8.8, 31, 0.6, t.shade);
      p.line(19, 1.4, 29.2, 31, 0.6, t.shade);
      for (final (tx, ty, w, dark) in const [
        (7.0, 21.0, 6.0, true),
        (31.0, 20.4, 6.0, true),
        (13.0, 14.6, 6.4, false),
        (25.0, 14.0, 6.4, false),
        (19.2, 11.6, 6.4, true),
      ]) {
        p.leaf(19, 32, tx, ty, w, dark ? t.leafDark : t.leaf,
            bend: (tx - 19) * 0.14, rib: dark ? null : t.leafDark);
      }
      p.vine(
        Path()
          ..moveTo(12.0, 31.0)
          ..cubicTo(3.0, 26.0, 4.6, 42.0, 5.6, 52.0)
          ..cubicTo(6.2, 60.0, 4.0, 64.0, 5.2, 69.0),
        5.4,
        t,
      );
      p.vine(
        Path()
          ..moveTo(26.0, 31.0)
          ..cubicTo(35.0, 26.0, 33.4, 40.0, 32.6, 48.0)
          ..cubicTo(32.0, 53.0, 33.6, 55.0, 33.0, 58.0),
        5.4,
        t,
      );
      p.fill(
        Path()
          ..moveTo(8.6, 33)
          ..lineTo(29.4, 33)
          ..cubicTo(29.4, 42, 25.0, 48.0, 19, 48.0)
          ..cubicTo(13.0, 48.0, 8.6, 42, 8.6, 33)
          ..close(),
        t.pot,
      );
      p.rect(7.8, 31.0, 22.4, 3.2, t.potLight, 0.8);
      p.vine(
        Path()
          ..moveTo(21.0, 31.6)
          ..cubicTo(23.4, 36.0, 23.0, 44.0, 21.6, 50.0)
          ..cubicTo(20.8, 55.0, 22.0, 60.0, 21.0, 63.0),
        4.8,
        t,
      );

    case PropKind.floorPlant:
      p.groundShadow(32.5, 115, 17);
      const x = 32.5, y = 84.0;
      // Stalk, then where the leaf starts, its tip, its width, its layer.
      for (final (sx, sy, tx, ty, w, layer) in const [
        (23.0, 46.0, 5.0, 17.0, 14.0, 0),
        (43.0, 45.0, 60.0, 14.0, 14.0, 0),
        (31.0, 36.0, 25.0, 1.0, 14.0, 0),
        (22.0, 63.0, 0.6, 46.0, 13.0, 1),
        (43.0, 62.0, 64.4, 47.0, 13.0, 1),
        (37.5, 42.0, 43.0, 6.0, 14.0, 1),
        (30.0, 55.0, 19.0, 24.0, 15.0, 1),
        (35.0, 58.0, 49.0, 30.0, 14.0, 2),
        (27.0, 74.0, 6.0, 72.0, 11.0, 2),
        (39.0, 73.0, 59.0, 73.0, 11.0, 1),
      ]) {
        final bend = (tx - sx) * 0.12;
        p.stroke(
          Path()
            ..moveTo(x, y)
            ..quadraticBezierTo(x + (sx - x) * 0.3, sy + (y - sy) * 0.3, sx, sy),
          1.1,
          t.leafDark,
        );
        p.leaf(sx, sy, tx, ty, w, [t.leafDark, t.leaf, t.leafLight][layer],
            bend: bend, rib: layer == 0 ? t.leaf : t.leafDark);
      }
      p.poly([18.0, 84, 47.0, 84, 43.6, 115, 21.4, 115], t.pot);
      p.poly([39.4, 84, 47.0, 84, 43.6, 115, 37.6, 115],
          const Color(0x1F000000));
      p.rect(16.6, 80.4, 31.8, 6.0, t.potLight, 1.2);

    case PropKind.floorLamp:
      p.groundShadow(21, 155, 15);
      p.rect(20.1, 28, 1.8, 124, t.deep);
      p.fill(
        Path()
          ..moveTo(7.6, 155)
          ..quadraticBezierTo(8.0, 150.4, 21, 150.0)
          ..quadraticBezierTo(34.0, 150.4, 34.4, 155)
          ..close(),
        t.shade,
      );
      p.line(29.0, 30, 29.0, 39.0, 0.4, t.deep);
      p.oval(29.0, 40.0, 1.0, 1.0, t.deep);
      _lampShade(p, t, top: 9, bottom: 0.4, width: 42, height: 31);

    case PropKind.armchair:
      p.groundShadow(42, 90, 40);
      p.poly([7.0, 78, 13.0, 78, 10.6, 90, 7.8, 90], t.deep);
      p.poly([77.0, 78, 71.0, 78, 73.4, 90, 76.2, 90], t.deep);
      p.rect(12.0, 0, 60.0, 70.0, t.base, 15);
      for (final x in const [30.0, 42.0, 54.0]) {
        p.line(x, 6.0, x, 44.0, 0.7, t.shade);
      }
      for (final (x, y) in const [
        (30.0, 14.0), (42.0, 14.0), (54.0, 14.0), //
        (30.0, 28.0), (42.0, 28.0), (54.0, 28.0),
      ]) {
        p.oval(x, y, 1.3, 1.3, t.deep);
      }
      p.rect(12.0, 56.0, 60.0, 24.0, t.shade, 2);
      p.rect(14.0, 44.0, 56.0, 17.0, t.light, 6);
      // A cushion left on the seat.
      p.canvas.save();
      p.canvas.translate(28, 38);
      p.canvas.rotate(-0.16);
      p.rect(-10.5, -10.0, 21.0, 20.0, t.paper, 4);
      p.rect(-10.3, -2.4, 20.6, 1.4, t.shade);
      p.rect(-10.3, 1.0, 20.6, 1.4, t.shade);
      p.canvas.restore();
      for (final x in const [0.0, 67.0]) {
        p.rect(x, 33.0, 17.0, 47.0, t.base, 8);
        p.rect(x + 3.4, 47.0, 10.2, 30.0, t.shade, 4);
        p.oval(x + 8.5, 41.0, 4.6, 4.6, t.shade);
        p.oval(x + 8.5, 41.0, 2.0, 2.0, t.base);
      }

    case PropKind.stepStool:
      p.groundShadow(23, 62, 21);
      // The back legs, then the front ones, then the treads.
      p.poly([11.0, 4, 13.6, 4, 11.6, 60, 9.0, 60], t.deep);
      p.poly([35.0, 4, 32.4, 4, 34.4, 60, 37.0, 60], t.deep);
      p.poly([6.6, 3, 10.4, 3, 4.6, 62, 0.4, 62], t.base);
      p.poly([39.4, 3, 35.6, 3, 41.4, 62, 45.6, 62], t.base);
      for (final (x, y) in const [(4.6, 0.0), (3.6, 20.0), (1.8, 40.0)]) {
        p.rect(x + 2, y + 2.6, 42 - x * 2, 3.6, t.shade);
        p.rect(x, y, 46 - x * 2, 3.4, t.light, 0.8);
      }
  }
}

/// A flame: a drop standing on its round end, [h] tall from [top].
Path _drop(double cx, double top, double r, double h) => Path()
  ..moveTo(cx, top)
  ..cubicTo(cx + r * 0.5, top + h * 0.35, cx + r, top + h * 0.5, cx + r,
      top + h * 0.72)
  ..cubicTo(cx + r, top + h * 1.09, cx - r, top + h * 1.09, cx - r,
      top + h * 0.72)
  ..cubicTo(cx - r, top + h * 0.5, cx - r * 0.5, top + h * 0.35, cx, top)
  ..close();

/// A fabric shade [width] across, its sides coming in by [top] at the top and
/// [bottom] at the bottom.
void _lampShade(
  _Pen p,
  _Tones t, {
  required double top,
  required double bottom,
  required double width,
  required double height,
}) {
  final shade = Path()
    ..moveTo(top, 0)
    ..lineTo(width - top, 0)
    ..lineTo(width - bottom, height)
    ..lineTo(bottom, height)
    ..close();
  // Brightest low in the middle, where the bulb is.
  p.canvas.drawPath(
    shade,
    Paint()
      ..shader = RadialGradient(
        center: const Alignment(0, 0.35),
        radius: 0.75,
        colors: [t.glow, t.light],
        stops: const [0.15, 1],
      ).createShader(Rect.fromLTWH(0, 0, width, height)),
  );
  p.inside(shade, () {
    p.rect(0, 0, width, height * 0.07, t.base);
    p.rect(0, height * 0.93, width, height * 0.07, t.base);
  });
}
