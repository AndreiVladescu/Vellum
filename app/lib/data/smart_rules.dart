/// What fills a smart shelf: rules about books, how they combine, an order and
/// perhaps a limit. Plain Dart, no database: [BookPredicates] turns it into SQL.
///
/// Stored in `shelves.rules` as JSON, and synced verbatim:
///
/// ```json
/// {"v": 1, "match": "all", "sort": "addedNewest", "limit": 20,
///  "rules": [{"rule": "status", "is": ["unread"]},
///            {"rule": "pages", "cmp": "under", "n": 300},
///            {"rule": "genre", "is": ["Poetry"], "not": true}]}
/// ```
///
/// **Rules this version does not know.** A phone may be a version behind the
/// computer the shelf was made on. Such a rule is kept as it came and written
/// back untouched, shown as not understood, and counted as *unknown*, which is
/// neither yes nor no. A shelf only ever shows books that belong on it whatever
/// the unknown rule turns out to say, so it can be missing books but never
/// shows a wrong one. See [SmartRules.canFill].
///
/// **Adding to the format.** A new rule, a new value or a new order needs no
/// new version: an older app meets it as unknown. Raise [SmartRules.version]
/// only for a change an older app would misread, and it then leaves the whole
/// shelf alone.
library;

import 'dart:convert';

import '../audio/audio_formats.dart';
import 'reading_status.dart';

/// How a rule compares a number.
enum RuleCompare { atLeast, atMost, under, over, before, after, exactly }

/// What a rule asks for, and so what the editor shows for it.
enum RuleShape { choices, number, days, text, flag }

/// What a rule is about. The names are stored, so never rename one.
enum RuleKind {
  status(RuleShape.choices),
  rating(RuleShape.number,
      compares: [RuleCompare.atLeast, RuleCompare.atMost], max: 5),
  genre(RuleShape.choices),
  author(RuleShape.choices),
  series(RuleShape.choices),

  /// By code, or [languageNotKnown].
  language(RuleShape.choices),
  format(RuleShape.choices),
  pages(RuleShape.number, compares: [RuleCompare.under, RuleCompare.over]),
  year(RuleShape.number, compares: [
    RuleCompare.before,
    RuleCompare.after,
    RuleCompare.exactly,
  ]),
  added(RuleShape.days),
  finished(RuleShape.days),
  everFinished(RuleShape.flag),
  onLoan(RuleShape.flag),

  /// On a shelf filled by hand, by the shelf's id. Not on a smart one, which
  /// could then depend on itself.
  shelf(RuleShape.choices),
  title(RuleShape.text),

  /// What the search box finds. Made by "Save as a shelf".
  search(RuleShape.text, negatable: false),
  missing(RuleShape.choices);

  const RuleKind(
    this.shape, {
    this.compares = const [],
    this.max,
    this.negatable = true,
  });

  final RuleShape shape;
  final List<RuleCompare> compares;

  /// The largest number that makes sense, where there is one.
  final int? max;
  final bool negatable;

  /// The only values the rule takes, or null when they come from the library.
  List<String>? get fixedValues => switch (this) {
        status => [for (final s in ReadingStatus.ownedStates) s.name],
        format => const ['paper', 'pdf', 'epub', audioFormatValue],
        missing => const [
            'cover',
            'isbn',
            'author',
            'genre',
            'pages',
            'year',
            'language',
            'rating',
          ],
        _ => null,
      };

  /// The value of a [language] rule for a book nobody has said it of. ISO 639's
  /// own code for it, which no book is stored with.
  static const languageNotKnown = 'und';

  /// The value of a [format] rule that means any of [audioFormats].
  static const audioFormatValue = 'audio';

  /// Whether a "not" fits. A number is negated by comparing the other way.
  bool get canNegate => negatable && shape != RuleShape.number;
}

/// The order of a smart shelf. The names are stored, so never rename one. The
/// first four are `ShelfSort`'s, by the same names.
enum SmartSort {
  title,
  author,
  series,
  year,
  yearNewest,
  addedNewest,
  addedOldest,
  finishedNewest,
  ratingHighest,
  pagesFewest,
  pagesMost,
}

