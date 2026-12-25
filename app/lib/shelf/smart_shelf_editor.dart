import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../book_detail/book_jacket.dart';
import '../data/database.dart';
import '../data/library_repository.dart';
import '../data/shelf_service.dart';
import '../data/smart_rules.dart';
import '../l10n/gen/app_localizations.dart';
import '../l10n/smart_shelf_labels.dart';
import '../widgets/adaptive.dart';
import '../widgets/page_insets.dart';
import 'cover_image.dart';
import 'shelf_view.dart' show coverVersionOf, spineDecodeHeight;
import 'smart_rule_sheet.dart';

/// Makes a shelf that fills itself and returns its id, or null if left.
Future<String?> createSmartShelf(
  BuildContext context,
  LibraryRepository repository, {
  String name = '',
  SmartRules rules = const SmartRules(),
}) async {
  final made = await _open(context, repository,
      name: name, rules: rules, isNew: true);
  if (made == null) return null;
  return repository.createShelf(made.name, rules: made.rules);
}

/// Changes the rules of [shelf], a smart one.
Future<void> editSmartShelf(
  BuildContext context,
  LibraryRepository repository,
  Shelf shelf,
) async {
  final made = await _open(context, repository,
      name: shelf.name, rules: shelf.smartRules!, isNew: false);
  if (made == null) return;
  await repository.updateSmartShelf(shelf.id,
      name: made.name, rules: made.rules);
}

typedef _Made = ({String name, SmartRules rules});

Future<_Made?> _open(
  BuildContext context,
  LibraryRepository repository, {
  required String name,
  required SmartRules rules,
  required bool isNew,
}) =>
    Navigator.of(context).push<_Made>(MaterialPageRoute(
      builder: (_) => SmartShelfEditor(
        repository: repository,
        name: name,
        rules: rules,
        isNew: isNew,
      ),
    ));

/// The rules of a shelf that fills itself: one line per rule, and at the foot
/// how many books they find and the first covers, live.
class SmartShelfEditor extends StatefulWidget {
  const SmartShelfEditor({
    super.key,
    required this.repository,
    required this.name,
    required this.rules,
    required this.isNew,
  });

  final LibraryRepository repository;
  final String name;
  final SmartRules rules;
  final bool isNew;

  @override
  State<SmartShelfEditor> createState() => _SmartShelfEditorState();
}

class _SmartShelfEditorState extends State<SmartShelfEditor> {
  late final _name = TextEditingController(text: widget.name);
  late SmartRules _rules = widget.rules;
  late var _matches = widget.repository.queries.watchMatches(_rules);

  /// Shelf names by id, for a rule about being on one.
  Map<String, String> _shelfNames = const {};

  /// The limits on offer. A shelf made elsewhere may have another.
  static const _limits = [10, 20, 50, 100];

