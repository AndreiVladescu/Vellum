import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/library_repository.dart';
import 'day_detail_sheet.dart';
import 'duration_label.dart';
import 'goals_dialog.dart';
import 'heatmap_grid.dart';
import 'insights_charts.dart';
import 'insights_range.dart';
import 'insights_sections.dart';
import 'month_review_page.dart';
import 'year_review_page.dart';
import 'reading_goals.dart';
import 'insights_summary.dart';
import 'stats_queries.dart';
import '../settings/app_settings.dart';
import '../l10n/formats.dart';
import '../l10n/gen/app_localizations.dart';
import '../widgets/adaptive.dart';
import '../widgets/page_bar.dart';

/// Reading insights (plan 5 #19, plan 6 refresh).
///
/// Built from data the app was already collecting and discarding, and it never
/// leaves the device — unlike a cloud tracker, nothing here is uploaded, and
/// "Clear reading history" really does delete it.
///
/// One ruled page: bands separated by hairlines, no cards, and every action in
/// the bar along the top.
///
/// Charts are hand-drawn with `CustomPaint` rather than pulling in a charting
/// package: there are a handful of them, they follow the app's colour scheme,
/// and the dependency would outweigh the drawing. Every chart is a single
/// measure of magnitude (pages, minutes, days) in one hue — never a second
/// series competing for the same axis — so none of them needs a legend: the
/// section title already says what is plotted.
class InsightsPage extends StatefulWidget {
  const InsightsPage({
    super.key,
    required this.repository,
    required this.settings,
  });

  final LibraryRepository repository;

  /// Where the reading goals live (per device, like other preferences).
  final AppSettingsStore settings;

  @override
  State<InsightsPage> createState() => _InsightsPageState();
}

class _InsightsPageState extends State<InsightsPage> {
  /// What was read, and every range's figures worked out from it.
  late Future<_Loaded> _insights;
  late InsightsRange _range;

  /// Which figures are shown. Null until the sittings are in: a history with
  /// listening and no reading opens on Listening, anything else on Reading.
  bool? _listening;

  @override
  void initState() {
    super.initState();
    _range = widget.settings.insightsRange;
    _insights = _load();
  }

  void _setRange(InsightsRange range) {
    setState(() => _range = range);
    widget.settings.setInsightsRange(range);
  }

  Future<_Loaded> _load() async {
    final db = widget.repository.db;
    final all = await db.select(db.readingSessions).get();
    // Split once, here: every reading figure is made from `sessions`, which
    // holds reading sittings only, so a listening sitting cannot reach one.
    final sessions = <ReadingSession>[];
    final listening = <ReadingSession>[];
    for (final s in all) {
      (s.kind == 'read' ? sessions : listening).add(s);
    }
    final books = await db.select(db.books).get();
    final files = await db.select(db.bookFiles).get();
    final genresByBook = await widget.repository.watchGenresByBook().first;
    final formatsByBook = <String, List<String>>{};
    for (final file in files) {
      (formatsByBook[file.bookId] ??= []).add(file.format);
    }
    final copies = await db.select(db.physicalCopies).get();
    final input = InsightsInput(
      sessions: sessions,
      listening: listening,
      books: books,
      genresByBook: genresByBook,
      formatsByBook: formatsByBook,
      paperBooks: {for (final copy in copies) copy.bookId},
    );
    return (
      input: input,
      byRange: await InsightsSummary.forEveryRange(input, DateTime.now()),
    );
  }

