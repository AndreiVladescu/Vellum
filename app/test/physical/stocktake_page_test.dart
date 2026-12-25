// Counting a room by hand: what is lent out is not missing, and a book the map
// does not have here can be said to be here.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/physical/stocktake_page.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late String room;

  setUp(() => dir = Directory.systemTemp.createTempSync('vellum_stocktake'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.pump();
    await tester.tap(what);
    await settle(tester);
  }

  /// Opens the page over a room with [placed] in it.
  Future<void> open(WidgetTester tester, List<String> placed,
      {String? lent}) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      for (final title in ['Dune', 'Emma', 'Solaris']) {
        await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
            id: title, title: title, needsPush: const Value(false)));
      }
      room = await repo.layout.createEnvironment('Study');
      for (final (i, id) in placed.indexed) {
        await repo.layout.placeBook(room, id, x: i * 0.1, y: 0);
      }
      for (final copy in await repo.db.select(repo.db.physicalCopies).get()) {
        if (copy.bookId == lent) await repo.physical.lendCopy(copy.id, 'Ana');
      }
    });
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: StocktakePage(
          repository: repo, environmentId: room, scopeLabel: 'Study'),
    ));
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    await tester.runAsync(() => repo.db.close());
  }

  testWidgets('a lent book is listed with who has it, and asked about',
      (tester) async {
    await open(tester, ['Dune', 'Emma'], lent: 'Dune');
    expect(find.text('Lent to Ana'), findsOneWidget);
    expect(find.textContaining('0 of 1 so far'), findsOneWidget,
        reason: 'nobody can see a book that is out');
    await tap(tester, find.text('Emma'));
    await tap(tester, find.text('Finish'));
    expect(find.textContaining('Missing'), findsNothing);
    expect(find.text('Lent out (1)'), findsOneWidget);

    Future<int> copies() async => (await tester.runAsync(
        () => repo.db.select(repo.db.physicalCopies).get()))!.length;
    await tap(tester, find.text('Remove from map'));
    expect(find.textContaining('This copy is lent to Ana.'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect(await copies(), 2);
    await tap(tester, find.text('Remove from map'));
    await tap(tester, find.text('Remove'));
    // The place is forgotten; the copy and its loan are not.
    expect(await copies(), 2);
    expect(await tester.runAsync(() => repo.physical.borrowers()),
        hasLength(1));
    expect(
        await tester.runAsync(
            () => repo.db.select(repo.db.bookPlacements).get()),
        hasLength(1));
    expect(find.text('Everything matches'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a book that is not in the list can be added to the count',
      (tester) async {
    await open(tester, ['Emma']);
    await tap(tester, find.text('Another book is here…'));
    await tap(tester, find.text('Solaris'));
    expect(find.widgetWithText(CheckboxListTile, 'Solaris'), findsOneWidget);
    await tap(tester, find.text('Emma'));
    await tap(tester, find.text('Finish'));
    expect(find.text('Not on the map (1)'), findsOneWidget);
    expect(find.text('Not placed in any room'), findsOneWidget);
    // Said by mistake.
    await tap(tester, find.text('Back to list'));
    await tap(tester, find.text('Solaris'));
    await tap(tester, find.text('Finish'));
    expect(find.text('Everything matches'), findsOneWidget);
    await close(tester);
  });

  testWidgets('also where the map has nothing', (tester) async {
    await open(tester, []);
    expect(find.textContaining('Nothing is placed here yet'), findsOneWidget);
    await tap(tester, find.text('Another book is here…'));
    await tap(tester, find.text('Dune'));
    await tap(tester, find.text('Finish'));
    expect(find.text('Not on the map (1)'), findsOneWidget);
    await close(tester);
  });
}
