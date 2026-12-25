// The language on a book's edit page: chosen by name, any other by its code,
// and left alone when it was not touched.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/book_detail/edit_book_sheet.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;
  setUp(() => dir = Directory.systemTemp.createTempSync('vellum_edit_language'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, String? language,
      {String locale = 'en'}) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Book book;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      for (final (id, code) in [('b', language), ('other', 'sw')]) {
        await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
            id: id,
            title: id,
            language: Value(code),
            needsPush: const Value(false)));
      }
      book = (await repo.watchBook('b').first)!;
    });
    addTearDown(() => tester.runAsync(repo.db.close));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: Locale(locale),
      home: Scaffold(
        body: EditBookSheet(
          book: book,
          repository: repo,
          onPickCover: () async {},
          onCoverFromFirstPage: () async {},
          onLookUpOnline: () async {},
        ),
      ),
    ));
    await settle(tester);
  }

  Future<void> choose(WidgetTester tester, String name) async {
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await settle(tester);
    await tester.tap(find.text(name).last);
    await settle(tester);
  }

  Future<String?> saved(WidgetTester tester, [String save = 'Save']) async {
    await tester.tap(find.text(save));
    await settle(tester);
    String? language;
    await tester.runAsync(
        () async => language = (await repo.watchBook('b').first)!.language);
    return language;
  }

  testWidgets('is chosen by name, in the language of the app', (tester) async {
    await open(tester, null, locale: 'ro');
    expect(find.text('Necunoscută'), findsOneWidget);
    await choose(tester, 'Română');
    expect(await saved(tester, 'Salvează'), 'ro');
  });

  testWidgets('one the library has is offered by name', (tester) async {
    await open(tester, 'en');
    await choose(tester, 'Swahili');
    expect(await saved(tester), 'sw');
  });

  testWidgets('any other by its code, checked', (tester) async {
    await open(tester, 'en');
    await choose(tester, 'Other…');
    await tester.enterText(find.widgetWithText(TextField, 'Language code'), 'qq');
    expect(await saved(tester), 'en');
    expect(find.text('This language code is not known.'), findsOneWidget);
    await tester.enterText(
        find.widgetWithText(TextField, 'Language code'), ' HAW ');
    await settle(tester);
    expect(find.text('This language code is not known.'), findsNothing);
    expect(await saved(tester), 'haw');
  });

  testWidgets('can be taken away, and stays unsaid when untouched',
      (tester) async {
    await open(tester, null);
    expect(await saved(tester), isNull, reason: 'it may still be filled in');
  });

  testWidgets('taken away is not the same as unsaid', (tester) async {
    await open(tester, 'en');
    await choose(tester, 'Not known');
    expect(await saved(tester), '');
  });
}