  Future<void> _clearHistory() async {
    final l10n = L10n.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.insightsClearTitle),
        content: Text(l10n.insightsClearBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.insightsClearAction),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final removed =
        await SessionRecorder(widget.repository.db).clearAll();
    if (!mounted) return;
    setState(() => _insights = _load());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.insightsCleared(removed))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    // No app bar, so say here which colour the status bar icons should be.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: brightness == Brightness.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      // Around the whole Scaffold, because the bar depends on the data too.
      child: FutureBuilder<_Loaded>(
        future: _insights,
        builder: (context, snapshot) {
          final loaded = snapshot.data;
          final fetched = loaded?.input;
          final empty = fetched != null &&
              fetched.sessions.isEmpty &&
              fetched.listening.isEmpty &&
              ReadingStats.finishedPerMonth(fetched.books).isEmpty;
          final listening = fetched != null &&
              !empty &&
              (_listening ??
                  (fetched.sessions.isEmpty && fetched.listening.isNotEmpty));
          return Scaffold(
            body: PageWithBar(
              bar: _bar(
                context,
                hasData: fetched != null && !empty,
                hasListening: fetched?.listening.isNotEmpty ?? false,
                listening: listening,
              ),
              body: SafeArea(
                bottom: false,
                child: loaded == null
                    ? const Center(child: CircularProgressIndicator())
                    : LayoutBuilder(builder: (context, constraints) {
                        return _page(
                          context,
                          loaded.input,
                          loaded.byRange[_range]!,
                          width: constraints.maxWidth,
                          empty: empty,
                          listening: listening,
                        );
                      }),
              ),
            ),
          );
        },
      ),
    );
  }

  /// The page under the bar: the title, then bands split by hairlines.
  Widget _page(
    BuildContext context,
    InsightsInput fetched,
    InsightsSummary data, {
    required double width,
    required bool empty,
    required bool listening,
  }) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    // Large text needs the room as much as a small window does.
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final wide = width >= wideFrom && width / scale >= 700;
    final padding = readableInsets(
      context,
      EdgeInsets.fromLTRB(wide ? 48 : 16, wide ? 20 : 16, wide ? 48 : 16, 24),
      maxWidth: wide ? 1440 : readableWidth,
      available: width,
    );

    final title = Semantics(
      header: true,
      namesRoute: true,
      child: Text(l10n.insightsTitle, style: theme.textTheme.headlineLarge),
    );
    final showNote = !empty && !listening;
    final heading = Padding(
      padding: const EdgeInsets.only(bottom: 14),
      // Full width, so the note can sit at the far right; a Wrap drops it
      // under the title when the two don't fit side by side.
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: 24,
          children: [
            title,
            if (showNote) Text(l10n.insightsLocalOnly, style: mutedStyle(theme)),
          ],
        ),
      ),
    );

    if (empty) {
      return ListView(
        padding: padding,
        children: [
          heading,
          _emptyMessage(
            context,
            icon: Icons.insights_outlined,
            title: l10n.insightsEmptyTitle,
            body: l10n.insightsEmptyBody,
          ),
        ],
      );
    }

    final bands = listening
        ? _listeningBands(context, fetched, data.listen, width, wide)
        : _readingBands(context, fetched, data, width, wide);
    return ListView(
      padding: padding,
      children: [
        heading,
        for (final band in bands) ...[const Divider(height: 1), band],
        const Divider(height: 1),
        const SizedBox(height: 16),
        // What the range buttons in the bar do, and what ignores them.
        Text(
          l10n.insightsRangeNote(switch (_range) {
            InsightsRange.standard => 'default', // i18n-ignore
            InsightsRange.last30Days => 'last30', // i18n-ignore
            InsightsRange.thisYear => 'year', // i18n-ignore
            InsightsRange.allTime => 'all', // i18n-ignore
          }),
          style: mutedStyle(theme),
        ),
        Text(l10n.insightsRangeFixedNote, style: mutedStyle(theme)),
        if (listening) ...[
          const SizedBox(height: 8),
          Text(l10n.insightsListeningNote, style: mutedStyle(theme)),
        ],
      ],
    );
  }

  Widget _emptyMessage(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String body,
  }) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 8),
        child: Column(
          children: [
            Icon(icon, size: 48),
            const SizedBox(height: 12),
            Text(title, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(body, textAlign: TextAlign.center),
          ],
        ),
      );

  /// Parts side by side on a wide page, sharing the width in the given
  /// proportions; one under another, split by hairlines, on a narrow one. A
  /// null part leaves its column empty, so the others keep their places.
  Widget _band(bool wide, double gap, List<(int, Widget?)> parts) {
    const padding = EdgeInsets.symmetric(vertical: 18);
    if (wide) {
      return Padding(
        padding: padding,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < parts.length; i++) ...[
              if (i > 0) SizedBox(width: gap),
              Expanded(
                flex: parts[i].$1,
                child: parts[i].$2 ?? const SizedBox(),
              ),
            ],
          ],
        ),
      );
    }
    final present = [
      for (final part in parts)
        if (part.$2 != null) part.$2!,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < present.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          Padding(padding: padding, child: present[i]),
        ],
      ],
    );
  }

  Widget _figures(
    BuildContext context,
    List<Figure> figures,
    double width,
    bool wide,
  ) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final columns = !wide
        ? 2
        : width / scale >= figures.length * 125
            ? figures.length
            : 4;
    return FigureGrid(figures: figures, columns: columns);
  }

  List<Widget> _readingBands(
    BuildContext context,
    InsightsInput fetched,
    InsightsSummary data,
    double width,
    bool wide,
  ) {
    final l10n = L10n.of(context);
    final gap = width >= 1200 ? 72.0 : 32.0;
    final devices = _deviceList(
        context, l10n.insightsWhereYouRead, data.deviceSeries);
    final months = data.finishedPerMonth.isEmpty
        ? null
        : data.finishedMonthsNewestFirst;
    final mostInAMonth = months == null
        ? 1
        : months.map((e) => e.value).reduce((a, b) => a > b ? a : b);
    final genres = data.genreSplit.take(6).toList();
    final formats = data.formatSplit;

    final monthList = months == null
        ? null
        : InsightsSection(
            title: l10n.insightsBooksFinished,
            child: Column(
              children: [
                for (final entry in months)
                  BarListRow(
                    label: DateFormat.yMMMM(l10n.localeName).format(entry.key),
                    value: l10n.formatInt(entry.value),
                    fraction: entry.value / mostInAMonth,
                  ),
              ],
            ),
          );
    final formatList = formats.isEmpty
        ? null
        : InsightsSection(
            title: l10n.insightsPaperOrScreen,
            child: Column(
              children: [
                for (final slice in formats)
                  BarListRow(
                    label: _formatLabel(l10n, slice.format),
                    value: l10n.formatInt(slice.count),
                    fraction: slice.count / formats.first.count,
                  ),
              ],
            ),
          );

    return [
      _figures(
        context,
        [
          (
            label: l10n.insightsTimeReading,
            value: formatMinutes(l10n, data.totalMinutes),
            sub: null,
          ),
          (
            label: l10n.insightsPagesRead,
            value: l10n.formatInt(data.totalPages),
            sub: null,
          ),
          (
            label: l10n.insightsBooksFinished,
            value: l10n.formatInt(data.totalFinished),
            sub: null,
          ),
          (
            label: l10n.insightsPagesPerSession,
            value: l10n.formatInt(data.averagePages),
            sub: null,
          ),
          (
            label: l10n.insightsDaysRead,
            value: l10n.formatInt(data.readingDays.length),
            sub: null,
          ),
          (
            label: l10n.insightsCurrentStreak,
            value: l10n.insightsDaysShort(data.currentStreak),
            sub: null,
          ),
          (
            label: l10n.insightsLongestStreak,
            value: l10n.insightsDaysShort(data.longestStreak),
            sub: null,
          ),
          (
            label: l10n.insightsThisWeek,
            value: l10n.formatInt(data.thisWeekPages),
            sub: _weekDeltaLabel(l10n, data.thisWeekPages, data.lastWeekPages),
          ),
        ],
        width,
        wide,
      ),
      _band(wide, 56, [
        (
          930,
          _dayChart(
            context,
            title: switch (_range) {
              InsightsRange.thisYear => l10n.insightsPagesADayYear,
              InsightsRange.allTime => l10n.insightsPagesADayAll,
              _ => l10n.insightsPagesADay,
            },
            series: data.pagesSeries,
            formatValue: l10n.formatInt,
            best: data.best == null
                ? null
                : l10n.insightsBestDayInline(
                    l10n.insightsBestDay(data.best!.pages),
                    l10n.insightsBestDayDate(data.best!.day),
                  ),
          ),
        ),
        (
          358,
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Goals(
                settings: widget.settings,
                books: fetched.books,
                minutesPerDay: data.allMinutesPerDay,
              ),
              if (devices != null) ...[const SizedBox(height: 24), devices],
            ],
          ),
        ),
      ]),
      _band(wide, gap, [
        (
          400,
          _hourChart(
            context,
            title: l10n.insightsWhenYouRead,
            subtitle: l10n.insightsWhenYouReadSub,
            minutesByHour: data.hourSeries,
          ),
        ),
        (
          360,
          _heatmap(
            context,
            fetched,
            wide: wide,
            title: l10n.insightsReadingDays,
            series: data.heatmapSeries,
            minutes: data.allMinutesPerDay,
            pages: data.allPagesPerDay,
          ),
        ),
        (
          440,
          genres.isEmpty
              ? null
              : InsightsSection(
                  title: l10n.insightsWhatYouFinish,
                  subtitle: l10n.insightsWhatYouFinishSub,
                  child: Column(
                    children: [
                      for (final slice in genres)
                        BarListRow(
                          label: slice.genre,
                          value: l10n.formatInt(slice.count),
                          fraction: slice.count / genres.first.count,
                        ),
                    ],
                  ),
                ),
        ),
      ]),
      if (monthList != null || formatList != null)
        _band(wide, gap, [(400, monthList), (360, formatList), (440, null)]),
    ];
  }

  /// The Listening view: the time-based figures over listening sittings.
  /// Pages, goals and the page-based charts have no meaning here, and *books
  /// finished* counts only the finishes that were listened to.
  List<Widget> _listeningBands(
    BuildContext context,
    InsightsInput fetched,
    ListeningFigures data,
    double width,
    bool wide,
  ) {
    final l10n = L10n.of(context);
    if (data.isEmpty) {
      return [
        _emptyMessage(
          context,
          icon: Icons.headphones_outlined,
          title: l10n.insightsListeningEmptyTitle,
          body: l10n.insightsListeningEmptyBody,
        ),
      ];
    }
    final gap = width >= 1200 ? 72.0 : 32.0;
    final devices = _deviceList(
        context, l10n.insightsWhereYouListen, data.deviceSeries);
    return [
      _figures(
        context,
        [
          (
            label: l10n.insightsTimeListening,
            value: formatMinutes(l10n, data.totalMinutes),
            sub: null,
          ),
          (
            label: l10n.insightsListeningSittings,
            value: l10n.formatInt(data.sittings),
            sub: null,
          ),
          (
            label: l10n.insightsListenedFinished,
            value: l10n.formatInt(data.finished.length),
            sub: null,
          ),
          (
            label: l10n.insightsDaysListened,
            value: l10n.formatInt(data.days.length),
            sub: null,
          ),
          (
            label: l10n.insightsCurrentStreak,
            value: l10n.insightsDaysShort(data.currentStreak),
            sub: null,
          ),
          (
            label: l10n.insightsLongestStreak,
            value: l10n.insightsDaysShort(data.longestStreak),
            sub: null,
          ),
          (
            label: l10n.insightsListenedThisWeek,
            value: formatMinutes(l10n, data.thisWeekMinutes),
            sub: l10n.insightsListenedLastWeek(
                formatMinutes(l10n, data.lastWeekMinutes)),
          ),
        ],
        width,
        wide,
      ),
      _band(wide, 56, [
        (
          930,
          _dayChart(
            context,
            title: l10n.insightsMinutesListenedADay,
            series: data.minutesSeries,
            formatValue: (v) => formatMinutes(l10n, v),
            minutes: true,
          ),
        ),
        // With one device there is nothing to put beside the chart.
        if (devices != null) (358, devices),
      ]),
      _band(wide, gap, [
        (
          400,
          _hourChart(
            context,
            title: l10n.insightsWhenYouListen,
            subtitle: l10n.insightsWhenYouListenSub,
            minutesByHour: data.hourSeries,
          ),
        ),
        (
          360,
          _heatmap(
            context,
            fetched,
            wide: wide,
            listening: true,
            title: l10n.insightsListeningDays,
            series: data.heatmapSeries,
            minutes: data.allMinutesPerDay,
          ),
        ),
        (440, null),
      ]),
    ];
  }

  Widget _dayChart(
    BuildContext context, {
    required String title,
    required List<({DateTime day, int value})> series,
    required String Function(int) formatValue,
    bool minutes = false,
    String? best,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // A Wrap drops the best day onto its own line when both don't fit.
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 16,
          children: [
            SectionHeading(title),
            if (best != null) Text(best, style: mutedStyle(theme)),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 260,
          child: CustomPaint(
            painter: DayBarsPainter(
              series: series,
              color: theme.colorScheme.primary,
              grid: theme.colorScheme.outlineVariant,
              labelStyle: theme.textTheme.bodySmall!.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontFeatures: tabularFigures,
              ),
              textScaler: MediaQuery.textScalerOf(context),
              locale: L10n.of(context).localeName,
              formatValue: formatValue,
              minutes: minutes,
            ),
            child: const SizedBox.expand(),
          ),
        ),
      ],
    );
  }

  Widget _hourChart(
    BuildContext context, {
    required String title,
    required String subtitle,
    required List<int> minutesByHour,
  }) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return InsightsSection(
      title: title,
      subtitle: subtitle,
      child: SizedBox(
        height: 130,
        child: CustomPaint(
          painter: HourBarsPainter(
            minutesByHour: minutesByHour,
            color: theme.colorScheme.primary,
            empty: theme.colorScheme.surfaceContainerHighest,
            labelStyle: theme.textTheme.bodySmall!
                .copyWith(color: theme.colorScheme.onSurfaceVariant),
            textScaler: MediaQuery.textScalerOf(context),
            quarterNames: [
              l10n.insightsHourMidnight,
              l10n.insightsHourSix,
              l10n.insightsHourNoon,
              l10n.insightsHourEighteen,
            ],
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }

  /// The 12-week map. Each day opens what was read or heard on it.
  Widget _heatmap(
    BuildContext context,
    InsightsInput fetched, {
    required bool wide,
    required String title,
    required List<({DateTime day, int value})> series,
    required Map<DateTime, int> minutes,
    Map<DateTime, int> pages = const {},
    bool listening = false,
  }) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return InsightsSection(
      title: title,
      subtitle: l10n.insightsReadingDaysHint,
      child: HeatmapGrid(
        cells: [
          for (final d in series)
            heatmapCellFor(
              l10n,
              d.day,
              minutes: minutes,
              pages: pages,
              listening: listening,
            ),
        ],
        rows: 7,
        columns: 12,
        rowMajor: false,
        maxCell: wide ? 30 : 28,
        // Flat beside the hour chart; square under a thumb.
        maxCellHeight: wide ? 18 : null,
        startAtEnd: true,
        color: theme.colorScheme.primary,
        empty: theme.colorScheme.surfaceContainerHighest,
        onColor: theme.colorScheme.onPrimary,
        textColor: theme.colorScheme.onSurface,
        focusColor: theme.colorScheme.tertiary,
        semanticsLabel: title,
        onDayTap: (day) => showDayDetailSheet(
          context,
          day: day,
          sessions: listening ? fetched.listening : fetched.sessions,
          books: fetched.books,
          listening: listening,
          onOpenBook: (book) => openBookDetail(
            context,
            repository: widget.repository,
            settings: widget.settings,
            book: book,
          ),
        ),
      ),
    );
  }

  /// Time per device, or null for a single device: no breakdown of one.
  Widget? _deviceList(
    BuildContext context,
    String title,
    List<({String device, int minutes})> series,
  ) {
    if (series.length < 2) return null;
    final l10n = L10n.of(context);
    return InsightsSection(
      title: title,
      child: Column(
        children: [
          for (final d in series)
            BarListRow(
              label: d.device == ReadingStats.unknownDevice
                  ? l10n.insightsUnknownDevice
                  : d.device,
              value: formatMinutes(l10n, d.minutes),
              fraction: d.minutes / series.first.minutes,
            ),
        ],
      ),
    );
  }

  void _openMonthReview() =>
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => MonthReviewPage(
          repository: widget.repository,
          settings: widget.settings,
        ),
      ));

  void _openYearReview() => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => YearReviewPage(
          repository: widget.repository,
          settings: widget.settings,
        ),
      ));

  /// Back, what is shown and over how long; the rarer actions at the right.
  Widget _bar(
    BuildContext context, {
    required bool hasData,
    required bool hasListening,
    required bool listening,
  }) {
    final l10n = L10n.of(context);
    final ranges = {
      InsightsRange.standard: l10n.insightsRangeDefault,
      InsightsRange.last30Days: l10n.insightsRangeLast30,
      InsightsRange.thisYear: l10n.insightsRangeYear,
      InsightsRange.allTime: l10n.insightsRangeAll,
    };
    final showMode = hasData && (hasListening || listening);
    final actions = [
      if (hasData && !listening) ...[
        (
          icon: Icons.calendar_month_outlined,
          label: l10n.insightsMonthEntryTitle,
          tooltip: l10n.insightsMonthEntrySub,
          run: _openMonthReview,
        ),
        (
          icon: Icons.auto_awesome_outlined,
          label: l10n.yearEntryTitle,
          tooltip: l10n.yearEntrySub,
          run: _openYearReview,
        ),
      ],
      (
        icon: Icons.delete_sweep_outlined,
        label: l10n.insightsClearHistory,
        tooltip: l10n.insightsClearTooltip,
        run: _clearHistory,
      ),
    ];

    return LayoutBuilder(builder: (context, constraints) {
      final narrow = constraints.maxWidth < wideFrom;

      // Would everything fit in one row? Measured, because it depends on the
      // language and the text size as much as on the window.
      final scaler = MediaQuery.textScalerOf(context);
      final style = Theme.of(context).textTheme.labelLarge;
      double textWidth(String text) => (TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: TextDirection.ltr,
            textScaler: scaler,
          )..layout())
              .width;
      // The constants are the icons, paddings and separators around the words.
      var needed = 16 + 24 + textWidth(l10n.shelfTab) + 28;
      if (showMode) {
        needed += 17 +
            textWidth(l10n.insightsModeReading) +
            textWidth(l10n.insightsModeListening) +
            96;
      }
      if (hasData) {
        needed += 17;
        for (final label in ranges.values) {
          needed += textWidth(label) + 28;
        }
      }
      for (final action in actions) {
        needed += textWidth(action.label) + 48;
      }
      final inline = !narrow && needed <= constraints.maxWidth;

      return PageBar(
        trailing: [
          if (inline)
            for (final action in actions)
              BarAction(
                icon: action.icon,
                label: action.label,
                tooltip: action.tooltip,
                onPressed: action.run,
              )
          else if (actions.length == 1)
            BarAction(
              icon: actions.single.icon,
              label: actions.single.label,
              tooltip: actions.single.tooltip,
              compact: true,
              onPressed: actions.single.run,
            )
          else
            PopupMenuButton<VoidCallback>(
              icon: const Icon(Icons.more_vert),
              onSelected: (run) => run(),
              itemBuilder: (_) => [
                for (final action in actions)
                  PopupMenuItem(
                    value: action.run,
                    child: Row(
                      children: [
                        Icon(action.icon, size: 20),
                        const SizedBox(width: 12),
                        Flexible(child: Text(action.label)),
                      ],
                    ),
                  ),
              ],
            ),
        ],
        children: [
          BarAction(
            icon: Icons.arrow_back,
            label: l10n.shelfTab,
            tooltip: l10n.insightsBackToShelf,
            compact: narrow,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          if (showMode) ...[
            const BarSeparator(),
            Semantics(
              container: true,
              explicitChildNodes: true,
              label: l10n.insightsModeLabel,
              child: Row(
                children: [
                  BarAction(
                    icon: Icons.menu_book_outlined,
                    label: l10n.insightsModeReading,
                    selected: !listening,
                    onPressed: () => setState(() => _listening = false),
                  ),
                  BarAction(
                    icon: Icons.headphones_outlined,
                    label: l10n.insightsModeListening,
                    selected: listening,
                    onPressed: () => setState(() => _listening = true),
                  ),
                ],
              ),
            ),
          ],
          if (hasData) ...[
            const BarSeparator(),
            Semantics(
              container: true,
              explicitChildNodes: true,
              label: l10n.insightsRangeLabel,
              child: Row(
                children: [
                  for (final entry in ranges.entries)
                    _RangeChoice(
                      label: entry.value,
                      selected: _range == entry.key,
                      onSelected: () => _setRange(entry.key),
                    ),
                ],
              ),
            ),
          ],
        ],
      );
    });
  }
}

