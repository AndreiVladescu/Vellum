// The two sheets for decorations: the picker, and the colour and size.
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/l10n/labels.dart';
import 'package:vellum/physical/prop_sheets.dart';
import 'package:vellum/physical/room_prop.dart';

void main() {
  setUpAll(() async {
    final bytes = File('assets/fonts/HankenGrotesk.ttf').readAsBytesSync();
    await (FontLoader('Hanken Grotesk')
          ..addFont(Future.value(ByteData.sublistView(bytes))))
        .load();
  });

  Future<void> open(
    WidgetTester tester,
    Future<void> Function(BuildContext) show, {
    double width = 360,
    double scale = 1,
    String locale = 'en',
  }) async {
    tester.view.physicalSize = Size(width, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Hanken Grotesk'),
      locale: Locale(locale),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => show(context),
            child: const Text('go'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
  }

  for (final locale in ['en', 'ro']) {
    for (final (width, scale) in [(360.0, 1.0), (360.0, 2.0), (1280.0, 1.0)]) {
      testWidgets('the picker holds every kind: $locale, $width, ${scale}x',
          (tester) async {
        PropKind? picked;
        await open(tester, (c) async => picked = await showPropPicker(c),
            width: width, scale: scale, locale: locale);
        final l10n = lookupL10n(Locale(locale));
        for (final kind in PropKind.values) {
          await tester.scrollUntilVisible(
              find.text(kind.labelOf(l10n)), 120,
              scrollable: find
                  .descendant(
                      of: find.byType(CustomScrollView),
                      matching: find.byType(Scrollable))
                  .first);
          expect(tester.takeException(), isNull, reason: kind.name);
        }
        await tester.ensureVisible(
            find.text(PropKind.stepStool.labelOf(l10n)));
        await tester.pumpAndSettle();
        await tester.tap(find.text(PropKind.stepStool.labelOf(l10n)));
        await tester.pumpAndSettle();
        expect(picked, PropKind.stepStool);
      });

      testWidgets('colour and size fit: $locale, $width, ${scale}x',
          (tester) async {
        await open(
          tester,
          (c) => showPropStyle(c,
              kind: PropKind.bunting,
              color: null,
              scale: 1,
              onChanged: (_, _) {}),
          width: width,
          scale: scale,
          locale: locale,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('the picker shows each in the colour it starts out in',
      (tester) async {
    await open(tester, showPropPicker, width: 1280);
    final shown = tester.widgetList<PropArt>(find.byType(PropArt)).toList();
    expect(shown, isNotEmpty);
    for (final art in shown) {
      expect(art.chosen, Color(art.kind.natural.argb), reason: art.kind.name);
    }
  });

  testWidgets('a picked colour is announced as selected', (tester) async {
    final handle = tester.ensureSemantics();
    int? color = 1;
    await open(
      tester,
      (c) => showPropStyle(c,
          kind: PropKind.mug,
          color: PropColor.blue.argb,
          scale: 1.2,
          onChanged: (c, _) => color = c),
    );
    bool selected(String name) => tester
        .getSemantics(find.text(name))
        .getSemanticsData()
        .flagsCollection
        .isSelected == Tristate.isTrue;
    expect(selected('Blue'), isTrue);
    expect(selected('Match the room'), isFalse);
    await tester.tap(find.text('Match the room'));
    await tester.pumpAndSettle();
    expect(selected('Match the room'), isTrue);
    expect(color, isNull);
    handle.dispose();
  });

  testWidgets('a size outside the limits is brought inside them',
      (tester) async {
    double? size;
    await open(
      tester,
      (c) => showPropStyle(c,
          kind: PropKind.mug,
          color: null,
          scale: 9,
          onChanged: (_, s) => size = s),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Moss'));
    await tester.pumpAndSettle();
    expect(size, PropPlace.shelf.maxScale);
  });
}