  @override
  void initState() {
    super.initState();
    widget.repository.watchShelves().first.then((shelves) {
      if (!mounted) return;
      setState(() => _shelfNames = {
            for (final s in shelvesByHand(shelves)) s.id: s.name,
          });
    });
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _set(SmartRules rules) => setState(() {
        _rules = rules;
        _matches = widget.repository.queries.watchMatches(rules);
      });

  bool get _readable => _rules.unreadable == null;

  /// A shelf with neither a rule nor a limit is "All books" again.
  bool get _canSave =>
      _readable &&
      _name.text.trim().isNotEmpty &&
      (_rules.rules.isNotEmpty || _rules.limit != null);

  bool get _changed =>
      _name.text.trim() != widget.name.trim() ||
      _rules.encode() != widget.rules.encode();

  void _save() => Navigator.pop(
        context,
        (name: _name.text.trim(), rules: _rules),
      );

  Future<void> _leave() async {
    final l10n = L10n.of(context);
    final navigator = Navigator.of(context);
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.smartShelfDiscardTitle),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.smartShelfDiscard),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.smartShelfStay),
          ),
        ],
      ),
    );
    if (leave ?? false) navigator.pop();
  }

  /// What a rule of [kind] can name: a fixed list, or what the library has.
  Future<List<RuleOption>> _optionsFor(RuleKind kind, SmartRule? rule) async {
    final l10n = L10n.of(context);
    final repository = widget.repository;
    if (kind.shape != RuleShape.choices) return const [];
    final fixed = kind.fixedValues;
    if (fixed != null) {
      return [
        for (final v in fixed) (value: v, label: kind.valueLabel(l10n, v)),
      ];
    }
    final names = <String>{
      ...switch (kind) {
        RuleKind.genre => (await repository.watchGenresByBook().first)
            .values
            .expand((names) => names),
        RuleKind.author => (await repository.watchAuthorsByBook().first)
            .values
            .expand((names) => names),
        RuleKind.series => (await repository.seriesService.watchAll().first)
            .map((series) => series.name),
        RuleKind.language => [
            RuleKind.languageNotKnown,
            ...await repository.queries.languagesInUse(),
          ],
        _ => _shelfNames.keys,
      },
      // What the rule already names, even if the library no longer has it.
      ...?rule?.values,
    };
    return [
      for (final v in names)
        (
          value: v,
          label: kind.valueLabel(l10n, v, shelfNames: _shelfNames),
        ),
    ]..sort((a, b) {
        // "Not known" is no language, so it goes after them.
        final last = [a, b].map((o) =>
            kind == RuleKind.language && o.value == RuleKind.languageNotKnown);
        return last.first != last.last
            ? (last.first ? 1 : -1)
            : a.label.toLowerCase().compareTo(b.label.toLowerCase());
      });
  }

  Future<void> _add() async {
    final kind = await pickRuleKind(context);
    if (kind == null || !mounted) return;
    final options = await _optionsFor(kind, null);
    if (!mounted) return;
    final rule = await editRule(context, kind: kind, options: options);
    if (rule == null || !mounted) return;
    _set(_rules.copyWith(rules: [..._rules.rules, rule]));
  }

  Future<void> _edit(int index, SmartRule rule) async {
    final options = await _optionsFor(rule.kind, rule);
    if (!mounted) return;
    final changed = await editRule(context,
        kind: rule.kind, options: options, rule: rule);
    if (changed == null || !mounted) return;
    _set(_rules.copyWith(rules: [..._rules.rules]..[index] = changed));
  }

  void _remove(int index) =>
      _set(_rules.copyWith(rules: [..._rules.rules]..removeAt(index)));

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final typing = keyboardIsUp(context);
    return PopScope(
      canPop: !_changed,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
              widget.isNew ? l10n.smartShelfNew : l10n.smartShelfEditRules),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: _canSave ? _save : null,
                child: Text(l10n.save),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: ListView(
                padding: readableInsets(
                    context, const EdgeInsets.symmetric(vertical: 12)),
                children: _readable ? _form(l10n) : [_tooNew(l10n)],
              ),
            ),
            if (_readable)
              _Matches(
                matches: _matches,
                repository: widget.repository,
                canFill: _rules.canFill,
                // The keyboard leaves a phone little room; the count alone
                // still tells.
                showCovers: !typing,
              ),
          ],
        ),
      ),
    );
  }

  Widget _tooNew(L10n l10n) => ListTile(
        leading: const Icon(Icons.update),
        title: Text(l10n.smartShelfTooNewTitle),
        subtitle: Text(l10n.smartShelfTooNewBody),
      );

  List<Widget> _form(L10n l10n) {
    final theme = Theme.of(context);
    final rules = _rules.rules;
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: TextField(
          controller: _name,
          autofocus: widget.isNew && widget.name.isEmpty,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            labelText: l10n.shelfNameHint,
          ),
          onChanged: (_) => setState(() {}),
        ),
      ),
      // With one rule, all of them and any of them are the same.
      if (rules.length > 1)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(l10n.smartShelfMatchTitle),
              // The two together, so a narrow screen never splits them.
              Wrap(
                spacing: 8,
                children: [
                  for (final all in const [true, false])
                    ChoiceChip(
                      label: Text(all
                          ? l10n.smartShelfMatchAll
                          : l10n.smartShelfMatchAny),
                      selected: _rules.matchAll == all,
                      onSelected: (_) => _set(_rules.copyWith(matchAll: all)),
                    ),
                ],
              ),
            ],
          ),
        ),
      if (rules.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            l10n.smartShelfNoRules,
            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      for (final (i, line) in rules.indexed) _line(l10n, i, line),
      ListTile(
        leading: Icon(Icons.add, color: theme.colorScheme.primary),
        title: Text(
          l10n.smartShelfAddRule,
          style: TextStyle(color: theme.colorScheme.primary),
        ),
        onTap: _add,
      ),
      const Divider(),
      _Choice<SmartSort>(
        icon: Icons.sort,
        label: l10n.smartShelfOrder,
        // An order from a newer version is none of these.
        value: _rules.unknownSort == null ? _rules.sort : null,
        unknown: l10n.smartShelfUnknownOrder,
        values: SmartSort.values,
        labelOf: (s) => s.labelOf(l10n),
        onChanged: (s) => _set(_rules.copyWith(sort: s)),
      ),
      _Choice<int>(
        icon: Icons.filter_list,
        label: l10n.smartShelfHowMany,
        value: _rules.limit ?? 0,
        values: ({0, ..._limits, ?_rules.limit}.toList()..sort()),
        labelOf: (n) => n == 0
            ? l10n.smartShelfHowManyAll
            : l10n.smartShelfHowManyFirst(n),
        onChanged: (n) =>
            _set(_rules.copyWith(limit: () => n == 0 ? null : n)),
      ),
    ];
  }

  Widget _line(L10n l10n, int index, RuleLine line) {
    final remove = IconButton(
      icon: const Icon(Icons.close, size: 20),
      tooltip: l10n.smartShelfRemoveRule,
      onPressed: () => _remove(index),
    );
    return switch (line) {
      SmartRule() => ListTile(
          leading: Icon(line.kind.icon),
          title: Text(line.describe(l10n, shelfNames: _shelfNames)),
          trailing: remove,
          // Search text came from the search box, with nothing here to edit it.
          onTap:
              line.kind == RuleKind.search ? null : () => _edit(index, line),
        ),
      UnknownRule() => ListTile(
          leading: const Icon(Icons.update),
          title: Text(l10n.smartShelfUnknownRule),
          subtitle: Text(l10n.smartShelfUnknownRuleNote),
          trailing: remove,
        ),
    };
  }
}

