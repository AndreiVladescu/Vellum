// The text size, line spacing and line length rows on a 360 px phone: beside
// their slider while the words fit there, above it when they don't, and never
// broken a word or a digit at a time.
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/reader/reader_settings.dart';
import 'package:vellum/reader/reader_settings_sheet.dart';

void main() {
  // Real glyph widths: whether a label fits is the question, and the test
  // font's square letters would answer it wrongly.
  setUpAll(() async {
    final root = Platform.environment['FLUTTER_ROOT']!;
    final loader = FontLoader('Roboto');
    for (final weight in ['Regular', 'Medium']) {
      final file = File(
          '$root/bin/cache/artifacts/material_fonts/Roboto-$weight.ttf');
      loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
    }
    await loader.load();
  });

  for (final locale in const [Locale('en'), Locale('ro')]) {
    for (final scale in [1.0, 1.3, 2.0, 3.0]) {
      testWidgets('[$locale] slider rows at ${scale}x', (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 3000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        late ReaderSettings settings;
        await tester.runAsync(() async => settings = await ReaderSettings.load());
        await tester.pumpWidget(MaterialApp(
          locale: locale,
          theme: ThemeData(fontFamily: 'Roboto'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: ReaderSettingsSheet(
              settings: settings,
              showTypography: true,
              showPdfOptions: false,
            ),
          ),
        ));
        await tester.pump();

        final l10n = lookupL10n(locale);
        final rows = [
          (l10n.readerSettingsTextSize, '17'),
          (l10n.readerSettingsLineSpacing, l10n.localeName == 'ro' ? '1,50' : '1.50'),
          (l10n.readerSettingsLineLength, '720'),
        ];
        final sliders = find.byType(Slider);
        for (final (i, (label, value)) in rows.indexed) {
          final slider = tester.getRect(sliders.at(i));
          for (final words in [label, value]) {
            final text = find.text(words);
            final paragraph = tester.renderObject<RenderParagraph>(
                find.descendant(of: text, matching: find.byType(RichText)));
            final lines = {
              for (final box in paragraph.getBoxesForSelection(TextSelection(
                  baseOffset: 0, extentOffset: words.length)))
                box.top,
            };
            // Only a label wider than the whole sheet may take a second line.
            final whole = paragraph.getMaxIntrinsicWidth(double.infinity) > 328;
            expect(lines, hasLength(lessThanOrEqualTo(whole ? 2 : 1)),
                reason: '"$words" is broken up');
            final rect = tester.getRect(text);
            // The Romanian "Spațiere între rânduri" is too long to sit beside
            // a slider even at the normal size.
            if (scale == 1 && locale.languageCode == 'en') {
              expect(rect.center.dy, closeTo(slider.center.dy, 1),
                  reason: '"$words" is beside its slider');
            } else if (scale >= 2) {
              expect(rect.bottom, lessThanOrEqualTo(slider.top + 0.5),
                  reason: '"$words" is above its slider');
            }
          }
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
