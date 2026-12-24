import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// The designed themes: each a palette for light and dark, an interface
/// typeface and a corner style, chosen in Preferences → Appearance.
///
/// The alternative is a scheme generated from one accent colour
/// (`SeedPreset`), which is what the app had before these. Text contrast is at
/// least 4.5:1 for every pair used here; `test/settings/app_look_test.dart`
/// checks it, so a colour can be nudged without checking by hand.
enum AppLook {
  /// Parchment and umber with one ultramarine: flat, nearly square corners.
  vellum(
    label: 'Vellum', // i18n-ignore: a theme's name, the same in every language
    bodyFont: 'Hanken Grotesk',
    sansTitleFont: 'Hanken Grotesk',
    corner: 4,
    pillButtons: false,
    light: LookPalette(
        paper: Color(0xFFF3EADA),
        raised: Color(0xFFFAF4E9),
        well: Color(0xFFE9DCC7),
        ink: Color(0xFF261A12),
        muted: Color(0xFF62554A),
        rule: Color(0xFFBCAB96),
        accent: Color(0xFF2942AB),
        onAccent: Color(0xFFF5EEE0),
        soft: Color(0xFFD1DBF3),
        onSoft: Color(0xFF1B2E87),
        wallTop: Color(0xFFF6EDDE),
        wallBottom: Color(0xFFE5D5BC),
      ),
    dark: LookPalette(
        paper: Color(0xFF17100B),
        raised: Color(0xFF201711),
        well: Color(0xFF2C221A),
        ink: Color(0xFFEFE7D8),
        muted: Color(0xFFAEA394),
        rule: Color(0xFF483D34),
        accent: Color(0xFF90ABF4),
        onAccent: Color(0xFF0C142D),
        soft: Color(0xFF24325E),
        onSoft: Color(0xFFD7E1F9),
        wallTop: Color(0xFF241B13),
        wallBottom: Color(0xFF120C08),
      ),
  ),

  /// Slate and bone with a periwinkle accent: rounder, pill buttons.
  dusk(
    label: 'Dusk', // i18n-ignore: a theme's name, the same in every language
    bodyFont: 'Wix Madefor Text',
    sansTitleFont: 'Wix Madefor Display',
    corner: 14,
    pillButtons: true,
    light: LookPalette(
        paper: Color(0xFFF3EFEA),
        raised: Color(0xFFFFFDFB),
        well: Color(0xFFE9E4DD),
        ink: Color(0xFF151820),
        muted: Color(0xFF565B64),
        rule: Color(0xFFC8C3BD),
        accent: Color(0xFF3E4999),
        onAccent: Color(0xFFFEFBF8),
        soft: Color(0xFFD9E0FB),
        onSoft: Color(0xFF20265F),
        wallTop: Color(0xFFF7F3EE),
        wallBottom: Color(0xFFE3DDD5),
      ),
    dark: LookPalette(
        paper: Color(0xFF0E1017),
        raised: Color(0xFF151820),
        well: Color(0xFF1E212A),
        ink: Color(0xFFF4F1ED),
        muted: Color(0xFF999FA9),
        rule: Color(0xFF393D46),
        accent: Color(0xFFA0B0F4),
        onAccent: Color(0xFF0F1223),
        soft: Color(0xFF262C47),
        onSoft: Color(0xFFD9E0FB),
        wallTop: Color(0xFF141823),
        wallBottom: Color(0xFF070910),
      ),
  ),

  /// Coffee-dark brown and cream with a soft pink: a lamp in a dark room.
  spore(
    label: 'Spore', // i18n-ignore: a theme's name, the same in every language
    bodyFont: 'Instrument Sans',
    sansTitleFont: 'Instrument Sans',
    corner: 12,
    pillButtons: true,
    light: LookPalette(
        paper: Color(0xFFF1EADC),
        raised: Color(0xFFF9F5EB),
        well: Color(0xFFE6DDCD),
        ink: Color(0xFF140E09),
        muted: Color(0xFF5E534A),
        rule: Color(0xFFC1B6A7),
        accent: Color(0xFF9B3C2F),
        onAccent: Color(0xFFF9F5EB),
        soft: Color(0xFFF4CDC6),
        onSoft: Color(0xFF652118),
        wallTop: Color(0xFFF5EEE0),
        wallBottom: Color(0xFFE2D6C2),
      ),
    dark: LookPalette(
        paper: Color(0xFF0F0A06),
        raised: Color(0xFF19120E),
        well: Color(0xFF271D17),
        ink: Color(0xFFEFE7D8),
        muted: Color(0xFF9D9388),
        rule: Color(0xFF3C342D),
        accent: Color(0xFFE89F92),
        onAccent: Color(0xFF0F0A06),
        soft: Color(0xFF4C2B26),
        onSoft: Color(0xFFF6C3BA),
        wallTop: Color(0xFF1C140F),
        wallBottom: Color(0xFF0B0604),
      ),
  );

  const AppLook({
    required this.label,
    required this.bodyFont,
    required this.sansTitleFont,
    required this.corner,
    required this.pillButtons,
    required this.light,
    required this.dark,
  });

  final String label;
  final String bodyFont;

  /// What [TitleFace.sans] means in this theme.
  final String sansTitleFont;

  /// Corner radius of cards, dialogs and fields.
  final double corner;
  final bool pillButtons;
  final LookPalette light;
  final LookPalette dark;

  static const fallback = AppLook.vellum;

  LookPalette paletteFor(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;
}

/// One theme's colours in one brightness, named by what they are for.
class LookPalette {
  const LookPalette({
    required this.paper,
    required this.raised,
    required this.well,
    required this.ink,
    required this.muted,
    required this.rule,
    required this.accent,
    required this.onAccent,
    required this.soft,
    required this.onSoft,
    required this.wallTop,
    required this.wallBottom,
  });

