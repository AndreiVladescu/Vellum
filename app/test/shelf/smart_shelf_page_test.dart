// Smart shelves on screen: made in the new shelf dialog or from the filters in
// use, their rules edited line by line, and never offered as a place to put a
// book.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/account/user_profile.dart';
import 'package:vellum/add_book/add_book_page.dart';
import 'package:vellum/book_detail/book_jacket.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/data/shelf_service.dart';
import 'package:vellum/data/smart_rules.dart';
import 'package:vellum/import/csv_export_dialog.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/l10n/smart_shelf_labels.dart';
import 'package:vellum/main.dart';
import 'package:vellum/server/connection_store.dart';
import 'package:vellum/settings/app_settings.dart';
import 'package:vellum/shelf/command_palette.dart';
import 'package:vellum/shelf/library_bar.dart';
import 'package:vellum/shelf/shelf_target_sheet.dart';
import 'package:vellum/shelf/shelf_view.dart';
import 'package:vellum/shelf/smart_shelf_editor.dart';

const _secureStorageChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late AppSettingsStore settings;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_smart');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, (call) async => null);
  });
  tearDown(() {
    dir.deleteSync(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, null);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// For a page that opens only after reading the database more than once.
  Future<void> settleReads(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await settle(tester);
    }
  }

  /// Twelve books of 100, 200, 300… pages: every third is finished, the first
  /// two are Poetry. One shelf filled by hand, and [smart] by rules.
  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(420, 900),
    Map<String, SmartRules> smart = const {},
    List<String> upNext = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Widget app;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      for (var i = 0; i < 12; i++) {
        await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
              id: 'b$i',
              title: 'Book ${'$i'.padLeft(2, '0')}',
              pageCount: Value(100 * (i + 1)),
              status: Value(i % 3 == 2 ? 'finished' : 'unread'),
              createdAt: Value(DateTime(2026, 1, 1 + i)),
            ));
      }
      await repo.addGenre('b0', 'Poetry');
      await repo.addGenre('b1', 'Poetry');
      await repo.db.into(repo.db.physicalCopies).insert(
          PhysicalCopiesCompanion.insert(id: 'copy', bookId: 'b4'));
      await repo.createShelf('By hand');
      await repo.upNext.add(upNext);
      for (final MapEntry(:key, :value) in smart.entries) {
        await repo.createShelf(key, rules: value);
      }
      SharedPreferences.setMockInitialValues(
          {'settings.hasSeenFirstRun': true});
      settings = await AppSettingsStore.load();
      app = MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: LibraryPage(
          repository: repo,
          profile: await UserProfileStore.load(),
          settings: settings,
          connection: await ServerConnection.load(),
        ),
      );
    });
    await tester.pumpWidget(app);
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await settle(tester);
  }

  Future<void> choose(WidgetTester tester, String menu, String item) async {
    await tap(tester, find.byTooltip(menu));
    await tap(
        tester,
        find.ancestor(
            of: find.text(item),
            matching: find.byWidgetPredicate(
                (w) => w is MenuItemButton || w is RadioMenuButton)).last);
  }

  Future<void> addRule(WidgetTester tester, String kind) async {
    await tap(tester, find.text('Add a rule'));
    final row = find.widgetWithText(ListTile, kind);
    await tester.scrollUntilVisible(row, 100,
        scrollable: find.descendant(
            of: find.byType(BottomSheet), matching: find.byType(Scrollable)));
    await settle(tester);
    await tap(tester, row);
  }

  List<String> shown(WidgetTester tester) => [
        for (final s in tester.widgetList<BookSpine>(find.byType(BookSpine)))
          s.book.title,
      ];

  Future<List<Shelf>> shelves(WidgetTester tester) async =>
      (await tester.runAsync(() => repo.watchShelves().first))!;

  bool canSave(WidgetTester tester) =>
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
          .onPressed !=
      null;

  final lent = SmartRules.parse(
      '{"v":1,"match":"all","rules":[{"rule":"onLoan"},{"rule":"mood"}]}');

  testWidgets('a new shelf, rule by rule', (tester) async {
    await open(tester);
    await choose(tester, 'Choose a shelf', 'New shelf');
    await tester.enterText(find.byType(TextField).last, 'Short');
    await tap(tester, find.text('Fill it by rules'));
    await tap(tester, find.text('Choose rules'));

    // Nothing to save until there is a rule.
    expect(find.text('12 books match'), findsOneWidget);
    expect(find.byType(BlankCover), findsWidgets);
    tester.view.viewInsets = const FakeViewPadding(bottom: 350);
    await tester.pump();
    expect(find.text('12 books match'), findsOneWidget);
    expect(find.byType(BlankCover), findsNothing,
        reason: 'the keyboard needs the room');
    tester.view.resetViewInsets();
    await tester.pump();
    expect(canSave(tester), isFalse);

    await addRule(tester, 'Reading status');
    await tap(tester, find.text('Unread'));
    await tap(tester, find.text('Done'));
    expect(find.text('Status is Unread'), findsOneWidget);
    expect(find.text('8 books match'), findsOneWidget);
    expect(find.text('Any rule'), findsNothing, reason: 'one rule');

    await addRule(tester, 'Number of pages');
    await tester.enterText(find.byType(TextField).last, '350');
    await tester.pump();
    await tap(tester, find.text('Done'));
    expect(find.text('Under 350 pages'), findsOneWidget);
    expect(find.text('2 books match'), findsOneWidget);
    await tap(tester, find.text('Any rule'));
    expect(find.text('9 books match'), findsOneWidget);
    await tap(tester, find.text('All rules'));

    // A line opens its rule again.
    await tap(tester, find.text('Under 350 pages'));
    await tap(tester, find.text('over'));
    await tap(tester, find.text('Done'));
    expect(find.text('Over 350 pages'), findsOneWidget);
    expect(find.text('6 books match'), findsOneWidget);

    await tap(tester, find.byTooltip('Remove this rule').first);
    expect(find.text('Status is Unread'), findsNothing);
    expect(find.text('9 books match'), findsOneWidget);

    await tap(tester, find.text('Save'));
    expect(find.byType(SmartShelfEditor), findsNothing);
    final made = (await shelves(tester)).singleWhere((s) => s.isSmart);
    expect(made.name, 'Short');
    expect(made.isPersonal, isTrue);
    expect(settings.selectedShelfId, made.id, reason: 'it opens');
    expect(shown(tester).toSet().intersection({'Book 00', 'Book 01'}), isEmpty);
    await close(tester);
  });

  testWidgets('a language is picked by name', (tester) async {
    await open(tester);
    await tester.runAsync(() async {
      await repo.db.customUpdate(
          "UPDATE books SET language = CASE WHEN title < 'Book 03' "
          "THEN 'ro' WHEN title < 'Book 04' THEN 'sw' END",
          updates: {repo.db.books});
    });
    await choose(tester, 'Choose a shelf', 'New shelf');
    await tester.enterText(find.byType(TextField).last, 'Romanian');
    await tap(tester, find.text('Fill it by rules'));
    await tap(tester, find.text('Choose rules'));
    await addRule(tester, 'Language');
    expect([
      for (final row
          in tester.widgetList<CheckboxListTile>(find.byType(CheckboxListTile)))
        (row.title! as Text).data,
    ], ['Romanian', 'Swahili', 'Not known']);
    await tap(tester, find.widgetWithText(CheckboxListTile, 'Romanian'));
    await tap(tester, find.text('Done'));
    expect(find.text('Language is Romanian'), findsOneWidget);
    expect(find.text('3 books match'), findsOneWidget);
    await close(tester);
  });

  testWidgets('leaving with changes asks first', (tester) async {
    await open(tester, smart: {'Newest': const SmartRules(limit: 10)});
    await choose(tester, 'Choose a shelf', 'Newest');
    await tap(tester, find.byTooltip('Choose a shelf'));
    await tap(tester, find.byTooltip('Shelf options').last);
    await tap(tester, find.text('Edit rules'));
    await tap(tester, find.byType(BackButton));
    expect(find.byType(SmartShelfEditor), findsNothing, reason: 'no changes');

    await tap(tester, find.byTooltip('Choose a shelf'));
    await tap(tester, find.byTooltip('Shelf options').last);
    await tap(tester, find.text('Edit rules'));
    await tap(tester, find.text('How many'));
    await tap(tester, find.text('The first 20'));
    await tap(tester, find.byType(BackButton));
    await tap(tester, find.text('Keep editing'));
    expect(find.byType(SmartShelfEditor), findsOneWidget);
    await tap(tester, find.byType(BackButton));
    await tap(tester, find.text('Leave'));
    expect(find.byType(SmartShelfEditor), findsNothing);
    expect((await shelves(tester)).last.smartRules!.limit, 10);
    await close(tester);
  });

  testWidgets('the filters in use become a shelf', (tester) async {
    await open(tester);
    await tap(tester, find.byTooltip('Choose a shelf'));
    expect(find.text('Save these filters as a shelf'), findsNothing);
    await tester.tapAt(const Offset(400, 880));
    await settle(tester);

    await choose(tester, 'Filter by reading status', 'Unread');
    await choose(tester, 'Filter by genre', 'Poetry');
    await choose(tester, 'Choose a shelf', 'Save these filters as a shelf');
    expect(find.text('Status is Unread'), findsOneWidget);
    expect(find.text('Genre is Poetry'), findsOneWidget);
    expect(find.text('2 books match'), findsOneWidget);
    expect(canSave(tester), isFalse, reason: 'it has no name');
    await tester.enterText(find.byType(TextField), 'Poems to read');
    await tester.pump();
    await tap(tester, find.text('Save'));

    final bar = tester.widget<LibraryBar>(find.byType(LibraryBar));
    expect(bar.activeShelf!.name, 'Poems to read');
    expect(bar.status, isNull, reason: 'the shelf has the filters now');
    expect(bar.genre, isNull);
    expect(shown(tester).toSet(), {'Book 00', 'Book 01'});
    await close(tester);
  });

  testWidgets('it is marked, keeps its own order, and takes another',
      (tester) async {
    await open(tester, smart: {
      'Newest': const SmartRules(sort: SmartSort.addedNewest, limit: 3),
    });
    await tap(tester, find.byTooltip('Choose a shelf'));
    expect(find.byIcon(smartShelfIcon), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Fills itself')), findsWidgets);
    await tap(tester, find.text('Newest'));
    const newest = ['Book 11', 'Book 10', 'Book 09'];
    expect(shown(tester).reversed.take(3).toList().reversed, newest);

    await choose(tester, 'Sort and group', 'Sort by title');
    expect(shown(tester).reversed.take(3), newest,
        reason: 'the same three, by title');
    await choose(tester, 'Sort and group', 'This shelf’s own order');
    expect(shown(tester).reversed.take(3).toList().reversed, newest);
    await close(tester);
  });

  testWidgets('no book is put on it by hand', (tester) async {
    await open(tester,
        size: const Size(1280, 900),
        smart: {'All of them': const SmartRules(limit: 100)});
    await choose(tester, 'Choose a shelf', 'All of them');

    await tester.longPress(find.byType(BookSpine).last);
    await settle(tester);
    await tester.tap(find.byIcon(Icons.playlist_add));
    await settleReads(tester);
    final sheet = tester.widget<ShelfTargetSheet>(find.byType(ShelfTargetSheet));
    expect([for (final s in sheet.shelves) s.name], ['By hand']);
    expect(sheet.canMove, isFalse, reason: 'nor taken off');
    await tester.tapAt(const Offset(10, 10));
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);

    await tester.tap(find.text('Add book'));
    await settleReads(tester);
    final page = tester.widget<AddBookPage>(find.byType(AddBookPage));
    expect(page.shelfId, isNull);
    await tester.pageBack();
    // The add page asks for a text reader, and gives up after ten seconds.
    await tester.pump(const Duration(seconds: 11));
    await settle(tester);
    await close(tester);
  });

  // The export, "Up next" and the shelf all read the same view.
  testWidgets('"Up next" and the export go by what is on it', (tester) async {
    await open(tester,
        size: const Size(1280, 900),
        smart: {
          'Short': const SmartRules(rules: [
            SmartRule.number(RuleKind.pages, RuleCompare.under, 350),
          ]),
        },
        upNext: ['b9', 'b1']);
    expect(find.text('Up next'), findsOneWidget);
    await choose(tester, 'Choose a shelf', 'Short');
    await choose(tester, 'Filter by reading status', 'Unread');
    expect(find.text('Up next'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is BookSpine && w.book.id == 'b9'),
        findsNothing, reason: 'listed, but not on this shelf');
    expect(
        tester.widget<ShelfView>(find.byType(ShelfView)).highlights!.upNext
            .single.id,
        'b1');

    await tap(tester, find.byIcon(Icons.keyboard_command_key));
    tester.widget<CommandPalette>(find.byType(CommandPalette)).commands
        .singleWhere((c) => c.id == 'export-csv').run();
    await settleReads(tester);
    final scope =
        tester.widget<CsvExportDialog>(find.byType(CsvExportDialog)).scope;
    expect(scope.shown, {'b0', 'b1'});
    await close(tester);
  });

  testWidgets('an empty one says that it fills itself', (tester) async {
    await open(tester, smart: {
      'Lent': const SmartRules(rules: [SmartRule.flag(RuleKind.onLoan)]),
    });
    await choose(tester, 'Choose a shelf', 'Lent');
    expect(find.text('No books match this shelf’s rules'), findsOneWidget);
    // And does, with nobody touching the shelf.
    // One write: a second would wait for the query the first one sets off,
    // which waits for the test's clock.
    await tester.runAsync(() => repo.db.into(repo.db.loans).insert(
        LoansCompanion.insert(id: 'l', copyId: 'copy', borrower: 'Ana')));
    await settle(tester);
    expect(shown(tester).toSet(), {'Book 04'});
    await close(tester);
  });

  testWidgets('one from a newer Vellum is not shown as empty', (tester) async {
    await open(tester, smart: {
      'Later': lent,
      'Partly': SmartRules.parse('{"v":1,"match":"any","rules":'
          '[{"rule":"pages","cmp":"under","n":250},{"rule":"mood"}]}'),
      'Much later': SmartRules.parse('{"v":2,"what":"ever"}'),
    });
    await choose(tester, 'Choose a shelf', 'Partly');
    expect(shown(tester).toSet(), {'Book 00', 'Book 01'});
    expect(find.textContaining('books may be missing'), findsOneWidget);

    await choose(tester, 'Choose a shelf', 'Later');
    expect(find.text('This shelf needs a newer Vellum'), findsOneWidget);
    expect(find.text('No books match this shelf’s rules'), findsNothing);
    await tap(tester, find.text('Edit rules'));
    expect(find.text('A rule this version of Vellum does not understand'),
        findsOneWidget);
    expect(find.text('No books match'), findsNothing);
    // Changing the rest keeps it.
    await tap(tester, find.text('How many'));
    await tap(tester, find.text('The first 20'));
    await tap(tester, find.text('Save'));
    final later =
        (await shelves(tester)).singleWhere((s) => s.name == 'Later');
    expect(later.rules, contains('{"rule":"mood"}'));
    expect(later.rules, contains('"limit":20'));

    await choose(tester, 'Choose a shelf', 'Much later');
    await tap(tester, find.text('Edit rules'));
    expect(find.text('Add a rule'), findsNothing);
    expect(canSave(tester), isFalse);
    await close(tester);
  });
}
