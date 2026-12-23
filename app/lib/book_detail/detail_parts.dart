import 'package:material_ui/material_ui.dart';

/// A section's name on the book page, with the one action that belongs to it
/// ("Attach file", "Add copy") right beside it.
class SectionHeading extends StatelessWidget {
  const SectionHeading(this.title, {super.key, this.action});

  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // The height of a button even without one, so headings in neighbouring
    // columns stand on the same line.
    return Container(
      constraints: const BoxConstraints(minHeight: 48),
      alignment: AlignmentDirectional.centerStart,
      // A Wrap, not a Row: with long words or large text the button drops to
      // its own line instead of overflowing.
      child: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          if (action != null)
            // The theme's button, only with less padding at the sides, so that
            // name and action share a line in a narrow column.
            TextButtonTheme(
              data: TextButtonThemeData(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ).merge(theme.textButtonTheme.style),
              ),
              child: action!,
            ),
        ],
      ),
    );
  }
}

/// Labels on the left, their values on the right, hairlines between.
class FactRows extends StatelessWidget {
  const FactRows(this.rows, {super.key});

  /// (label, value), in the order shown.
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme.bodyMedium;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, (label, value)) in rows.indexed) ...[
          if (i > 0) const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            // An OverflowBar is a row that turns into a column when its
            // children don't fit, so a long publisher goes under its label.
            child: OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              spacing: 12,
              children: [
                Text(
                  label,
                  style: text?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                Text(value, style: text?.copyWith(fontWeight: FontWeight.w500)),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// The same facts lying down, label over value, for a window with no room for
/// a column of them beside the title.
class FactStrip extends StatelessWidget {
  const FactStrip(this.rows, {super.key});

  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: 28,
      runSpacing: 8,
      children: [
        for (final (label, value) in rows)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              Text(
                value,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w500),
              ),
            ],
          ),
      ],
    );
  }
}
