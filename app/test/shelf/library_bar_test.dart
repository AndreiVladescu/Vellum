// The main screen's bottom bar and first shelf ("The bookcase"): every control
// that used to be in the app bar, the chip row and the floating buttons is on
// the bar and works, on one row and on two; the search field survives the
// keyboard; books in progress stand at the start of the first shelf; and the
// books are sized so whole rows fit.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/account/user_profile.dart';
import 'package:vellum/app_drawer.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/main.dart';
import 'package:vellum/server/connection_store.dart';
import 'package:vellum/settings/app_settings.dart';
import 'package:vellum/settings/shelf_group_by.dart';
import 'package:vellum/settings/shelf_sort.dart';
import 'package:vellum/shelf/library_bar.dart';
import 'package:vellum/shelf/series_page.dart';
import 'package:vellum/shelf/shelf_view.dart';

const _secureStorageChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late AppSettingsStore settings;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_bar');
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

  /// Twenty books; the first is half read, one has a genre, one is finished,
  /// and there is one shelf holding one book.
  Future<void> open(WidgetTester tester, Size size, {int books = 20}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Widget app;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      final db = repo.db;
      for (var i = 0; i < books; i++) {
        await db.into(db.books).insert(BooksCompanion.insert(
              id: 'b$i',
              title: 'Book ${'$i'.padLeft(2, '0')}',
              needsPush: const Value(false),
              readerNotesNeedsPush: const Value(false),
              createdAt: Value(DateTime(2026, 1, 1 + i)),
              status: Value(i == 1 ? 'finished' : 'unread'),
              readingProgress: Value(i == 0 ? 0.5 : null),
              lastReadPage: Value(i == 0 ? 120 : null),
              lastReadAt: Value(i == 0 ? DateTime(2026, 2, 1) : null),
            ));
      }
      await db.into(db.shelves).insert(
          ShelvesCompanion.insert(id: 's', name: 'Favourites'));
      await repo.addToShelf('b3', 's');
      await repo.addGenre('b2', 'Poetry');
      SharedPreferences.setMockInitialValues(
          {'settings.hasSeenFirstRun': true});
      settings = await AppSettingsStore.load();
      final profile = await UserProfileStore.load();
      final connection = await ServerConnection.load();
      app = MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: LibraryPage(
          repository: repo,
          profile: profile,
          settings: settings,
          connection: connection,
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

  const wide = Size(1910, 1000);
  const phone = Size(420, 900);

  /// The books on the shelf itself, by title.
  Set<String> shown(WidgetTester tester) => {
        for (final s in tester.widgetList<BookSpine>(find.byType(BookSpine)))
          s.book.title,
      };

  Future<void> choose(WidgetTester tester, String button, String item) async {
    await tester.tap(find.byTooltip(button));
    await settle(tester);
    // A menu opens inside the window.
    final choice = find.widgetWithText(MenuItemButton, item);
    final rect = tester.getRect(choice);
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(tester.view.physicalSize.height));
    await tester.tap(choice);
    await settle(tester);
  }

  for (final (name, size) in [('one row', wide), ('two rows', phone)]) {
    testWidgets('$name: books can be narrowed to a language', (tester) async {
      await open(tester, size);
      expect(find.byTooltip('Genre and language'), findsNothing,
          reason: 'nothing to choose between');
      await tester.runAsync(() async {
        await repo.db.customUpdate(
            "UPDATE books SET language = CASE id WHEN 'b4' THEN 'ro' "
            "WHEN 'b5' THEN 'ro' WHEN 'b6' THEN 'grc' END",
            updates: {repo.db.books});
      });
      await settle(tester);

      Future<void> pick(String row, String language) async {
        await tester.tap(find.byTooltip('Genre and language'));
        await settle(tester);
        await tester.tap(find.widgetWithText(SubmenuButton, row));
        await settle(tester);
        final choice = find.widgetWithText(MenuItemButton, language);
        final rect = tester.getRect(choice);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(size.width));
        await tester.tap(choice);
        await settle(tester);
      }

      await pick('Language: Any', 'Romanian');
      expect(shown(tester), {'Book 04', 'Book 05'});
      expect(find.widgetWithText(InputChip, 'Romanian'), findsOneWidget);

      await pick('Language: Romanian', 'Ancient Greek');
      expect(shown(tester), {'Book 06'});

      await tester.tap(find.descendant(
          of: find.byType(InputChip), matching: find.byIcon(Icons.clear)));
      await settle(tester);
      expect(shown(tester).length, greaterThan(3));
      await close(tester);
    });

    testWidgets('$name: every filter works and can be cleared', (tester) async {
      await open(tester, size);
      final onPhone = size == phone;

      await choose(tester, 'Filter by reading status', 'Finished');
      expect(shown(tester), {'Book 01'});
      await choose(tester, 'Filter by reading status', 'Any status');

      await choose(tester, 'Filter by genre', 'Poetry');
      expect(shown(tester), {'Book 02'});
      expect(find.byType(InputChip), findsOneWidget);
      await choose(tester, 'Filter by genre', 'All genres');
      expect(shown(tester).length, greaterThan(1));

      await choose(tester, 'Choose a shelf', 'Favourites');
      expect(shown(tester), {'Book 03'});
      expect(settings.selectedShelfId, 's');
      await choose(tester, 'Choose a shelf', 'All books');
      expect(settings.selectedShelfId, isNull);

      final sort = onPhone ? 'Sort and group' : 'Sort';
      await choose(tester, sort, 'Sort by author');
      expect(settings.shelfSort, ShelfSort.author);
      await choose(tester, onPhone ? sort : 'Group by', 'By genre');
      expect(settings.shelfGroupBy, ShelfGroupBy.genre);

      expect(find.byTooltip('Scan an ISBN barcode'), findsOneWidget);
      expect(find.text(onPhone ? 'Add' : 'Add book'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }

  testWidgets('a shelf can be renamed or deleted from the shelf menu',
      (tester) async {
    await open(tester, wide);
    await tester.tap(find.byTooltip('Choose a shelf'));
    await settle(tester);
    await tester.tap(find.byTooltip('Shelf options'));
    await settle(tester);
    expect(find.text('Rename shelf'), findsOneWidget);
    expect(find.text('New shelf'), findsNothing, reason: 'the menu closed');
    await close(tester);
  });

  testWidgets('phone: search opens in the bar and keeps the shelf as it was',
      (tester) async {
    await open(tester, phone);
    expect(find.byType(TextField), findsNothing);

    await tester.tap(find.byTooltip('Search'));
    await settle(tester);
    final before = tester.widget<BookSpine>(find.byType(BookSpine).last).scale;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await settle(tester);
    expect(tester.getRect(find.byType(TextField)).bottom, lessThan(110),
        reason: 'the bar is at the top, clear of the keyboard');
    expect(tester.widget<BookSpine>(find.byType(BookSpine).last).scale, before,
        reason: 'books keep their size when the keyboard comes up');

    await tester.enterText(find.byType(TextField), 'Book 07');
    await settle(tester);
    expect(shown(tester), {'Book 07'});

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.tap(find.byTooltip('Close search'));
    await settle(tester);
    expect(find.byType(TextField), findsNothing);
    expect(shown(tester).length, greaterThan(1));
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('Ctrl+F reaches the search field on a phone-sized window',
      (tester) async {
    await open(tester, phone);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
    await close(tester);
  });

  testWidgets('ticking a book swaps the bar for what you can do with it',
      (tester) async {
    await open(tester, wide);
    await tester.longPress(find.byType(BookSpine).last);
    await settle(tester);
    expect(find.byType(LibraryBar), findsNothing);
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.text('Move to trash'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel'));
    await settle(tester);
    expect(find.byType(LibraryBar), findsOneWidget);
    await close(tester);
  });

  testWidgets('the menu can stand beside the shelf, and be hidden again',
      (tester) async {
    await open(tester, wide);
    expect(tester.getRect(find.byType(LibraryBar)).topLeft, Offset.zero);
    final spines = tester.widgetList(find.byType(BookSpine)).length;

    await tester.tap(find.byTooltip('Open navigation menu'));
    await settle(tester);
    expect(settings.menuShown, isTrue, reason: 'remembered');
    final menu = tester.getRect(find.byType(AppDrawer));
    expect(menu.left, 0);
    expect(tester.getRect(find.byType(LibraryBar)).left, menu.right);
    expect(find.byType(BookSpine), findsNWidgets(spines));
    expect(find.byTooltip('Open navigation menu'), findsNothing);

    // It stays while you use the app, and leads back to the shelf.
    await tester.tap(find.text('Physical'));
    await settle(tester);
    expect(find.byType(AppDrawer), findsOneWidget);
    expect(find.byType(BookSpine), findsNothing);
    await tester.tap(find.text('My shelf'));
    await settle(tester);
    expect(find.byType(BookSpine), findsNWidgets(spines));

    await tester.tap(find.text('Series'));
    await settle(tester);
    expect(find.byType(SeriesPage), findsOneWidget);
    Navigator.of(tester.element(find.byType(SeriesPage))).pop();
    await settle(tester);
    expect(find.byType(AppDrawer), findsOneWidget);

    await tester.tap(find.byTooltip('Hide menu'));
    await settle(tester);
    expect(find.byType(AppDrawer), findsNothing);
    expect(settings.menuShown, isFalse);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('a narrow window opens the menu over the shelf even so',
      (tester) async {
    await open(tester, phone);
    await tester.runAsync(() => settings.setMenuShown(true));
    await settle(tester);
    expect(find.byType(AppDrawer), findsNothing);
    await tester.tap(find.byTooltip('Open navigation menu'));
    await settle(tester);
    expect(find.byType(Drawer), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  group('the first shelf', () {
    testWidgets('wide: in progress, recently added and the library share it',
        (tester) async {
      await open(tester, wide);
      final reading = tester.getRect(find.text('Continue reading'));
      final added = tester.getRect(find.text('Recently added'));
      final all = tester.getRect(find.text('All books').last);
      expect(added.top, reading.top);
      expect(all.top, reading.top);
      expect(find.text('Page 120'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      // Every book is there once, plus the three newest again.
      expect(find.byType(BookSpine), findsNWidgets(20 + 3));

      await tester.tap(find.byTooltip('Hide for now'));
      await settle(tester);
      expect(find.text('Continue reading'), findsNothing);
      expect(find.byType(BookSpine), findsNWidgets(20));
      await close(tester);
    });

    testWidgets('phone: the library starts on the next shelf', (tester) async {
      await open(tester, phone);
      expect(
        tester.getRect(find.text('All books').last).top,
        greaterThan(tester.getRect(find.text('Continue reading')).bottom),
      );
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('a search shows its matches once, and nothing else',
        (tester) async {
      await open(tester, wide);
      // "Book 0" matches ten books, the one being read among them.
      await tester.enterText(find.byType(TextField), 'Book 0');
      await tester.pump(const Duration(milliseconds: 200));
      await settle(tester);
      expect(find.text('Continue reading'), findsNothing);
      expect(find.text('Recently added'), findsNothing);
      expect(find.byType(BookSpine), findsNWidgets(10));

      await tester.enterText(find.byType(TextField), '');
      await tester.pump(const Duration(milliseconds: 200));
      await settle(tester);
      expect(find.text('Continue reading'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a small library does not show its newest books twice',
        (tester) async {
      await open(tester, wide, books: 5);
      expect(find.text('Continue reading'), findsOneWidget);
      expect(find.text('Recently added'), findsNothing);
      expect(find.byType(BookSpine), findsNWidgets(5));
      await close(tester);
    });
  });

  test('books are sized so whole rows fit, and never far from normal', () {
    for (var height = 300.0; height <= 2200; height += 7) {
      final scale = shelfScaleFor(height);
      expect(scale, inInclusiveRange(minShelfScale - 0.01, maxShelfScale));
      if (height < 700) continue; // too short to always divide evenly
      // Top space, named boards, plain boards and gaps, as the shelf draws it.
      double used(int rows) =>
          10 + rows * 175 * scale + 48 + (rows - 2) * 14 + (rows - 1) * 26;
      final rows = [
        for (var n = 2; n < 14; n++)
          if (used(n) <= height) n,
      ].last;
      expect(height - used(rows), lessThan(45), reason: 'at $height');
    }
  });

  testWidgets('filters that match nothing are named', (tester) async {
    await open(tester, wide);
    await choose(tester, 'Filter by reading status', 'Abandoned');
    expect(shown(tester), isEmpty);
    expect(find.text('No books marked “Abandoned”.'), findsOneWidget);

    await choose(tester, 'Filter by genre', 'Poetry');
    expect(find.text('No books match these filters.'), findsOneWidget);

    await choose(tester, 'Filter by reading status', 'Any status');
    expect(shown(tester), {'Book 02'});
    await choose(tester, 'Filter by genre', 'All genres');
    await tester.enterText(find.byType(TextField), 'zzz');
    await settle(tester);
    expect(find.text('No books match “zzz”.'), findsOneWidget);
    await close(tester);
  });

  for (final way in ['Escape', 'Close search']) {
    testWidgets('$way right after typing really clears the search',
        (tester) async {
      await open(tester, way == 'Escape' ? wide : phone);
      if (way != 'Escape') {
        await tester.tap(find.byTooltip('Search'));
        await settle(tester);
      }
      final all = shown(tester);
      await tester.enterText(find.byType(TextField), 'Book 07');
      await tester.pump(const Duration(milliseconds: 60));
      if (way == 'Escape') {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await tester.tap(find.byTooltip(way));
      }
      await settle(tester);
      expect(shown(tester), all);
      await close(tester);
    });
  }

  testWidgets('a ticked book that a sync removes is no longer counted',
      (tester) async {
    await open(tester, wide);
    Future<void> remove(Book book) => tester.runAsync(() async {
          await repo.deleteBook(book, recordTombstone: false);
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
    final spines = find.byType(BookSpine);
    final first = tester.widget<BookSpine>(spines.at(4)).book;
    final second = tester.widget<BookSpine>(spines.at(5)).book;
    await tester.longPress(spines.at(4));
    await settle(tester);
    await tester.tap(spines.at(5));
    await settle(tester);
    expect(find.text('2 selected'), findsOneWidget);

    await remove(first);
    await settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
    // The last one gone ends the selection, and the usual bar is back.
    await remove(second);
    await settle(tester);
    expect(find.textContaining('selected'), findsNothing);
    expect(find.byTooltip('Choose a shelf'), findsOneWidget);
    await close(tester);
  });
}
