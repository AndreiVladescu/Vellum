import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// A page that is one [bar] along the top and [body] under it: the main window,
/// a book's page and the insights.
class PageWithBar extends StatelessWidget {
  const PageWithBar({super.key, required this.bar, required this.body});

  final Widget bar;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final icons = Theme.of(context).brightness == Brightness.dark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    // Without an app bar nobody else tells a phone to draw its clock and
    // battery dark or light, or to leave out the grey strip that older
    // Androids put behind them.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: icons.copyWith(statusBarColor: Colors.transparent),
      child: Column(
        children: [
          bar,
          Expanded(
            // The bar has kept clear of the status bar already.
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: body,
            ),
          ),
        ],
      ),
    );
  }
}

/// The slim bar along the top that holds a page's actions, so the rest of the
/// page is all content.
///
/// [children] start on the left and scroll sideways if they don't fit;
/// [trailing] stays put on the right, for the action that must never scroll
/// out of reach.
class PageBar extends StatelessWidget {
  const PageBar({
    super.key,
    required this.children,
    this.trailing = const [],
  });

  final List<Widget> children;
  final List<Widget> trailing;

  static const height = 56.0;

  @override
  Widget build(BuildContext context) => PageBarSurface(
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: children),
              ),
            ),
            ...trailing,
          ],
        ),
      );
}

/// The bar's background, hairline and system inset, for a bar whose content is
/// not a plain row of actions.
class PageBarSurface extends StatelessWidget {
  const PageBarSurface({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      shape: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      child: SafeArea(
        bottom: false,
        // A minimum, not a fixed height: it has to grow with the text scale.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: PageBar.height),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// One action on a [PageBar]: an icon and a word, or with [compact] the icon
/// alone and the word as its tooltip.
class BarAction extends StatelessWidget {
  const BarAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.tooltip,
    this.selected = false,
    this.compact = false,
    this.opensMenu = false,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  /// What the control does, when [label] is its current value ("By title").
  final String? tooltip;

  /// The current choice, or a filter that is on.
  final bool selected;
  final bool compact;

  /// Shows a small chevron.
  final bool opensMenu;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = destructive
        ? scheme.error
        : selected
            ? scheme.onSecondaryContainer
            : scheme.onSurface;
    final style = TextButton.styleFrom(
      foregroundColor: foreground,
      iconColor: foreground,
      backgroundColor: selected ? scheme.secondaryContainer : null,
      padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 10),
      minimumSize: Size(compact ? 44 : 0, 40),
    );
    final button = Semantics(
      selected: selected,
      child: compact
          ? TextButton(
              onPressed: onPressed,
              style: style,
              child: Icon(icon, size: 22, semanticLabel: tooltip ?? label),
            )
          : TextButton(
              onPressed: onPressed,
              style: style,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 20),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (opensMenu)
                    Icon(Icons.expand_more,
                        size: 18, color: scheme.onSurfaceVariant),
                ],
              ),
            ),
    );
    final message = tooltip ?? (compact ? label : null);
    return message == null ? button : Tooltip(message: message, child: button);
  }
}

/// The hairline between two groups of actions.
class BarSeparator extends StatelessWidget {
  const BarSeparator({super.key});

  @override
  Widget build(BuildContext context) => Container(
        width: 1,
        height: 24,
        margin: const EdgeInsets.symmetric(horizontal: 8),
        color: Theme.of(context).colorScheme.outlineVariant,
      );
}
