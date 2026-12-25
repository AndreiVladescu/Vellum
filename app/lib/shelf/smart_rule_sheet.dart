import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/smart_rules.dart';
import '../l10n/gen/app_localizations.dart';
import '../l10n/smart_shelf_labels.dart';
import '../widgets/page_insets.dart';

/// Something a rule can name: the value it stores, and how that reads.
typedef RuleOption = ({String value, String label});

/// Asks what kind of rule to add.
Future<RuleKind?> pickRuleKind(BuildContext context) =>
    showModalBottomSheet<RuleKind>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) {
        final l10n = L10n.of(context);
        return ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.only(bottom: 8 + sheetBottomInset(context)),
            children: [
              _SheetTitle(l10n.smartShelfAddRule),
              for (final kind in RuleKind.values)
                // Search text is only ever carried over from the search box.
                if (kind != RuleKind.search)
                  ListTile(
                    leading: Icon(kind.icon),
                    title: Text(kind.labelOf(l10n)),
                    onTap: () => Navigator.pop(context, kind),
                  ),
            ],
          ),
        );
      },
    );

/// Fills in one rule of [kind], starting from [rule] when there is one. Gives
/// back null when closed without choosing.
Future<SmartRule?> editRule(
  BuildContext context, {
  required RuleKind kind,
  required List<RuleOption> options,
  SmartRule? rule,
}) =>
    showModalBottomSheet<SmartRule>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _RuleSheet(kind: kind, options: options, rule: rule),
    );

class _SheetTitle extends StatelessWidget {
  const _SheetTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );
}

class _RuleSheet extends StatefulWidget {
  const _RuleSheet({
    required this.kind,
    required this.options,
    required this.rule,
  });

  final RuleKind kind;
  final List<RuleOption> options;
  final SmartRule? rule;

  @override
  State<_RuleSheet> createState() => _RuleSheetState();
}

class _RuleSheetState extends State<_RuleSheet> {
  late final RuleKind _kind = widget.kind;

  // "Never finished" is what that kind is there for.
  late bool _negated = widget.rule?.negated ?? _kind == RuleKind.everFinished;
  late final Set<String> _values = {...?widget.rule?.values};
  late RuleCompare? _compare = widget.rule?.compare ?? _kind.compares.firstOrNull;
  late final _field = TextEditingController(
    text: widget.rule?.text ??
        widget.rule?.number?.toString() ??
        switch (_kind) {
          RuleKind.rating => '4',
          RuleKind.pages => '300',
          RuleKind.added || RuleKind.finished => '30',
          _ => '',
        },
  );
  String _find = '';

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  /// The rule as it stands, or null while something is still to be filled in.
  SmartRule? get _rule {
    final text = _field.text.trim();
    final number = int.tryParse(text);
    return switch (_kind.shape) {
      RuleShape.choices => _values.isEmpty
          ? null
          : SmartRule.choices(_kind, _values.toList(), negated: _negated),
      RuleShape.number => number == null || number < 1
          ? null
          : SmartRule.number(_kind, _compare!, number),
      RuleShape.days => number == null || number < 1
          ? null
          : SmartRule.days(_kind, number, negated: _negated),
      RuleShape.text =>
        text.isEmpty ? null : SmartRule.text(_kind, text, negated: _negated),
      RuleShape.flag => SmartRule.flag(_kind, negated: _negated),
    };
  }

