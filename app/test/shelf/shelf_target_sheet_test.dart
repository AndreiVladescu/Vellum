// "Put on a shelf": the shelf names stay readable on a narrow phone, in both
// languages and with large text, and both buttons still do what they say.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/shelf/shelf_target_sheet.dart';

typedef _Choice = ({Shelf shelf, bool move});

void main() {
  // The test font is far wider than a real one, which is the point here.
  setUpAll(() async {
    final font = File('assets/fonts/HankenGrotesk.ttf').readAsBytesSync();
    await (FontLoader('Hanken Grotesk')
          ..addFont(Future.value(ByteData.sublistView(font))))
        .load();
  });

  Shelf shelf(String id, String name) => Shelf(
        id: id,
        name: name,
        updatedAt: DateTime(2026),
        needsPush: false,
        sortOrder: 0,
        isPersonal: false,
      );

  Future<List<_Choice?>> open(
    WidgetTester tester, {
    required double width,
    required double scale,
    required String locale,
  }) async {
    tester.view.physicalSize = Size(width, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final chosen = <_Choice?>[];
    await tester.pumpWidget(MaterialApp(
      locale: Locale(locale),
      theme: ThemeData(fontFamily: 'Hanken Grotesk'),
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
            onPressed: () async => chosen.add(
              await showModalBottomSheet<_Choice>(
                context: context,
                showDragHandle: true,
                builder: (_) => ShelfTargetSheet(
                  shelves: [shelf('a', 'Favourites'), shelf('b', 'Other')],
                  count: 2,
                  canMove: true,
                ),
              ),
            ),
            child: const Text('go'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    return chosen;
  }

  for (final locale in ['en', 'ro']) {
    for (final width in [360.0, 412.0, 800.0]) {
      for (final scale in [1.0, 1.3, 2.0]) {
        testWidgets('names keep to one line: $locale, $width wide, ${scale}x',
            (tester) async {
          await open(tester, width: width, scale: scale, locale: locale);
          expect(tester.takeException(), isNull);
          final name = tester.renderObject<RenderBox>(find.text('Favourites'));
          expect(name.size.height, lessThan(24 * scale * 1.5));
        });
      }
    }
  }

  testWidgets('both buttons work under the name', (tester) async {
    for (final (label, move) in [('Add here', false), ('Move here', true)]) {
      final chosen =
          await open(tester, width: 360, scale: 1.3, locale: 'en');
      final button = find.text(label).first;
      expect(tester.getTopLeft(button).dy,
          greaterThan(tester.getBottomLeft(find.text('Favourites')).dy));
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(chosen.single!.shelf.id, 'a');
      expect(chosen.single!.move, move);
    }
  });

  testWidgets('with room to spare the buttons stay beside the name',
      (tester) async {
    await open(tester, width: 800, scale: 1, locale: 'en');
    expect(tester.getCenter(find.text('Move here').first).dy,
        closeTo(tester.getCenter(find.text('Favourites')).dy, 4));
  });
}