/// One range button. A chip made to look like the rest of the bar: it is at
/// least 48 high and tells a screen reader whether it is the chosen one.
/// (BarAction always has an icon, and these have none.)
class _RangeChoice extends StatelessWidget {
  const _RangeChoice({
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: ChoiceChip(
        label: Text(label),
        labelStyle: theme.textTheme.labelLarge?.copyWith(
          color: selected ? scheme.onSecondaryContainer : scheme.onSurface,
        ),
        selected: selected,
        onSelected: (_) => onSelected(),
        showCheckmark: false,
        side: BorderSide.none,
        // The bar's own colour rather than transparent: a chip stands on a
        // surface of its own, which would show through as the page colour.
        color: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected)
                ? scheme.secondaryContainer
                : scheme.surfaceContainerLow),
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
      ),
    );
  }
}

typedef _Loaded = ({
  InsightsInput input,
  Map<InsightsRange, InsightsSummary> byRange,
});

String _formatLabel(L10n l10n, String format) =>
    switch (format.toLowerCase()) {
      ReadingStats.onPaper => l10n.libraryStatsFormatPhysical,
      ReadingStats.noCopy => l10n.libraryStatsFormatNone,
      'pdf' => 'PDF',
      'epub' => 'EPUB',
      _ => format,
    };

