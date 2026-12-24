// Setting a book's series: the volume takes a comma or a dot, and one that
// can't be read is refused rather than dropped.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/book_detail/series_section.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('vellum_series'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  testWidgets('a volume takes a comma; an unreadable one is refused',
      (tester) async {
    late LibraryRepository repo;
    late Book book;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
          id: 'b', title: 'Edgedancer', needsPush: const Value(false)));
      book = (await repo.watchBook('b').first)!;
    });
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('ro'),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(body: SeriesSection(book: book, repository: repo)),
    ));
    await settle(tester);
    await tester.tap(find.byIcon(Icons.format_list_numbered));
    await settle(tester);

    final volume = find.byType(TextField).at(1);
    final save = find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(FilledButton));
    await tester.enterText(find.byType(TextField).at(0), 'Stormlight');
    await tester.enterText(volume, 'doi');
    await tester.tap(save);
    await settle(tester);
    expect(find.text('Scrie un număr, de exemplu 1,5'), findsOneWidget);

    await tester.enterText(volume, '2,5');
    await settle(tester);
    expect(find.text('Scrie un număr, de exemplu 1,5'), findsNothing);
    await tester.tap(save);
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    final saved = (await tester.runAsync(() => repo.watchBook('b').first))!;
    expect(saved.seriesId, isNotNull);
    expect(saved.seriesIndex, 2.5);

    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await tester.runAsync(repo.db.close);
  });
}
