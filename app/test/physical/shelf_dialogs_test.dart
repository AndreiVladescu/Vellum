// The room's number fields: a comma and a dot both work, and what can't be read
// is refused with a reason instead of turning into a default.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/physical/bookcase_template.dart';
import 'package:vellum/physical/room_backdrop.dart';
import 'package:vellum/physical/room_measure.dart';
import 'package:vellum/physical/shelf_dialogs.dart';

void main() {
  /// Opens [dialog]; the future is what it closes with.
  Future<Future<T?>> open<T>(WidgetTester tester, Widget dialog,
      {String locale = 'ro'}) async {
    final result = Completer<T?>();
    await tester.pumpWidget(MaterialApp(
      locale: Locale(locale),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result.complete(await showDialog<T>(
                context: context, builder: (_) => dialog)),
            child: const Text('go'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    return result.future;
  }

  final confirm = find.byType(FilledButton);
  bool enabled(WidgetTester tester) =>
      tester.widget<FilledButton>(confirm).onPressed != null;
  const error = 'Scrie un număr, de exemplu 1,5';

  testWidgets('a new shelf is added, an existing one is saved', (tester) async {
    await open<ShelfSpec>(tester, const ShelfDialog(defaultY: 0.3));
    expect(find.widgetWithText(FilledButton, 'Adaugă'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await open<ShelfSpec>(tester,
        const ShelfDialog(defaultY: 0.3, initialLeft: 0, initialRight: 1));
    expect(find.widgetWithText(FilledButton, 'Salvează'), findsOneWidget);
  });

  testWidgets('a shelf takes decimal commas', (tester) async {
    final result =
        await open<ShelfSpec>(tester, const ShelfDialog(defaultY: 0.3));
    await tester.enterText(find.byType(TextField).at(0), '0,2');
    await tester.enterText(find.byType(TextField).at(1), '1,8');
    await tester.enterText(find.byType(TextField).at(2), '1,25');
    await tester.pumpAndSettle();
    expect(find.text(error), findsNothing);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    final got = (await result)!;
    expect((got.left, got.right, got.y), (0.2, 1.8, 1.25));
  });

  testWidgets('a shelf with an unreadable number is refused, and says why',
      (tester) async {
    await open<ShelfSpec>(tester, const ShelfDialog(defaultY: 0.3));
    for (final bad in ['1,2,3', 'x', '']) {
      await tester.enterText(find.byType(TextField).at(1), bad);
      await tester.pumpAndSettle();
      expect(find.text(error), findsOneWidget, reason: '"$bad"');
      expect(enabled(tester), isFalse, reason: '"$bad"');
    }
    await tester.enterText(find.byType(TextField).at(1), '1.5');
    await tester.pumpAndSettle();
    expect(find.text(error), findsNothing);
    expect(enabled(tester), isTrue);
  });

  testWidgets('an upright does too', (tester) async {
    final result = await open<ShelfSpec>(
        tester, const ShelfDialog(defaultY: 0, initialKind: ShelfKind.divider));
    await tester.enterText(find.byType(TextField).at(0), '0,4');
    await tester.enterText(find.byType(TextField).at(2), '1,9');
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    final got = (await result)!;
    expect((got.left, got.y, got.y2), (0.4, 0, 1.9));
  });

  testWidgets('a bookcase takes decimal commas and names a bad number',
      (tester) async {
    final result = await open<BookcaseSpec>(tester, const BookcaseDialog());
    await tester.enterText(find.byType(TextField).at(0), 'lat');
    await tester.pumpAndSettle();
    expect(find.text(error), findsOneWidget);
    expect(enabled(tester), isFalse);
    await tester.enterText(find.byType(TextField).at(0), '0,85');
    await tester.enterText(find.byType(TextField).at(1), '2,1');
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    final got = (await result)!;
    expect((got.width, got.height), (0.85, 2.1));
  });

  testWidgets('the photo calibration takes a decimal comma', (tester) async {
    final result = await open<BackdropCalibration>(tester,
        const BackdropCalibrationDialog(imageWidth: 1000, imageHeight: 500));
    await tester.enterText(find.byType(TextField).at(1), '2,5');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect((await result)!.metresPerPixel, closeTo(0.0025, 1e-9));
  });

  testWidgets('lengths are shown round and kept as they are', (tester) async {
    const third = 1.06 / 3, left = 1.1 - 0.3;
    List<String> texts() => [
          for (final f in tester.widgetList<TextField>(find.byType(TextField)))
            f.controller!.text,
        ];
    Future<ShelfSpec> save(Future<void> Function() edit) async {
      final result = await open<ShelfSpec>(
          tester,
          const ShelfDialog(
              defaultY: third, initialLeft: left, initialRight: 1.2345));
      expect(texts().take(3), ['0.80', '1.235', '0.353']);
      await edit();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      return (await result)!;
    }

    var got = await save(() async {});
    expect((got.left, got.right, got.y), (left, 1.2345, third));
    got = await save(() async {
      await tester.enterText(find.byType(TextField).at(1), '1,5');
      await tester.pumpAndSettle();
    });
    expect((got.left, got.right, got.y), (left, 1.5, third));

    final result = await open<BookcaseSpec>(tester,
        const BookcaseDialog(initialWidth: left, initialHeight: 3 * third));
    expect(texts().take(2), ['0.80', '1.06']);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    final spec = (await result)!;
    expect((spec.width, spec.height), (left, 3 * third));
  });

  testWidgets('the bookcase and shelf dialogs fit a narrow phone',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final locale in ['en', 'ro']) {
      for (final dialog in [
        const BookcaseDialog(),
        const BookcaseDialog(initialStyle: BookcaseStyle.floating),
        const ShelfDialog(defaultY: 0.3),
      ]) {
        await open<Object>(tester, dialog, locale: locale);
        expect(tester.takeException(), isNull, reason: '$locale $dialog');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
    }
  });
}