  /// The page, and what sits a step above and two steps above it.
  final Color paper, raised, well;

  /// Text, secondary text, and hairlines. [rule] is too faint to be the only
  /// edge of a control; those use [muted].
  final Color ink, muted, rule;

  /// The primary action, and the quieter fill of whatever is selected.
  final Color accent, onAccent, soft, onSoft;

  /// The wall behind the shelf, top to bottom (`Wallpaper.matched`).
  final Color wallTop, wallBottom;

  /// As a Material scheme. Seeded from [accent] so the roles not named here
  /// (error, tertiary) still belong to the same family.
  ColorScheme toScheme(Brightness brightness) =>
      ColorScheme.fromSeed(seedColor: accent, brightness: brightness).copyWith(
        surface: paper,
        surfaceContainerLowest: paper,
        surfaceContainerLow: raised,
        surfaceContainer: raised,
        surfaceContainerHigh: well,
        surfaceContainerHighest: well,
        onSurface: ink,
        onSurfaceVariant: muted,
        outline: muted,
        outlineVariant: rule,
        primary: accent,
        onPrimary: onAccent,
        // Not the accent again: Material draws the two on each other.
        primaryContainer: soft,
        onPrimaryContainer: onSoft,
        secondary: accent,
        onSecondary: onAccent,
        secondaryContainer: soft,
        onSecondaryContainer: onSoft,
        inverseSurface: ink,
        onInverseSurface: paper,
        inversePrimary: soft,
        surfaceTint: Colors.transparent,
      );
}

/// The typeface of big titles, such as a book's name on its own page. Buttons,
/// menus and lists always use the plain interface face.
enum TitleFace {
  serif,
  blackletter,
  sans;

  /// [base] in this face, for a title Material sets at [size]. The size is
  /// passed in because a theme under construction has none yet: Material adds
  /// them later, with the language. It can grow here, because the faces differ:
  /// the blackletter closes up below about 30, and the serif reads small
  /// beside the sans.
  TextStyle? apply(TextStyle? base, {required double size, AppLook? look}) =>
      switch (this) {
        TitleFace.serif => base?.copyWith(
            fontFamily: 'Young Serif', // i18n-ignore: a font family
            fontWeight: FontWeight.w400,
            fontSize: math.max(size, 26),
          ),
        TitleFace.blackletter => base?.copyWith(
            fontFamily: 'Grenze Gotisch', // i18n-ignore: a font family
            fontWeight: FontWeight.w600,
            fontSize: math.max(size, 32),
            height: 1.1,
          ),
        TitleFace.sans => base?.copyWith(
            fontFamily: look?.sansTitleFont,
            fontSize: size,
          ),
      };
}

/// The colours a widget outside the Material scheme needs from the current
/// theme: only the wall, for now. Absent when the scheme comes from a colour.
class LookColors extends ThemeExtension<LookColors> {
  const LookColors({required this.wallTop, required this.wallBottom});

  final Color wallTop;
  final Color wallBottom;

  @override
  LookColors copyWith({Color? wallTop, Color? wallBottom}) => LookColors(
        wallTop: wallTop ?? this.wallTop,
        wallBottom: wallBottom ?? this.wallBottom,
      );

  @override
  LookColors lerp(LookColors? other, double t) => other == null
      ? this
      : LookColors(
          wallTop: Color.lerp(wallTop, other.wallTop, t)!,
          wallBottom: Color.lerp(wallBottom, other.wallBottom, t)!,
        );
}

/// The complete theme for [look].
ThemeData lookTheme(AppLook look, Brightness brightness) {
  final palette = look.paletteFor(brightness);
  final corner = BorderRadius.circular(look.corner);
  final OutlinedBorder button = look.pillButtons
      ? const StadiumBorder()
      : RoundedRectangleBorder(borderRadius: corner);
  final buttonStyle = ButtonStyle(shape: WidgetStatePropertyAll(button));
  final flat = !look.pillButtons;
  return ThemeData(
    colorScheme: palette.toScheme(brightness),
    fontFamily: look.bodyFont,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    extensions: [
      LookColors(wallTop: palette.wallTop, wallBottom: palette.wallBottom),
    ],
    cardTheme: CardThemeData(
      elevation: flat ? 0 : 1,
      color: palette.raised,
      shape: RoundedRectangleBorder(
        borderRadius: corner,
        side: flat ? BorderSide(color: palette.rule) : BorderSide.none,
      ),
    ),
    chipTheme: ChipThemeData(
      shape: button,
      side: BorderSide(color: palette.rule),
      selectedColor: palette.soft,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: palette.raised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(look.corner * 1.5),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: palette.raised,
      shape: RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(look.corner * 1.5)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: palette.raised,
      shape: RoundedRectangleBorder(
        borderRadius: corner,
        side: BorderSide(color: palette.rule),
      ),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(palette.raised),
        // An outline as well as a shadow: on a dark wall the shadow is unseen.
        side: WidgetStatePropertyAll(BorderSide(color: palette.rule)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: corner),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: corner),
    ),
    dividerTheme: DividerThemeData(color: palette.rule),
    filledButtonTheme: FilledButtonThemeData(style: buttonStyle),
    outlinedButtonTheme: OutlinedButtonThemeData(style: buttonStyle),
    textButtonTheme: TextButtonThemeData(style: buttonStyle),
    segmentedButtonTheme: SegmentedButtonThemeData(style: buttonStyle),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: palette.accent,
      foregroundColor: palette.onAccent,
      elevation: flat ? 0 : 3,
      shape: button,
    ),
    navigationBarTheme: NavigationBarThemeData(indicatorShape: button),
  );
}