/// One line of the editor: a rule, or one this version does not understand.
sealed class RuleLine {
  const RuleLine();

  Object? toJson();

  @override
  bool operator ==(Object other) =>
      other is RuleLine && jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// Kept exactly as it was read, to be written back the same.
final class UnknownRule extends RuleLine {
  const UnknownRule(this.raw);

  final Object? raw;

  @override
  Object? toJson() => raw;
}

final class SmartRule extends RuleLine {
  const SmartRule._(
    this.kind, {
    this.negated = false,
    this.values = const [],
    this.compare,
    this.number,
    this.text,
  });

  /// Any of [values].
  const SmartRule.choices(RuleKind kind, List<String> values,
      {bool negated = false})
      : this._(kind, values: values, negated: negated);

  const SmartRule.number(RuleKind kind, RuleCompare compare, int number)
      : this._(kind, compare: compare, number: number);

  /// In the last [days] days.
  const SmartRule.days(RuleKind kind, int days, {bool negated = false})
      : this._(kind, number: days, negated: negated);

  const SmartRule.text(RuleKind kind, String text, {bool negated = false})
      : this._(kind, text: text, negated: negated);

  const SmartRule.flag(RuleKind kind, {bool negated = false})
      : this._(kind, negated: negated);

  final RuleKind kind;
  final bool negated;
  final List<String> values;
  final RuleCompare? compare;
  final int? number;
  final String? text;

  @override
  Map<String, Object?> toJson() => {
        'rule': kind.name,
        if (values.isNotEmpty) 'is': values,
        'cmp': ?compare?.name,
        'n': ?number,
        'text': ?text,
        if (negated) 'not': true,
      };

  /// Null for anything not understood *completely*: an unknown value in a list,
  /// or a key this version has no meaning for, could change which books match.
  static SmartRule? tryParse(Object? json) {
    if (json is! Map) return null;
    final kind =
        RuleKind.values.where((k) => k.name == json['rule']).firstOrNull;
    if (kind == null) return null;

    final not = json['not'] ?? false;
    if (not is! bool || (not && !kind.canNegate)) return null;

    final SmartRule rule;
    switch (kind.shape) {
      case RuleShape.choices:
        final values = json['is'];
        if (values is! List || values.isEmpty) return null;
        if (values.any((v) => v is! String)) return null;
        final fixed = kind.fixedValues;
        if (fixed != null && !values.every(fixed.contains)) return null;
        rule = SmartRule.choices(kind, List<String>.from(values), negated: not);
      case RuleShape.number:
        final compare =
            kind.compares.where((c) => c.name == json['cmp']).firstOrNull;
        final n = json['n'];
        if (compare == null || n is! int) return null;
        rule = SmartRule.number(kind, compare, n);
      case RuleShape.days:
        final n = json['n'];
        if (n is! int || n < 1) return null;
        rule = SmartRule.days(kind, n, negated: not);
      case RuleShape.text:
        final text = json['text'];
        if (text is! String || text.trim().isEmpty) return null;
        rule = SmartRule.text(kind, text, negated: not);
      case RuleShape.flag:
        rule = SmartRule.flag(kind, negated: not);
    }
    final known = {...rule.toJson().keys, 'not'};
    return json.keys.every(known.contains) ? rule : null;
  }
}

class SmartRules {
  const SmartRules({
    this.matchAll = true,
    this.rules = const [],
    this.sort = SmartSort.title,
    this.limit,
  })  : unknownSort = null,
        unreadable = null,
        _extra = const {};

  const SmartRules._({
    required this.matchAll,
    required this.rules,
    required this.sort,
    required this.unknownSort,
    required this.limit,
    required this._extra,
  }) : unreadable = null;

  const SmartRules._unreadable(String this.unreadable)
      : matchAll = true,
        rules = const [],
        sort = SmartSort.title,
        unknownSort = null,
        limit = null,
        _extra = const {};

  static const version = 1;

  /// All the rules, or any one of them. No rules at all is every book, which
  /// with a [limit] is a shelf worth having: the 20 newest.
  final bool matchAll;
  final List<RuleLine> rules;
  final SmartSort sort;

  /// An order from a newer version; [sort] stands in for it.
  final String? unknownSort;

