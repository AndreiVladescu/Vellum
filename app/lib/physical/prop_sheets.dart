import 'package:material_ui/material_ui.dart';

import '../l10n/gen/app_localizations.dart';
import '../l10n/labels.dart';
import 'room_measure.dart';
import 'room_prop.dart';

String _sizeText(L10n l10n, double width, double height) =>
    '${formatDistance(width, locale: l10n.localeName)} × '
    '${formatDistance(height, locale: l10n.localeName)}';

/// Asks which decoration to add, from a grid of drawings grouped by where they
/// go. Null when the sheet is closed without picking one.
Future<PropKind?> showPropPicker(BuildContext context) =>
    showModalBottomSheet<PropKind>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const PropPicker(),
    );

class PropPicker extends StatelessWidget {
  const PropPicker({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final text = MediaQuery.textScalerOf(context);
    // The drawing gives way a little where a name or a size needs two lines.
    final cellHeight = 100 + text.scale(17) * 2;
    return ConstrainedBox(
      constraints:
          BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      child: CustomScrollView(
        shrinkWrap: true,
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text(l10n.roomPropSheetTitle,
                  style: theme.textTheme.titleMedium),
            ),
          ),
          for (final place in PropPlace.values) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                child: Semantics(
                  header: true,
                  child: Text(
                    place.labelOf(l10n),
                    style: theme.textTheme.titleSmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: text.scale(14) > 20 ? 170 : 124,
                  mainAxisExtent: cellHeight,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                ),
                itemCount: _of(place).length,
                itemBuilder: (context, i) => _PropCell(kind: _of(place)[i]),
              ),
            ),
          ],
          SliverToBoxAdapter(
            child: SizedBox(height: 16 + MediaQuery.paddingOf(context).bottom),
          ),
        ],
      ),
    );
  }

  static List<PropKind> _of(PropPlace place) => _byPlace[place]!;
  static final _byPlace = {
    for (final place in PropPlace.values)
      place: [
        for (final kind in PropKind.values)
          if (kind.place == place) kind,
      ],
  };
}

class _PropCell extends StatelessWidget {
  const _PropCell({required this.kind});

  final PropKind kind;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        button: true,
        child: InkWell(
          onTap: () => Navigator.pop(context, kind),
          child: Column(
            children: [
              Expanded(
                child: Container(
                  width: double.infinity,
                  color: theme.colorScheme.surfaceContainerHigh,
                  padding: const EdgeInsets.all(8),
                  child: PropPreview(
                    kind: kind,
                    chosen: Color(kind.natural.argb),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
                child: Column(
                  children: [
                    Text(
                      kind.labelOf(l10n),
                      style: theme.textTheme.labelMedium,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      _sizeText(l10n, kind.width, kind.height),
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// [kind] as large as fits, standing at the bottom of the space it is given or
/// hanging in the middle of it, with whatever hangs below its foot included.
class PropPreview extends StatelessWidget {
  const PropPreview({super.key, required this.kind, this.chosen});

  final PropKind kind;
  final Color? chosen;

  @override
  Widget build(BuildContext context) => FittedBox(
        alignment: kind.place == PropPlace.wall
            ? Alignment.center
            : Alignment.bottomCenter,
        child: SizedBox(
          width: kind.width * 300,
          height: kind.height * 300 * (1 + kind.overhang),
          child: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              height: kind.height * 300,
              child: PropArt(
                kind: kind,
                color: Theme.of(context).colorScheme.tertiary,
                chosen: chosen,
              ),
            ),
          ),
        ),
      );
}

/// The colour and size of one decoration, changed in the room as they are
/// picked. [scale] is its size next to the kind's own; [onChanged] gets both
/// values each time either is settled on, not on every step of the slider.
Future<void> showPropStyle(
  BuildContext context, {
  required PropKind kind,
  required int? color,
  required double scale,
  required void Function(int? color, double scale) onChanged,
}) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => PropStyleSheet(
        kind: kind,
        color: color,
        scale: scale,
        onChanged: onChanged,
      ),
    );

class PropStyleSheet extends StatefulWidget {
  const PropStyleSheet({
    super.key,
    required this.kind,
    required this.color,
    required this.scale,
    required this.onChanged,
  });

  final PropKind kind;
  final int? color;
  final double scale;
  final void Function(int? color, double scale) onChanged;

  @override
  State<PropStyleSheet> createState() => _PropStyleSheetState();
}

class _PropStyleSheetState extends State<PropStyleSheet> {
  late int? _color = widget.color;
  late double _scale =
      widget.scale.clamp(kind.place.minScale, kind.place.maxScale);

  PropKind get kind => widget.kind;

  void _pick(int? color) {
    setState(() => _color = color);
    widget.onChanged(_color, _scale);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final chosen = _color == null ? null : Color(_color!);
    final place = kind.place;
    final size = _sizeText(l10n, kind.width * _scale, kind.height * _scale);
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, 16 + MediaQuery.paddingOf(context).bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 88,
                  height: 88,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: PropPreview(kind: kind, chosen: chosen),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Text(kind.labelOf(l10n),
                    style: theme.textTheme.titleMedium),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(l10n.roomPropColour, style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _swatch(l10n.roomPropMatchRoom, null, theme),
              for (final c in PropColor.values)
                _swatch(c.labelOf(l10n), c.argb, theme),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            children: [
              Text(l10n.roomPropSize, style: theme.textTheme.titleSmall),
              Text(size, style: theme.textTheme.bodySmall),
              TextButton(
                onPressed: (_scale - 1).abs() < 0.001
                    ? null
                    : () {
                        setState(() => _scale = 1);
                        widget.onChanged(_color, _scale);
                      },
                child: Text(l10n.roomPropNormalSize),
              ),
            ],
          ),
          Slider(
            min: place.minScale,
            max: place.maxScale,
            divisions: ((place.maxScale - place.minScale) / 0.05).round(),
            value: _scale,
            semanticFormatterCallback: (v) =>
                _sizeText(l10n, kind.width * v, kind.height * v),
            onChanged: (v) => setState(() => _scale = v),
            onChangeEnd: (v) => widget.onChanged(_color, v),
          ),
        ],
      ),
    );
  }

  /// A colour with its name under it, like the wall and floor colours have.
  Widget _swatch(String name, int? value, ThemeData theme) {
    final selected = _color == value;
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        onTap: () => _pick(value),
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: MediaQuery.textScalerOf(context).scale(12) > 16 ? 96 : 64,
          child: Column(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color:
                      value == null ? theme.colorScheme.tertiary : Color(value),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: selected
                        ? theme.colorScheme.primary
                        : theme.colorScheme.outlineVariant,
                    width: selected ? 3 : 1,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(name,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelSmall),
            ],
          ),
        ),
      ),
    );
  }
}