/// What goes under the "This week" tile — a plain comparison, not a verdict:
/// this is a personal record, not a target to have missed.
String _weekDeltaLabel(L10n l10n, int thisWeek, int lastWeek) {
  if (lastWeek == 0) {
    return thisWeek == 0 ? l10n.insightsWeekVs : l10n.insightsWeekUpFromZero;
  }
  final delta = thisWeek - lastWeek;
  if (delta == 0) return l10n.insightsWeekSame;
  final sign = delta > 0 ? '+' : '';
  return l10n.insightsWeekDelta('$sign$delta');
}

/// The reading goals (v1.3.1): both optional, off until the reader sets one.
///
/// Listens to the settings store so a change made in the dialog redraws them
/// at once. The wording is neutral on purpose: "behind" is a fact about the
/// calendar, not a reprimand, and a goal that is off says nothing at all.
class _Goals extends StatelessWidget {
  const _Goals({
    required this.settings,
    required this.books,
    required this.minutesPerDay,
  });

  final AppSettingsStore settings;
  final List<Book> books;
  final Map<DateTime, int> minutesPerDay;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final bookGoal = settings.readingGoalBooks;
        final minuteGoal = settings.readingGoalMinutes;
        final now = DateTime.now();
        // The edit button lies over the top corner: as a row beside the
        // heading it would be 48 high and push everything under it down.
        return Stack(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 44),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SectionHeading(l10n.insightsGoalsTitle),
                  const SizedBox(height: 6),
                  if (bookGoal == null && minuteGoal == null) ...[
                    Text(l10n.insightsGoalsEmpty, style: mutedStyle(theme)),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.add),
                      label: Text(l10n.insightsGoalsSetAction),
                      onPressed: () => showGoalsDialog(context, settings),
                    ),
                  ],
                  if (bookGoal != null) _yearGoal(context, l10n, bookGoal, now),
                  if (bookGoal != null && minuteGoal != null)
                    const SizedBox(height: 16),
                  if (minuteGoal != null)
                    _dayGoal(context, l10n, minuteGoal, now),
                ],
              ),
            ),
            PositionedDirectional(
              top: 0,
              end: 0,
              child: IconButton(
                icon: const Icon(Icons.edit_outlined),
                tooltip: l10n.insightsGoalsEditTooltip,
                onPressed: () => showGoalsDialog(context, settings),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _yearGoal(BuildContext context, L10n l10n, int target, DateTime now) {
    final finished = ReadingGoals.finishedInYear(books, now.year);
    final pace = ReadingGoals.yearPace(
        finished: finished, target: target, today: now);
    final progress = l10n.insightsGoalBooksProgress(finished, target);
    final status = pace.reached
        ? l10n.insightsGoalBooksReached
        : pace.difference == 0
            ? l10n.insightsGoalBooksOnPace
            : pace.difference > 0
                ? l10n.insightsGoalBooksAhead(pace.difference)
                : l10n.insightsGoalBooksBehind(-pace.difference);
    return _GoalRow(
      title: l10n.insightsGoalBooksTitle('${now.year}'), // i18n-ignore
      progressText: progress,
      fraction: finished / target,
      status: status,
    );
  }

  Widget _dayGoal(BuildContext context, L10n l10n, int target, DateTime now) {
    final today = ReadingGoals.minutesToday(minutesPerDay, now);
    final met = ReadingGoals.daysMet(minutesPerDay, target: target, today: now);
    return _GoalRow(
      title: l10n.insightsGoalMinutesTitle,
      progressText: l10n.insightsGoalMinutesProgress(
        formatMinutes(l10n, today),
        formatMinutes(l10n, target),
      ),
      fraction: today / target,
      status: l10n.insightsGoalMinutesDays(met),
    );
  }
}

/// One goal: a title, a drawn bar with a spoken label, and a line of status.
class _GoalRow extends StatelessWidget {
  const _GoalRow({
    required this.title,
    required this.progressText,
    required this.fraction,
    required this.status,
  });

  final String title;
  final String progressText;
  final double fraction;
  final String status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: theme.textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(
          progressText,
          style: theme.textTheme.titleLarge
              ?.copyWith(fontFeatures: tabularFigures),
        ),
        const SizedBox(height: 8),
        // A bar alone says nothing to a screen reader, so it carries the same
        // sentence the text above shows.
        Semantics(
          label: progressText,
          child: ExcludeSemantics(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: fraction.clamp(0.0, 1.0),
                minHeight: 8,
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          status,
          style: mutedStyle(theme),
        ),
      ],
    );
  }
}
