// Reader comfort settings (plan 5 #23). These are the app's only preferences
// that deliberately do *not* follow the system text scale — they set the book's
// type, not the UI's — so the clamps and the persistence are what matter.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/reader/night_mode.dart';
import 'package:vellum/reader/reader_settings.dart';
import 'package:vellum/reader/reader_settings_sheet.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('defaults are the comfortable ones, not the extremes', () async {
    final settings = await ReaderSettings.load();
    expect(settings.theme, ReaderTheme.light);
    expect(settings.font, ReaderFont.serif);
    expect(settings.fontSize, 17.0);
    expect(settings.lineHeight, 1.5);
    expect(settings.measure, 720.0);
    // Fit *page*: opening a book should show you the page. Fitting the width
    // arrives zoomed into the top third with no clue how much is missing —
    // reported from Windows as "it opens zoomed in" (issue #10 item 1).
    expect(settings.pdfFit, PdfFit.page);
    expect(settings.pdfPages, PdfPages.one);
    expect(settings.pdfFirstPageIsCover, true);
    expect(settings.nightMode, false);
    expect(settings.immersive, false);
  });

  test('every setting round-trips through preferences', () async {
    final settings = await ReaderSettings.load();
    await settings.setTheme(ReaderTheme.sepia);
    await settings.setFont(ReaderFont.sans);
    await settings.setFontSize(21);
    await settings.setLineHeight(1.8);
    await settings.setMeasure(900);
    await settings.setPdfFit(PdfFit.width);
    await settings.setPdfPages(PdfPages.auto);
    await settings.setPdfFirstPageIsCover(false);
    await settings.setNightMode(true);
    await settings.setImmersive(true);
    await settings.setAutoPageSeconds(12.5);

    // A second load is the next launch.
    final reloaded = await ReaderSettings.load();
    expect(reloaded.theme, ReaderTheme.sepia);
    expect(reloaded.font, ReaderFont.sans);
    expect(reloaded.fontSize, 21);
    expect(reloaded.lineHeight, 1.8);
    expect(reloaded.measure, 900);
    expect(reloaded.pdfFit, PdfFit.width);
    expect(reloaded.pdfPages, PdfPages.auto);
    expect(reloaded.pdfFirstPageIsCover, false);
    expect(reloaded.nightMode, true);
    expect(reloaded.immersive, true);
    expect(reloaded.autoPageSeconds, 12.5);
  });

  test('out-of-range values are clamped, not stored as given', () async {
    final settings = await ReaderSettings.load();
    await settings.setFontSize(500);
    await settings.setLineHeight(0);
    await settings.setMeasure(10);

    expect(settings.fontSize, ReaderSettings.maxFontSize);
    expect(settings.lineHeight, ReaderSettings.minLineHeight);
    expect(settings.measure, ReaderSettings.minMeasure);
    // And the clamp survives a reload — the bad value never reached storage.
    final reloaded = await ReaderSettings.load();
    expect(reloaded.fontSize, ReaderSettings.maxFontSize);
  });

  test('a value stored by an older/newer build is clamped on read', () async {
    SharedPreferences.setMockInitialValues({
      'reader.fontSize': 999.0,
      'reader.measure': 1.0,
      'reader.theme': 'a-theme-that-no-longer-exists',
    });
    final settings = await ReaderSettings.load();
    expect(settings.fontSize, ReaderSettings.maxFontSize);
    expect(settings.measure, ReaderSettings.minMeasure);
    expect(settings.theme, ReaderTheme.light, reason: 'unknown falls back');
  });

  test('changing a setting notifies, so an open reader restyles', () async {
    final settings = await ReaderSettings.load();
    var notifications = 0;
    settings.addListener(() => notifications++);
    await settings.setTheme(ReaderTheme.sepia);
    await settings.setFontSize(20);
    expect(notifications, 2);
  });

  test('bodyTextStyle reflects the current settings and theme', () async {
    final settings = await ReaderSettings.load();
    await settings.setTheme(ReaderTheme.grey);
    await settings.setFont(ReaderFont.mono);
    await settings.setFontSize(19);
    await settings.setLineHeight(1.7);

    final style = settings.bodyTextStyle();
    expect(style.fontFamily, 'monospace');
    expect(style.fontSize, 19);
    expect(style.height, 1.7);
    expect(style.color, ReaderTheme.grey.foreground);
  });

  test('every theme is legible — background and foreground really differ', () {
    // Cheap guard against a future palette tweak producing dark-on-dark.
    // Over `values`, not `choices`: night mode's palette has to pass too.
    for (final theme in ReaderTheme.values) {
      final delta =
          (theme.background.computeLuminance() - theme.foreground.computeLuminance())
              .abs();
      expect(delta, greaterThan(0.4), reason: '${theme.label} has poor contrast');
    }
  });

  test('the dark-pages matrix inverts the paper and drains the colour', () {
    // Stated as arithmetic: white must come out near black, black near white,
    // and a saturated colour must come out near grey — the point of draining it
    // is that a photograph reads as a photograph instead of as a negative.
    double channel(int row, List<double> rgb) =>
        nightModeMatrix[row * 5 + 0] * rgb[0] +
        nightModeMatrix[row * 5 + 1] * rgb[1] +
        nightModeMatrix[row * 5 + 2] * rgb[2] +
        nightModeMatrix[row * 5 + 4];

    final white = [255.0, 255.0, 255.0];
    final black = [0.0, 0.0, 0.0];
    expect(channel(0, white), lessThan(40), reason: 'paper goes dark');
    expect(channel(0, black), greaterThan(200), reason: 'ink goes light');

    // A strong red comes out as a grey: the three channels end up close
    // together, and the residual tilt is still in the direction inversion
    // implies (red in, cyan-ish out) rather than an arbitrary hue shift.
    final red = [220.0, 20.0, 20.0];
    final out = [channel(0, red), channel(1, red), channel(2, red)];
    final spread = out.reduce((a, b) => a > b ? a : b) -
        out.reduce((a, b) => a < b ? a : b);
    expect(spread, lessThan(30),
        reason: 'a saturated colour lands within 12% of neutral grey');
    expect(out[0], lessThan(out[1]), reason: 'what tilt remains is an inversion');
  });

  test('only the dark palette counts as a dark page', () {
    // What decides whether a book's own colours are stripped out of its markup.
    expect(ReaderTheme.dark.isDark, isTrue);
    for (final theme in ReaderTheme.choices) {
      expect(theme.isDark, isFalse, reason: '${theme.label} is a light page');
    }
  });

  test('Dark is not offered as a page colour — night mode is where it lives', () {
    expect(ReaderTheme.choices, isNot(contains(ReaderTheme.dark)));
    expect(ReaderTheme.choices, hasLength(3));
  });

  test('someone already on the Dark page colour is moved to night mode', () async {
    // Without this they would fall through to Light: a reader who set a dark
    // page opening their book to a white one.
    SharedPreferences.setMockInitialValues({'reader.theme': 'dark'});
    final settings = await ReaderSettings.load();
    expect(settings.nightMode, isTrue);
    expect(settings.effectiveTheme, ReaderTheme.dark);
    // And the stale choice is gone, so turning night mode off lands on Light
    // rather than silently back on a colour that is no longer offered.
    expect(settings.theme, ReaderTheme.light);
  });

  test('a page colour that is still offered is left alone', () async {
    SharedPreferences.setMockInitialValues({'reader.theme': 'sepia'});
    final settings = await ReaderSettings.load();
    expect(settings.nightMode, isFalse);
    expect(settings.theme, ReaderTheme.sepia);
  });

  test('night mode overrides the page colour rather than fighting it', () async {
    final settings = await ReaderSettings.load();
    await settings.setTheme(ReaderTheme.sepia);
    expect(settings.effectiveTheme, ReaderTheme.sepia);
    await settings.setNightMode(true);
    expect(settings.effectiveTheme, ReaderTheme.dark,
        reason: 'sepia-at-night means nothing');
    expect(settings.theme, ReaderTheme.sepia,
        reason: 'the choice is remembered for when dark pages go off again');
  });

  test('the picture filter removes colour without touching white type', () {
    double channel(int row, List<double> rgb) =>
        greyImageMatrix[row * 5 + 0] * rgb[0] +
        greyImageMatrix[row * 5 + 1] * rgb[1] +
        greyImageMatrix[row * 5 + 2] * rgb[2] +
        greyImageMatrix[row * 5 + 4];

    final green = [40.0, 200.0, 60.0];
    final out = [channel(0, green), channel(1, green), channel(2, green)];
    expect(out[0], closeTo(out[1], 0.01));
    expect(out[1], closeTo(out[2], 0.01), reason: 'all colour is gone');
    expect(out[0], lessThan(200), reason: 'and it is dimmed a little');
  });

  testWidgets('the sheet shows only the controls that apply to the format',
      (tester) async {
    late ReaderSettings settings;
    await tester.runAsync(() async => settings = await ReaderSettings.load());

    // EPUB: typography, no PDF options.
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: ReaderSettingsSheet(
          settings: settings,
          showTypography: true,
          showPdfOptions: false,
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('Typeface'), findsOneWidget);
    expect(find.text('Text size'), findsOneWidget);
    expect(find.text('Night mode'), findsOneWidget,
        reason: 'night mode applies to both formats');

    // PDF: fit and night mode, no typography (a rendered page can't reflow).
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: ReaderSettingsSheet(
          settings: settings,
          showTypography: false,
          showPdfOptions: true,
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('Typeface'), findsNothing);
    expect(find.text('Night mode'), findsOneWidget);
    expect(find.text('Page fit'), findsOneWidget);
    // The shared row is present either way.
    expect(find.text('Hide controls while reading'), findsOneWidget);
  });

  testWidgets('picking a theme in the sheet persists it', (tester) async {
    late ReaderSettings settings;
    await tester.runAsync(() async => settings = await ReaderSettings.load());
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: ReaderSettingsSheet(
          settings: settings,
          showTypography: true,
          showPdfOptions: false,
        ),
      ),
    ));
    await tester.pump();

    await tester.tap(find.text('Sepia'));
    await tester.pump();

    expect(settings.theme, ReaderTheme.sepia);
  });
}
