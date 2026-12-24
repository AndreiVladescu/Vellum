// The designed themes (Vellum, Dusk, Spore) and the title typefaces: which one
// an install gets, that picking a colour and picking a theme exclude each
// other, and that every palette stays readable.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/settings/app_look.dart';
import 'package:vellum/settings/app_settings.dart';
import 'package:vellum/settings/appearance.dart';
import 'package:vellum/settings/font_licences.dart';
import 'package:vellum/settings/wallpaper.dart';

void main() {
  Future<AppSettingsStore> store([Map<String, Object> initial = const {}]) {
    SharedPreferences.setMockInitialValues(initial);
    return AppSettingsStore.load();
  }

  group('which theme', () {
    test('nothing chosen gives Vellum with the serif', () async {
      final s = await store();
      expect(s.look, AppLook.vellum);
      expect(s.titleFace, TitleFace.serif);
      expect(s.wallpaper, Wallpaper.matched);
    });

    test('a colour picked before the themes existed is kept', () async {
      final preset = await store({'settings.seedColor': 'ink'});
      expect(preset.look, isNull);
      expect(preset.seedPreset, SeedPreset.ink);
      expect(preset.titleFace, TitleFace.sans, reason: 'titles as they were');

      final dynamic = await store({'settings.useDynamicColor': true});
      expect(dynamic.look, isNull);
    });

    test('a wallpaper picked before is kept', () async {
      final s = await store({'settings.wallpaper': 'fern'});
      expect(s.wallpaper, Wallpaper.fern);
    });

    test('every theme and typeface round-trips', () async {
      final s = await store();
      for (final look in AppLook.values) {
        await s.setLook(look);
        expect((await AppSettingsStore.load()).look, look);
      }
      for (final face in TitleFace.values) {
        await s.setTitleFace(face);
        expect((await AppSettingsStore.load()).titleFace, face);
      }
    });

    test('a theme and a colour replace each other', () async {
      final s = await store({'settings.useDynamicColor': true});
      await s.setLook(AppLook.dusk);
      expect(s.look, AppLook.dusk);
      expect(s.useDynamicColor, isFalse);

      await s.setSeedPreset(SeedPreset.leather);
      expect(s.look, isNull);
      await s.setLook(AppLook.spore);
      await s.setCustomSeed(const Color(0xFF123456));
      expect(s.look, isNull);
      await s.setLook(AppLook.spore);
      await s.setUseDynamicColor(true);
      expect(s.look, isNull);
    });

    test('an unknown stored theme falls back rather than throwing', () async {
      final s = await store({
        'settings.look': 'gone',
        'settings.titleFace': 'gone',
      });
      expect(s.look, AppLook.fallback);
      expect(s.titleFace, TitleFace.serif);
    });
  });

  group('themes', () {
    test('a theme wins over the seed and over system colours', () {
      final system = ColorScheme.fromSeed(seedColor: const Color(0xFF00A5FF));
      final themes = vellumThemes(
        seed: SeedPreset.leather.color,
        look: AppLook.dusk,
        dynamicLight: system,
        dynamicDark: system,
        useDynamic: true,
      );
      expect(themes.light.colorScheme.primary, AppLook.dusk.light.accent);
      expect(themes.dark.colorScheme.surface, AppLook.dusk.dark.paper);
      expect(themes.dark.colorScheme.brightness, Brightness.dark);
    });

    test('the title typeface touches headlines and nothing smaller', () {
      for (final look in [null, ...AppLook.values]) {
        ThemeData themed(TitleFace face) => vellumThemes(
              seed: SeedPreset.leather.color,
              look: look,
              title: face,
            ).light;
        final black = themed(TitleFace.blackletter).textTheme;
        expect(black.headlineSmall!.fontFamily, 'Grenze Gotisch');
        expect(black.headlineSmall!.fontSize, greaterThanOrEqualTo(30));
        expect(themed(TitleFace.serif).textTheme.headlineSmall!.fontFamily,
            'Young Serif');
        expect(black.titleLarge!.fontFamily,
            themed(TitleFace.sans).textTheme.titleLarge!.fontFamily);
        expect(black.labelLarge!.fontFamily, isNot('Grenze Gotisch'));
      }
    });

    double contrast(Color a, Color b) {
      final x = a.computeLuminance(), y = b.computeLuminance();
      return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
    }

    for (final look in AppLook.values) {
      for (final brightness in Brightness.values) {
        test('${look.name} ${brightness.name} is readable', () {
          final p = look.paletteFor(brightness);
          for (final (name, text, ground) in [
            for (final (n, g) in [
              ('paper', p.paper),
              ('raised', p.raised),
              ('well', p.well),
              ('wall', p.wallBottom),
            ]) ...[
              ('ink on $n', p.ink, g),
              ('muted on $n', p.muted, g),
              ('accent on $n', p.accent, g),
            ],
            ('onAccent', p.onAccent, p.accent),
            ('onSoft', p.onSoft, p.soft),
          ]) {
            expect(contrast(text, ground), greaterThanOrEqualTo(4.5),
                reason: name);
          }
          // Shapes drawn on each other: the year card's bars, the avatar on
          // the menu's header. Once the same colour, and so invisible.
          final s = p.toScheme(brightness);
          expect(contrast(s.primary, s.primaryContainer),
              greaterThanOrEqualTo(3), reason: 'accent on its container');
          final fab = lookTheme(look, brightness).floatingActionButtonTheme;
          expect((fab.backgroundColor, fab.foregroundColor),
              (p.accent, p.onAccent));
        });
      }
    }
  });

  test('every bundled font carries its licence', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    registerFontLicences();
    final named = <String>{};
    await for (final entry in LicenseRegistry.licenses) {
      if (entry.paragraphs.any((p) => p.text.contains('SIL OPEN FONT'))) {
        named.addAll(entry.packages);
      }
    }
    expect(
      named,
      containsAll({
        for (final look in AppLook.values) ...[look.bodyFont, look.sansTitleFont],
        'Young Serif',
        'Grenze Gotisch',
      }),
    );
  });

  testWidgets('the matched wall takes the theme\'s colours', (tester) async {
    Future<CustomPainter> wall(AppLook? look) async {
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        theme: vellumThemes(seed: SeedPreset.leather.color, look: look).light,
        home: const WallpaperBackground(
          wallpaper: Wallpaper.matched,
          child: SizedBox.expand(),
        ),
      ));
      await tester.pumpAndSettle();
      return tester
          .widget<CustomPaint>(find
              .descendant(
                of: find.byType(WallpaperBackground),
                matching: find.byType(CustomPaint),
              )
              .first)
          .painter!;
    }

    final vellum = await wall(AppLook.vellum);
    expect((await wall(AppLook.dusk)).shouldRepaint(vellum), isTrue);
    expect((await wall(null)).shouldRepaint(vellum), isTrue);
    expect((await wall(AppLook.vellum)).shouldRepaint(vellum), isFalse);
  });
}
