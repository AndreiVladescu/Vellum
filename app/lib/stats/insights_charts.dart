import 'dart:math' as math;

import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';

/// The gap between gridlines: the smallest round number that needs no more
/// than three of them to reach [max].
int axisStep(int max, {bool minutes = false}) {
  // Minutes read better in halves and quarters of an hour than in fifties.
  final steps = minutes
      ? const [1, 2, 5, 10, 15, 20, 30, 60, 120, 180, 300, 600]
      : const [1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000];
  var scale = 1;
  while (true) {
    for (final step in steps) {
      if (step * scale * 3 >= max) return step * scale;
    }
    scale *= 10;
  }
}

/// One bar per day, with a few gridlines and a date under every week or so.
///
/// One series in one hue, so there is no legend: the heading says what is
/// plotted.
class DayBarsPainter extends CustomPainter {
  DayBarsPainter({
    required this.series,
    required this.color,
    required this.grid,
    required this.labelStyle,
    required this.textScaler,
    required this.locale,
    required this.formatValue,
    this.minutes = false,
  });

  final List<({DateTime day, int value})> series;
  final Color color;
  final Color grid;
  final TextStyle labelStyle;

  /// Painted text ignores the system text size unless told about it.
  final TextScaler textScaler;
  final String locale;
  final String Function(int value) formatValue;
  final bool minutes;

  TextPainter _text(String text) => TextPainter(
        text: TextSpan(text: text, style: labelStyle),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    if (series.isEmpty) return;
    var max = 0;
    for (final point in series) {
      max = math.max(max, point.value);
    }
    final step = axisStep(max, minutes: minutes);
    final top = math.max(1, (max / step).ceil()) * step;
    // No history at all gets a baseline only: a scale would be made up.
    final ticks = [
      for (var v = 0; v <= (max == 0 ? 0 : top); v += step)
        (value: v, text: _text(formatValue(v))),
    ];
    final labelHeight = ticks.first.text.height;
    final gutter = ticks.fold(0.0, (w, t) => math.max(w, t.text.width)) + 10;
    final plot = Rect.fromLTRB(
      0,
      labelHeight / 2,
      math.max(0, size.width - gutter),
      math.max(labelHeight, size.height - labelHeight - 8),
    );

    final line = Paint()..color = grid;
    for (final tick in ticks) {
      final y = plot.bottom - plot.height * tick.value / top;
      canvas.drawRect(Rect.fromLTWH(0, y, plot.width, 1), line);
      tick.text.paint(
          canvas, Offset(plot.right + 10, y - tick.text.height / 2));
    }

    final cell = plot.width / series.length;
    // A long history has more days than pixels: bars stay at least 1 wide.
    final barWidth = (cell * 0.73).clamp(1.0, 40.0);
    final bar = Paint()..color = color;
    for (var i = 0; i < series.length; i++) {
      final value = series[i].value;
      if (value == 0) continue;
      final height = math.max(2.0, plot.height * value / top);
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(i * cell + (cell - barWidth) / 2,
              plot.bottom - height, barWidth, height),
          topLeft: const Radius.circular(2),
          topRight: const Radius.circular(2),
        ),
        bar,
      );
    }

    _paintDates(canvas, size, plot, cell);
  }

  /// Dates counted back from the last day, so today is always labelled.
  void _paintDates(Canvas canvas, Size size, Rect plot, double cell) {
    final span = series.last.day.difference(series.first.day).inDays;
    final format =
        span > 365 ? DateFormat.yMMM(locale) : DateFormat.MMMd(locale);
    final room = _text(format.format(series.last.day)).width + 16;
    var stride = math.max(1, (room / math.max(cell, 0.01)).ceil());
    // Whole weeks once there are enough days for them.
    if (series.length > 14) stride = (math.max(stride, 7) + 6) ~/ 7 * 7;
    for (var i = series.length - 1; i >= 0; i -= stride) {
      final text = _text(format.format(series[i].day));
      final x = (i * cell + cell / 2 - text.width / 2)
          .clamp(0.0, math.max(0.0, size.width - text.width))
          .toDouble();
      text.paint(canvas, Offset(x, plot.bottom + 8));
    }
  }

  @override
  bool shouldRepaint(DayBarsPainter old) =>
      old.series != series ||
      old.color != color ||
      old.grid != grid ||
      old.labelStyle != labelStyle ||
      old.textScaler != textScaler ||
      old.locale != locale;
}

/// Minutes read by hour of day, as 24 columns — one sequential hue, tallest at
/// the hours you actually reach for a book. Rounded at the top like every
/// other bar in the app, square at the baseline, with hour labels at the
/// quarters rather than one per bar, which nobody could read at that width.
class HourBarsPainter extends CustomPainter {
  HourBarsPainter({
    required this.minutesByHour,
    required this.color,
    required this.empty,
    required this.labelStyle,
    required this.textScaler,
    required this.quarterNames,
  });

  final List<int> minutesByHour;
  final Color color;
  final Color empty;
  final TextStyle labelStyle;
  final TextScaler textScaler;

  /// Labels for hours 0, 6, 12 and 18, already localised.
  final List<String> quarterNames;

  static const _quarters = [0, 6, 12, 18];

  @override
  void paint(Canvas canvas, Size size) {
    final labels = [
      for (final name in quarterNames)
        TextPainter(
          text: TextSpan(text: name, style: labelStyle),
          textDirection: TextDirection.ltr,
          textScaler: textScaler,
        )..layout(),
    ];
    final labelHeight = labels.first.height + 4;
    final chartHeight = size.height - labelHeight;
    if (chartHeight <= 0 || minutesByHour.isEmpty) return;
    final max = minutesByHour.reduce(math.max);
    final cell = size.width / minutesByHour.length;
    final gap = (cell * 0.2).clamp(1.0, 6.0);
    final barWidth = (cell - gap).clamp(1.0, 24.0);
    for (var hour = 0; hour < minutesByHour.length; hour++) {
      final value = minutesByHour[hour];
      final intensity = max == 0 ? 0.0 : (value / max).clamp(0.0, 1.0);
      // A sliver even at the lowest nonzero value, so an hour that saw one
      // short sitting is still visible next to the hours that saw none.
      final barHeight = value == 0
          ? 2.0
          : (chartHeight * 0.12) + chartHeight * 0.88 * intensity;
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(hour * cell + gap / 2, chartHeight - barHeight,
              barWidth, barHeight),
          topLeft: const Radius.circular(3),
          topRight: const Radius.circular(3),
        ),
        Paint()..color = value == 0 ? empty : color,
      );
    }
    for (var i = 0; i < _quarters.length; i++) {
      final centre = _quarters[i] * cell + cell / 2;
      // Clamped so the first and last labels don't run past the chart's own
      // edges — a label that overflows its box is worse than one nudged in.
      final x = (centre - labels[i].width / 2)
          .clamp(0.0, math.max(0.0, size.width - labels[i].width))
          .toDouble();
      labels[i].paint(canvas, Offset(x, chartHeight + 4));
    }
  }

  @override
  bool shouldRepaint(HourBarsPainter old) =>
      old.minutesByHour != minutesByHour ||
      old.color != color ||
      old.textScaler != textScaler;
}