  void _done() {
    final rule = _rule;
    if (rule != null) Navigator.pop(context, rule);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final sides = _kind.sidesOf(l10n);
    // A flag is nothing but its two sides, said in full.
    final sideChips = _kind.shape == RuleShape.flag
        ? RadioGroup<bool>(
            groupValue: _negated,
            onChanged: (v) => setState(() => _negated = v ?? false),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final negated in _kind == RuleKind.everFinished
                    ? const [true, false]
                    : const [false, true])
                  RadioListTile<bool>(
                    value: negated,
                    title: Text(negated ? sides.no : sides.yes),
                  ),
              ],
            ),
          )
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _kind.compares.isNotEmpty
                ? _Chips<RuleCompare>(
                    values: _kind.compares,
                    selected: _compare!,
                    labelOf: (c) => c.labelOf(l10n),
                    onChanged: (c) => setState(() => _compare = c),
                  )
                : _kind.canNegate
                    ? _Chips<bool>(
                        values: const [false, true],
                        selected: _negated,
                        labelOf: (not) => not ? sides.no : sides.yes,
                        onChanged: (not) => setState(() => _negated = not),
                      )
                    : null,
          );
    return ConstrainedBox(
      constraints:
          BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
      child: Padding(
        padding: EdgeInsets.only(bottom: sheetBottomInset(context)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SheetTitle(_kind.labelOf(l10n)),
            sideChips,
            const SizedBox(height: 8),
            Flexible(child: _what(l10n)),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: FilledButton(
                onPressed: _rule == null ? null : _done,
                child: Text(l10n.smartShelfRuleDone),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _what(L10n l10n) => switch (_kind.shape) {
        RuleShape.flag => const SizedBox.shrink(),
        RuleShape.choices => _choices(l10n),
        RuleShape.number when _kind.max != null => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _Chips<int>(
              values: [for (var i = 1; i <= _kind.max!; i++) i],
              selected: int.tryParse(_field.text) ?? 1,
              labelOf: l10n.detailRatingStars,
              onChanged: (n) => setState(() => _field.text = '$n'),
            ),
          ),
        _ => Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: TextField(
              controller: _field,
              autofocus: true,
              maxLength: _kind.shape == RuleShape.text ? 100 : null,
              keyboardType: _kind.shape == RuleShape.text
                  ? TextInputType.text
                  : TextInputType.number,
              inputFormatters: [
                if (_kind.shape != RuleShape.text) ...[
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(5),
                ],
              ],
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                counterText: '',
                labelText: switch (_kind) {
                  RuleKind.pages => l10n.smartFieldPages,
                  RuleKind.year => l10n.smartFieldYear,
                  RuleKind.added || RuleKind.finished => l10n.smartFieldDays,
                  _ => l10n.smartFieldText,
                },
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _done(),
            ),
          ),
      };

  Widget _choices(L10n l10n) {
    final all = widget.options;
    if (all.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(l10n.smartShelfNothingToChoose),
      );
    }
    final find = _find.trim().toLowerCase();
    final shown = [
      for (final o in all)
        if (find.isEmpty || o.label.toLowerCase().contains(find)) o,
    ];
    final list = ListView.builder(
      shrinkWrap: all.length <= 12,
      itemCount: shown.length,
      itemBuilder: (context, i) {
        final option = shown[i];
        return CheckboxListTile(
          value: _values.contains(option.value),
          title: Text(option.label),
          controlAffinity: ListTileControlAffinity.leading,
          onChanged: (on) => setState(() => on ?? false
              ? _values.add(option.value)
              : _values.remove(option.value)),
        );
      },
    );
    // A handful needs no search box, and the sheet can be as low as its list.
    if (all.length <= 12) return list;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: TextField(
            decoration: InputDecoration(
              isDense: true,
              hintText: l10n.search,
              prefixIcon: const Icon(Icons.search),
            ),
            onChanged: (v) => setState(() => _find = v),
          ),
        ),
        // One height whatever the search finds, or the sheet jumps with every
        // letter.
        Flexible(
          child: SizedBox(
            height: math.max(200, MediaQuery.sizeOf(context).height * 0.5),
            child: list,
          ),
        ),
      ],
    );
  }
}

/// A row of choices that wraps when the words are long or the text is large.
class _Chips<T> extends StatelessWidget {
  const _Chips({
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onChanged,
  });

  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final v in values)
            ChoiceChip(
              label: Text(labelOf(v)),
              selected: v == selected,
              onSelected: (_) => onChanged(v),
            ),
        ],
      );
}