/// A row that opens a short list: what it is about, and what is chosen.
class _Choice<T> extends StatelessWidget {
  const _Choice({
    required this.icon,
    required this.label,
    required this.value,
    required this.values,
    required this.labelOf,
    required this.onChanged,
    this.unknown = '',
  });

  final IconData icon;
  final String label;
  final T? value;
  final List<T> values;
  final String Function(T) labelOf;
  final ValueChanged<T> onChanged;

  /// Shown when [value] is null.
  final String unknown;

  @override
  Widget build(BuildContext context) => MenuAnchor(
        menuChildren: [
          for (final v in values)
            RadioMenuButton<T>(
              value: v,
              groupValue: value,
              onChanged: (_) => onChanged(v),
              child: Text(labelOf(v)),
            ),
        ],
        builder: (context, menu, _) => ListTile(
          leading: Icon(icon),
          title: Text(label),
          subtitle: Text(value == null ? unknown : labelOf(value as T)),
          trailing: const Icon(Icons.arrow_drop_down),
          onTap: () => menu.isOpen ? menu.close() : menu.open(),
        ),
      );
}

/// What the rules find: how many, and the first covers in the shelf's order.
class _Matches extends StatelessWidget {
  const _Matches({
    required this.matches,
    required this.repository,
    required this.canFill,
    required this.showCovers,
  });

  final Stream<({int count, List<Book> first})> matches;
  final LibraryRepository repository;

  /// False when a rule from a newer Vellum leaves open what matches: that is
  /// not the same as nothing matching.
  final bool canFill;

  final bool showCovers;

  static const _coverHeight = 84.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final side = math.max(
        0.0, (MediaQuery.sizeOf(context).width - readableWidth) / 2);
    return Material(
      color: theme.colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: StreamBuilder<({int count, List<Book> first})>(
          stream: matches,
          builder: (context, snapshot) {
            final found = snapshot.data;
            final books = found?.first ?? const <Book>[];
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(16 + side, 10, 16 + side, 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      found == null
                          ? ''
                          : canFill
                              ? L10n.of(context).smartShelfCount(found.count)
                              : L10n.of(context).smartShelfTooNewTitle,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                ),
                if (showCovers)
                  SizedBox(
                    height: _coverHeight + 12,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: EdgeInsets.fromLTRB(16 + side, 0, 16, 12),
                      itemCount: books.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, i) => _cover(context, books[i]),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _cover(BuildContext context, Book book) {
    final cover = repository.coverFileOf(book);
    final blank = BlankCover(book: book);
    return Semantics(
      label: book.title,
      excludeSemantics: true,
      child: Tooltip(
        message: book.title,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: SizedBox(
            width: BookJacket.widthAt(_coverHeight),
            child: cover == null
                ? blank
                : Image(
                    image: CoverImage(
                      cover,
                      height: spineDecodeHeight(
                          _coverHeight * MediaQuery.devicePixelRatioOf(context)),
                      version: coverVersionOf(book),
                    ),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => blank,
                  ),
          ),
        ),
      ),
    );
  }
}
