import 'package:material_ui/material_ui.dart';

/// Digits of one width, so figures line up under each other.
const tabularFigures = [FontFeature.tabularFigures()];

/// The quiet second line of the page: captions, hints and footnotes.
TextStyle mutedStyle(ThemeData theme) => theme.textTheme.bodyMedium!.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: tabularFigures,
    );

/// A section's title, marked as a heading for screen readers.
class SectionHeading extends StatelessWidget {
  const SectionHeading(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) => Semantics(
        header: true,
        child: Text(
          title,
          style: Theme.of(context)
              .textTheme
              .titleMedium
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
      );
}

/// A titled part of the page. No card: the hairlines between bands do the
/// separating.
class InsightsSection extends StatelessWidget {
  const InsightsSection({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeading(title),
          if (subtitle != null)
            Text(subtitle!, style: mutedStyle(Theme.of(context))),
          const SizedBox(height: 12),
          child,
        ],
      );
}

typedef Figure = ({String label, String value, String? sub});

/// The totals: [columns] figures to a row, split by hairlines.
class FigureGrid extends StatelessWidget {
  const FigureGrid({super.key, required this.figures, required this.columns});

  final List<Figure> figures;
  final int columns;

  @override
  Widget build(BuildContext context) => Column(
        children: [
          for (var start = 0; start < figures.length; start += columns) ...[
            if (start > 0) const Divider(height: 1),
            // Gives the row the height of its tallest figure, so the rules
            // between them all reach the same length.
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < columns; i++)
                    Expanded(
                      child: start + i < figures.length
                          ? _cell(context, figures[start + i], i)
                          : const SizedBox(),
                    ),
                ],
              ),
            ),
          ],
        ],
      );

  Widget _cell(BuildContext context, Figure figure, int column) {
    final theme = Theme.of(context);
    final muted = mutedStyle(theme);
    return Container(
      decoration: column == 0
          ? null
          : BoxDecoration(
              border: BorderDirectional(
                start: BorderSide(color: theme.colorScheme.outlineVariant),
              ),
            ),
      padding: EdgeInsetsDirectional.fromSTEB(column == 0 ? 0 : 16, 14,
          column == columns - 1 ? 0 : 12, 12),
      // One announcement per figure: "159h 43m, Time reading".
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // A long duration at a large text size shrinks instead of
            // breaking in two.
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                figure.value,
                // Also keeps the row's measured height to one line.
                softWrap: false,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontSize: 27,
                  fontWeight: FontWeight.w600,
                  fontFeatures: tabularFigures,
                ),
              ),
            ),
            Text(figure.label, style: muted),
            if (figure.sub != null)
              Text(figure.sub!,
                  style: muted.copyWith(
                      fontSize: theme.textTheme.bodySmall?.fontSize)),
          ],
        ),
      ),
    );
  }
}

/// One row of a simple magnitude table: a label, a same-hue bar scaled to the
/// largest row, and the value. A table first, a chart only by accident.
class BarListRow extends StatelessWidget {
  const BarListRow({
    super.key,
    required this.label,
    required this.value,
    required this.fraction,
  });

  final String label;
  final String value;
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final style =
        theme.textTheme.bodyMedium?.copyWith(fontFeatures: tabularFigures);
    final bar = LinearProgressIndicator(
      value: fraction.clamp(0.0, 1.0),
      minHeight: 8,
      borderRadius: BorderRadius.circular(2),
      backgroundColor: Colors.transparent,
      color: theme.colorScheme.primary,
    );
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        // LayoutBuilder: the choice depends on the column's width, not the
        // window's.
        child: LayoutBuilder(builder: (context, constraints) {
          // Too narrow for three across: the bar goes under the words.
          if (constraints.maxWidth / scale < 260) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(label, style: style)),
                    const SizedBox(width: 8),
                    Text(value, style: style),
                  ],
                ),
                const SizedBox(height: 4),
                bar,
              ],
            );
          }
          return Row(
            children: [
              SizedBox(
                width: constraints.maxWidth * 0.34,
                child: Text(label, style: style),
              ),
              const SizedBox(width: 10),
              Expanded(child: bar),
              const SizedBox(width: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 56),
                child: Text(value, textAlign: TextAlign.end, style: style),
              ),
            ],
          );
        }),
      ),
    );
  }
}
