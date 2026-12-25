// The words of a smart shelf's rules: each rule as one sentence, the names of
// the kinds, their values and the orders.
import 'package:material_ui/material_ui.dart' show IconData, Icons;

import '../data/reading_status.dart';
import '../data/smart_rules.dart';
import 'gen/app_localizations.dart';
import 'labels.dart';

/// Marks a smart shelf wherever shelves are listed.
const smartShelfIcon = Icons.tune;

String _joined(List<String> parts, String Function(String, String) last) =>
    parts.length < 2
        ? parts.join()
        : last(parts.sublist(0, parts.length - 1).join(', '), parts.last);

extension RuleKindL10n on RuleKind {
  String labelOf(L10n l10n) => switch (this) {
        RuleKind.status => l10n.smartKindStatus,
        RuleKind.rating => l10n.smartKindRating,
        RuleKind.genre => l10n.smartKindGenre,
        RuleKind.author => l10n.smartKindAuthor,
        RuleKind.series => l10n.smartKindSeries,
        RuleKind.language => l10n.smartKindLanguage,
        RuleKind.format => l10n.smartKindFormat,
        RuleKind.pages => l10n.smartKindPages,
        RuleKind.year => l10n.smartKindYear,
        RuleKind.added => l10n.smartKindAdded,
        RuleKind.finished => l10n.smartKindFinished,
        RuleKind.everFinished => l10n.smartKindEverFinished,
        RuleKind.onLoan => l10n.smartKindOnLoan,
        RuleKind.shelf => l10n.smartKindShelf,
        RuleKind.title => l10n.smartKindTitle,
        RuleKind.search => l10n.smartKindSearch,
        RuleKind.missing => l10n.smartKindMissing,
      };

  IconData get icon => switch (this) {
        RuleKind.status => Icons.bookmark_border,
        RuleKind.rating => Icons.star_border,
        RuleKind.genre => Icons.filter_alt_outlined,
        RuleKind.author => Icons.person_outline,
        RuleKind.series => Icons.format_list_numbered,
        RuleKind.language => Icons.language,
        RuleKind.format => Icons.menu_book_outlined,
        RuleKind.pages => Icons.description_outlined,
        RuleKind.year => Icons.calendar_today_outlined,
        RuleKind.added => Icons.library_add_outlined,
        RuleKind.finished => Icons.event_available_outlined,
        RuleKind.everFinished => Icons.check_circle_outline,
        RuleKind.onLoan => Icons.people_outline,
        RuleKind.shelf => Icons.shelves,
        RuleKind.title => Icons.title,
        RuleKind.search => Icons.search,
        RuleKind.missing => Icons.help_outline,
      };

  /// How [value] reads. Names from the library are themselves; a shelf goes by
  /// [shelfNames], id to name.
  String valueLabel(
    L10n l10n,
    String value, {
    Map<String, String> shelfNames = const {},
  }) =>
      switch (this) {
        RuleKind.status => ReadingStatus.parse(value).labelOf(l10n),
        RuleKind.shelf => shelfNames[value] ?? l10n.smartShelfGone,
        RuleKind.language => value == RuleKind.languageNotKnown
            ? l10n.languageNotKnown
            : languageName(l10n, value),
        RuleKind.format => switch (value) {
            'paper' => l10n.smartFormatPaper,
            RuleKind.audioFormatValue => l10n.smartFormatAudio,
            _ => value.toUpperCase(),
          },
        RuleKind.missing => switch (value) {
            'cover' => l10n.smartMissingCover,
            'isbn' => l10n.smartMissingIsbn,
            'author' => l10n.smartMissingAuthor,
            'genre' => l10n.smartMissingGenre,
            'pages' => l10n.smartMissingPages,
            'year' => l10n.smartMissingYear,
            'language' => l10n.smartMissingLanguage,
            _ => l10n.smartMissingRating,
          },
        _ => value,
      };