  /// Only this many, the first ones in [sort] order.
  final int? limit;

  /// The whole text, when none of it could be read. Such a shelf is left alone.
  final String? unreadable;

  final Map<String, Object?> _extra;

  bool get hasUnknownRule => rules.any((r) => r is UnknownRule);

  /// Whether this version knows everything the shelf asks for.
  bool get understood =>
      unreadable == null && !hasUnknownRule && unknownSort == null;

  /// Whether any book can be said to belong.
  ///
  /// With an unknown rule: "all" can never be sure of a book, "any" can when a
  /// rule it does know says yes. A limit takes the first few of the whole list,
  /// so it needs the whole list and its order.
  bool get canFill {
    if (unreadable != null) return false;
    if (limit != null) return understood;
    if (!hasUnknownRule) return true;
    return !matchAll && rules.any((r) => r is SmartRule);
  }

  SmartRules copyWith({
    bool? matchAll,
    List<RuleLine>? rules,
    SmartSort? sort,
    int? Function()? limit,
  }) =>
      SmartRules._(
        matchAll: matchAll ?? this.matchAll,
        rules: rules ?? this.rules,
        sort: sort ?? this.sort,
        unknownSort: sort == null ? unknownSort : null,
        limit: limit == null ? this.limit : limit(),
        extra: _extra,
      );

  factory SmartRules.parse(String json) {
    final Object? map;
    try {
      map = jsonDecode(json);
    } on FormatException {
      return SmartRules._unreadable(json);
    }
    if (map is! Map<String, Object?> || map['v'] != version) {
      return SmartRules._unreadable(json);
    }
    final match = map['match'];
    final rules = map['rules'];
    final limit = map['limit'];
    final sortName = map['sort'];
    if ((match != 'all' && match != 'any') ||
        rules is! List ||
        (limit != null && (limit is! int || limit < 1)) ||
        (sortName != null && sortName is! String)) {
      return SmartRules._unreadable(json);
    }
    final sort = SmartSort.values.where((s) => s.name == sortName).firstOrNull;
    return SmartRules._(
      matchAll: match == 'all',
      rules: [for (final r in rules) SmartRule.tryParse(r) ?? UnknownRule(r)],
      sort: sort ?? SmartSort.title,
      unknownSort: sort == null ? sortName as String? : null,
      limit: limit as int?,
      extra: {
        for (final MapEntry(:key, :value) in map.entries)
          if (!const {'v', 'match', 'rules', 'sort', 'limit'}.contains(key))
            key: value,
      },
    );
  }

  String encode() =>
      unreadable ??
      jsonEncode({
        'v': version,
        'match': matchAll ? 'all' : 'any',
        'rules': [for (final r in rules) r.toJson()],
        'sort': unknownSort ?? sort.name,
        'limit': ?limit,
        ..._extra,
      });

  /// The filters in use on the main screen, as rules that find the same books.
  ///
  /// [within] is the smart shelf being looked at, if one is: its rules come
  /// along. Null when they can't, because "any of these, and also this" is not
  /// something one list of rules can say.
  static SmartRules? fromFilters({
    ReadingStatus? status,
    String? genre,
    String? language,
    bool audioOnly = false,
    String query = '',
    String? shelfId,
    SmartRules? within,
    SmartSort sort = SmartSort.title,
  }) {
    if (within != null &&
        (!within.understood ||
            within.limit != null ||
            (!within.matchAll && within.rules.length > 1))) {
      return null;
    }
    return SmartRules(
      sort: sort,
      rules: [
        ...?within?.rules,
        if (shelfId != null) SmartRule.choices(RuleKind.shelf, [shelfId]),
        if (status != null) SmartRule.choices(RuleKind.status, [status.name]),
        if (genre != null) SmartRule.choices(RuleKind.genre, [genre]),
        if (language != null) SmartRule.choices(RuleKind.language, [language]),
        if (audioOnly)
          const SmartRule.choices(
              RuleKind.format, [RuleKind.audioFormatValue]),
        if (query.trim().isNotEmpty)
          SmartRule.text(RuleKind.search, query.trim()),
      ],
    );
  }
}
