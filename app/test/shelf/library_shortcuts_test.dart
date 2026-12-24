// The main window's keyboard shortcuts: they work before a search, after every
// way of leaving one, and after coming back from a book; typing in a field
// never sets one off; and coming back from a book never raises the keyboard.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/account/user_profile.dart';
import 'package:vellum/add_book/add_book_page.dart';
import 'package:vellum/book_detail/book_detail_page.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/main.dart';
import 'package:vellum/server/connection_store.dart';
import 'package:vellum/settings/app_settings.dart';
import 'package:vellum/settings/book_face.dart';
import 'package:vellum/shelf/book_list_view.dart';
import 'package:vellum/shelf/command_palette.dart';
import 'package:vellum/shelf/shelf_view.dart';

const _secureStorageChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late AppSettingsStore settings;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_shortcuts');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, (call) async => null);
  });
  tearDown(() {
    dir.deleteSync(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, null);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3)));
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  Future<void> open(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Widget app;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      for (var i = 0; i < 20; i++) {
        await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
              id: 'b$i',
              title: 'Book ${'$i'.padLeft(2, '0')}',
              needsPush: const Value(false),
              readerNotesNeedsPush: const Value(false),
            ));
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

  const wide = Size(1910, 1000);
  const phone = Size(420, 900);

  Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
  }

  Future<void> search(WidgetTester tester, String text) async {
    await ctrl(tester, LogicalKeyboardKey.keyF);
    await tester.enterText(find.byType(TextField), text);
    await tester.pump(const Duration(milliseconds: 200));
    await settle(tester);
  }

  /// Ctrl+K opens the palette and Ctrl+F puts the cursor in the search box.
  Future<void> expectShortcutsWork(WidgetTester tester) async {
    await ctrl(tester, LogicalKeyboardKey.keyK);
    expect(find.byType(CommandPalette), findsOneWidget, reason: 'Ctrl+K');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(CommandPalette), findsNothing);
    await ctrl(tester, LogicalKeyboardKey.keyF);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue, reason: 'Ctrl+F');
  }

  final leaving = <String, Future<void> Function(WidgetTester)>{
    'Escape': (t) => t.sendKeyEvent(LogicalKeyboardKey.escape),
    'a click on the empty shelf': (t) =>
        t.tapAt(const Offset(1700, 900), kind: PointerDeviceKind.mouse),
    'opening a match and coming back': (t) async {
      await t.tap(find.byType(BookSpine).last);
      await settle(t);
      await t.tap(find.byTooltip('Back to shelf'));
    },
    'the other tab and back': (t) async {
      await t.tap(find.text('Physical').first);
      await settle(t);
      await t.tap(find.text('Shelf').first);
    },
  };
  for (final MapEntry(key: how, value: leave) in leaving.entries) {
    testWidgets('shortcuts work after a search left by $how', (tester) async {
      await open(tester, wide);
      await search(tester, 'Book 1');
      await leave(tester);
      await settle(tester);
      await expectShortcutsWork(tester);
      await close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  }

  testWidgets('shortcuts work after the narrow window closes its search field',
      (tester) async {
    await open(tester, const Size(800, 900));
    await search(tester, 'Book 1');
    await tester.tap(find.byTooltip('Close search'));
    await settle(tester);
    expect(find.byType(TextField), findsNothing);
    await expectShortcutsWork(tester);
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('shortcuts work after opening a book from the list',
      (tester) async {
    await open(tester, wide);
    await tester.runAsync(() => settings.setBookFace(BookFace.list));
    await settle(tester);
    await search(tester, 'Book 1');
    await tester.tap(find.descendant(
        of: find.byType(BookListView), matching: find.text('Book 12')));
    await settle(tester);
    await tester.tap(find.byTooltip('Back to shelf'));
    await settle(tester);
    await expectShortcutsWork(tester);
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('typing in a field sets no shortcut off', (tester) async {
    await open(tester, wide);
    const letters = [
      LogicalKeyboardKey.keyK,
      LogicalKeyboardKey.keyN,
      LogicalKeyboardKey.keyI,
      LogicalKeyboardKey.keyB,
      LogicalKeyboardKey.keyF,
      LogicalKeyboardKey.comma,
    ];
    final face = settings.bookFace;
    Future<void> type() async {
      for (final key in letters) {
        await tester.sendKeyEvent(key);
      }
      await settle(tester);
    }

    await ctrl(tester, LogicalKeyboardKey.keyF);
    await type();
    expect(find.byType(CommandPalette), findsNothing);
    expect(find.byType(AddBookPage), findsNothing);
    expect(settings.bookFace, face);
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue, reason: 'still typing in the box');

    // In a field over the shelf, not even a command key reaches the shelf.
    await ctrl(tester, LogicalKeyboardKey.keyK);
    await type();
    await ctrl(tester, LogicalKeyboardKey.keyN);
    await ctrl(tester, LogicalKeyboardKey.keyB);
    expect(find.byType(CommandPalette), findsOneWidget);
    expect(find.byType(AddBookPage), findsNothing);
    expect(settings.bookFace, face);
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  for (final face in [BookFace.spine, BookFace.list]) {
    testWidgets('back from a book found by searching, no keyboard: ${face.name}',
        (tester) async {
      await open(tester, phone);
      await tester.runAsync(() => settings.setBookFace(face));
      await settle(tester);
      await tester.tap(find.byTooltip('Search'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'Book 1');
      await tester.pump(const Duration(milliseconds: 200));
      await settle(tester);
      expect(tester.testTextInput.isVisible, isTrue);

      final book = face == BookFace.list
          ? find.descendant(
              of: find.byType(BookListView), matching: find.text('Book 12'))
          : find.byType(BookSpine).last;
      await tester.tap(book);
      await settle(tester);
      expect(find.byType(BookDetailPage), findsOneWidget);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.binding.handlePopRoute();
      await settle(tester);

      expect(find.byType(BookDetailPage), findsNothing);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
          isFalse);
      await close(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }
}
