import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/data/book_predicates.dart';
import 'package:vellum/data/reading_status.dart';
import 'package:vellum/data/smart_rules.dart';
import 'package:vellum/settings/shelf_sort.dart';

String _doc(List<Object?> rules, {Map<String, Object?> more = const {}}) =>
    jsonEncode({'v': 1, 'match': 'all', 'rules': rules, ...more});

void main() {
  test('every kind of rule survives being written and read', () {
    const rules = SmartRules(
      matchAll: false,
      sort: SmartSort.addedNewest,
      limit: 20,
      rules: [
        SmartRule.choices(RuleKind.status, ['unread', 'reading']),
        SmartRule.number(RuleKind.rating, RuleCompare.atLeast, 4),
        SmartRule.choices(RuleKind.genre, ['Poetry'], negated: true),
        SmartRule.choices(RuleKind.author, ['Ana Blandiana']),
        SmartRule.choices(RuleKind.series, ['Dune']),
        SmartRule.choices(
            RuleKind.language, ['ro', RuleKind.languageNotKnown]),
        SmartRule.choices(RuleKind.format, ['paper', 'audio']),
        SmartRule.number(RuleKind.pages, RuleCompare.under, 300),
        SmartRule.number(RuleKind.year, RuleCompare.exactly, 1965),
        SmartRule.days(RuleKind.added, 30),
        SmartRule.days(RuleKind.finished, 365, negated: true),
        SmartRule.flag(RuleKind.everFinished, negated: true),
        SmartRule.flag(RuleKind.onLoan),
        SmartRule.choices(RuleKind.shelf, ['s1']),
        SmartRule.text(RuleKind.title, 'Știința', negated: true),
        SmartRule.text(RuleKind.search, 'dune'),
        SmartRule.choices(RuleKind.missing, ['cover', 'isbn']),
      ],
    );
    expect({for (final r in rules.rules) (r as SmartRule).kind},
        RuleKind.values.toSet(),
        reason: 'a new kind belongs in this test');

    final read = SmartRules.parse(rules.encode());
    expect(read.understood, isTrue);
    expect(read.rules, rules.rules);
    expect(read.matchAll, isFalse);
    expect(read.sort, SmartSort.addedNewest);
    expect(read.limit, 20);
    expect(read.encode(), rules.encode());
  });

  // The stored names are a contract with every other device and version.
  test('the format on disk stays what it is', () {
    const rules = SmartRules(limit: 20, sort: SmartSort.addedNewest, rules: [
      SmartRule.choices(RuleKind.status, ['unread']),
      SmartRule.number(RuleKind.pages, RuleCompare.under, 300),
      SmartRule.choices(RuleKind.genre, ['Poetry'], negated: true),
    ]);
    expect(
      rules.encode(),
      '{"v":1,"match":"all","rules":['
      '{"rule":"status","is":["unread"]},'
      '{"rule":"pages","cmp":"under","n":300},'
      '{"rule":"genre","is":["Poetry"],"not":true}'
      '],"sort":"addedNewest","limit":20}',
    );
  });

  group('a newer version\'s shelf', () {
    test('keeps a rule it does not know, word for word and in its place', () {
      final json = _doc([
        {'rule': 'status', 'is': ['unread']},
        {'rule': 'mood', 'is': ['cosy'], 'how': {'much': 3}},
        {'rule': 'pages', 'cmp': 'under', 'n': 300},
      ], more: {'sort': 'title', 'colour': 'red'});
      final rules = SmartRules.parse(json);
      expect(rules.rules[1], isA<UnknownRule>());
      expect(rules.understood, isFalse);
      expect(jsonDecode(rules.encode()), jsonDecode(json));

      // And still after the rules around it were changed here.
      final edited = jsonDecode(rules
          .copyWith(rules: rules.rules.sublist(1), matchAll: false)
          .encode()) as Map;
      expect(edited['rules'][0],
          {'rule': 'mood', 'is': ['cosy'], 'how': {'much': 3}});
      expect(edited['colour'], 'red');
    });

    test('is unsure about anything it only half understands', () {
      for (final half in [
        {'rule': 'format', 'is': ['pdf', 'papyrus']},
        {'rule': 'status', 'is': ['unread'], 'since': 3},
        {'rule': 'pages', 'cmp': 'about', 'n': 300},
        {'rule': 'pages', 'cmp': 'under', 'n': '300'},
        {'rule': 'pages', 'cmp': 'under', 'n': 300, 'not': true},
        {'rule': 'added', 'n': 0},
        {'rule': 'genre', 'is': <String>[]},
        {'rule': 'title', 'text': ' '},
        {'rule': 'onLoan', 'not': 'yes'},
        'status',
        null,
      ]) {
        final rules = SmartRules.parse(_doc([half]));
        expect(rules.rules.single, isA<UnknownRule>(), reason: '$half');
        expect(rules.canFill, isFalse, reason: '$half');
      }
    });

    test('fills only what no unknown rule could change', () {
      final known = {'rule': 'onLoan'};
      final unknown = {'rule': 'mood'};
      SmartRules of(String match, List<Object> rules, [Object? more]) =>
          SmartRules.parse(jsonEncode({
            'v': 1,
            'match': match,
            'rules': rules,
            ...?more as Map<String, Object>?,
          }));
      expect(of('all', [known, unknown]).canFill, isFalse);
      expect(of('any', [known, unknown]).canFill, isTrue);
      expect(of('any', [unknown]).canFill, isFalse);
      expect(of('any', [known, unknown], {'limit': 5}).canFill, isFalse);
      expect(of('all', [known], {'sort': 'byMood'}).canFill, isTrue);
      expect(of('all', [known], {'sort': 'byMood', 'limit': 5}).canFill, isFalse,
          reason: 'the first five of an order nobody here knows');
    });

    test('is left alone when none of it can be read', () {
      for (final json in [
        '{"v":2,"match":"all","rules":[]}',
        '{"v":1,"match":"none","rules":[]}',
        '{"v":1,"match":"all"}',
        '{"v":1,"match":"all","rules":[],"limit":0}',
        '{}',
        '[]',
        'nonsense',
        '',
      ]) {
        final rules = SmartRules.parse(json);
        expect(rules.unreadable, json);
        expect(rules.canFill, isFalse);
        expect(rules.encode(), json);
      }
    });

    test('keeps an order it does not know until another is chosen', () {
      final rules =
          SmartRules.parse(_doc([], more: {'sort': 'byMood', 'limit': 5}));
      expect(rules.unknownSort, 'byMood');
      expect(jsonDecode(rules.copyWith(matchAll: false).encode())['sort'],
          'byMood');
      final chosen = rules.copyWith(sort: SmartSort.year);
      expect(jsonDecode(chosen.encode())['sort'], 'year');
      expect(chosen.canFill, isTrue);
    });
  });

  group('the filters in use as rules', () {
    test('carry every filter over', () {
      final rules = SmartRules.fromFilters(
        status: ReadingStatus.unread,
        genre: 'Poetry',
        language: 'ro',
        audioOnly: true,
        query: ' dune ',
        shelfId: 's1',
        sort: SmartSort.author,
      )!;
      expect(rules.matchAll, isTrue);
      expect(rules.sort, SmartSort.author);
      expect(rules.rules, const [
        SmartRule.choices(RuleKind.shelf, ['s1']),
        SmartRule.choices(RuleKind.status, ['unread']),
        SmartRule.choices(RuleKind.genre, ['Poetry']),
        SmartRule.choices(RuleKind.language, ['ro']),
        SmartRule.choices(RuleKind.format, ['audio']),
        SmartRule.text(RuleKind.search, 'dune'),
      ]);
    });

    test('add to a smart shelf\'s rules, or say they can\'t', () {
      const onLoan = SmartRule.flag(RuleKind.onLoan);
      const never = SmartRule.flag(RuleKind.everFinished, negated: true);
      SmartRules? on(SmartRules shelf) =>
          SmartRules.fromFilters(genre: 'Poetry', within: shelf);

      expect(on(const SmartRules(rules: [onLoan, never]))!.rules, hasLength(3));
      expect(
          on(const SmartRules(matchAll: false, rules: [onLoan]))!.rules,
          hasLength(2),
          reason: 'any of one rule is that rule');
      expect(on(const SmartRules(matchAll: false, rules: [onLoan, never])),
          isNull);
      expect(on(const SmartRules(rules: [onLoan], limit: 5)), isNull);
      expect(on(SmartRules.parse('{"v":2}')), isNull);
    });
  });

  test('every library order has a shelf order of the same name', () {
    for (final sort in ShelfSort.values) {
      expect(SmartSort.values.byName(sort.name).name, sort.name);
    }
  });

  test('a title pattern takes any accent and escapes what GLOB would read', () {
    expect(containsPattern('1'), '*1*');
    expect(containsPattern('*?['), '*[*][?][[]*');
    expect(containsPattern('-]^'), '*-]^*');
    final s = containsPattern('s');
    for (final form in ['s', 'S', 'ș', 'Ș', 'ş', 'Ş']) {
      expect(s, contains(form));
    }
  });
}
