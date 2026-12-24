// Lending from the book page's Lend sheet: what is ticked is what is saved.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/book_detail/lend_sheet.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;
  setUp(() => dir = Directory.systemTemp.createTempSync('vellum_lend'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  /// The Lend dialog for a book with no copy yet.
  Future<void> openDialog(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Book book;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
          id: 'b', title: 'Piranesi', needsPush: const Value(false)));
      book = (await repo.watchBook('b').first)!;
    });
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(body: LendSheet(book: book, repository: repo)),
    ));
    await settle(tester);
    await tester.tap(find.byIcon(Icons.add));
    await settle(tester);
  }

  Finder field(int i) => find
      .descendant(of: find.byType(AlertDialog), matching: find.byType(TextField))
      .at(i);
  // The last box in the dialog; the one above it is the photo.
  final reminder = find.byType(CheckboxListTile).last;

  Future<Loan> lend(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(FilledButton, 'Lend'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    final loan =
        (await tester.runAsync(() => repo.db.select(repo.db.loans).get()))!
            .single;
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await tester.runAsync(repo.db.close);
    return loan;
  }

  testWidgets('an unticked reminder is saved as no reminder', (tester) async {
    await openDialog(tester);
    await tester.enterText(field(0), 'Ana');
    await tester.enterText(field(1), 'ana@example.com');
    await tester.tap(find.text('2 weeks'));
    await settle(tester);
    expect(tester.widget<CheckboxListTile>(reminder).value, isTrue);
    await tester.tap(reminder);
    await settle(tester);

    final loan = await lend(tester);
    expect(loan.borrowerContact, 'ana@example.com');
    expect(loan.remind, isFalse);
  });

  testWidgets('the reminder can be unticked when the address comes last',
      (tester) async {
    await openDialog(tester);
    await tester.tap(find.text('2 weeks'));
    await settle(tester);
    expect(tester.widget<CheckboxListTile>(reminder).onChanged, isNull,
        reason: 'nowhere to send it yet');
    await tester.enterText(field(0), 'Ana');
    await tester.enterText(field(1), 'ana@example.com');
    await settle(tester);
    expect(tester.widget<CheckboxListTile>(reminder).value, isTrue);
    await tester.tap(reminder);
    await settle(tester);
    expect(tester.widget<CheckboxListTile>(reminder).value, isFalse);

    expect((await lend(tester)).remind, isFalse);
  });

  testWidgets('left alone, the reminder is on', (tester) async {
    await openDialog(tester);
    await tester.enterText(field(0), 'Ana');
    await tester.enterText(field(1), 'ana@example.com');
    await tester.tap(find.text('2 weeks'));
    await settle(tester);
    expect((await lend(tester)).remind, isTrue);
  });
}