  /// The two sides of a rule that can be turned around.
  ({String yes, String no}) sidesOf(L10n l10n) => switch (this) {
        RuleKind.shelf => (yes: l10n.smartPickOnShelf, no: l10n.smartPickNotOnShelf),
        RuleKind.missing => (yes: l10n.smartPickLacks, no: l10n.smartPickHas),
        RuleKind.title =>
          (yes: l10n.smartPickContains, no: l10n.smartPickContainsNot),
        RuleKind.added ||
        RuleKind.finished =>
          (yes: l10n.smartPickInLast, no: l10n.smartPickNotInLast),
        RuleKind.everFinished => (
            yes: l10n.smartRuleEverFinished('no'),
            no: l10n.smartRuleEverFinished('yes'),
          ),
        RuleKind.onLoan => (
            yes: l10n.smartRuleOnLoan('no'),
            no: l10n.smartRuleOnLoan('yes'),
          ),
        _ => (yes: l10n.smartPickIs, no: l10n.smartPickIsNot),
      };
}

extension RuleCompareL10n on RuleCompare {
  String labelOf(L10n l10n) => switch (this) {
        RuleCompare.atLeast => l10n.smartPickAtLeast,
        RuleCompare.atMost => l10n.smartPickAtMost,
        RuleCompare.under => l10n.smartPickUnder,
        RuleCompare.over => l10n.smartPickOver,
        RuleCompare.before => l10n.smartPickBefore,
        RuleCompare.after => l10n.smartPickAfter,
        RuleCompare.exactly => l10n.smartPickIn,
      };
}

extension SmartRuleL10n on SmartRule {
  /// The rule as one line: "Status is Unread or Reading".
  String describe(L10n l10n, {Map<String, String> shelfNames = const {}}) {
    final not = negated ? 'yes' : 'no';
    final names = [
      for (final v in values) kind.valueLabel(l10n, v, shelfNames: shelfNames),
    ];
    // "Has no cover or ISBN" turned around is "has cover *and* ISBN".
    final list = _joined(
        names,
        kind == RuleKind.missing && negated
            ? l10n.smartShelfAnd
            : l10n.smartShelfOr);
    final n = number ?? 0;
    return switch (kind) {
      RuleKind.status => l10n.smartRuleStatus(not, list),
      RuleKind.genre => l10n.smartRuleGenre(not, list),
      RuleKind.author => l10n.smartRuleAuthor(not, list),
      RuleKind.series => l10n.smartRuleSeries(not, list),
      RuleKind.language => l10n.smartRuleLanguage(not, list),
      RuleKind.format => l10n.smartRuleFormat(not, list),
      RuleKind.shelf => l10n.smartRuleShelf(not, list),
      RuleKind.missing => l10n.smartRuleMissing(not, list),
      RuleKind.rating => compare == RuleCompare.atLeast
          ? l10n.smartRuleRatingAtLeast(n)
          : l10n.smartRuleRatingAtMost(n),
      RuleKind.pages => compare == RuleCompare.under
          ? l10n.smartRulePagesUnder(n)
          : l10n.smartRulePagesOver(n),
      RuleKind.year => switch (compare) {
          RuleCompare.before => l10n.smartRuleYearBefore('$n'),
          RuleCompare.after => l10n.smartRuleYearAfter('$n'),
          _ => l10n.smartRuleYearIn('$n'),
        },
      RuleKind.added => l10n.smartRuleAdded(not, n),
      RuleKind.finished => l10n.smartRuleFinished(not, n),
      RuleKind.everFinished => l10n.smartRuleEverFinished(not),
      RuleKind.onLoan => l10n.smartRuleOnLoan(not),
      RuleKind.title => l10n.smartRuleTitle(not, text!),
      RuleKind.search => l10n.smartRuleSearch(text!),
    };
  }
}

extension SmartSortL10n on SmartSort {
  String labelOf(L10n l10n) => switch (this) {
        SmartSort.title => l10n.smartSortTitle,
        SmartSort.author => l10n.smartSortAuthor,
        SmartSort.series => l10n.smartSortSeries,
        SmartSort.year => l10n.smartSortYear,
        SmartSort.yearNewest => l10n.smartSortYearNewest,
        SmartSort.addedNewest => l10n.smartSortAddedNewest,
        SmartSort.addedOldest => l10n.smartSortAddedOldest,
        SmartSort.finishedNewest => l10n.smartSortFinishedNewest,
        SmartSort.ratingHighest => l10n.smartSortRatingHighest,
        SmartSort.pagesFewest => l10n.smartSortPagesFewest,
        SmartSort.pagesMost => l10n.smartSortPagesMost,
      };
}
