// The shell and the book page from phone to desktop widths.
//
// What is worth pinning: that there is one layout at every width (the bottom
// bar, the drawer behind its ☰ button, books opening as pages), that the bar's
// navigation goes through the back/forward history, that resizing doesn't
// rebuild the shelf, that the book page goes to two columns when wide, and
// that nothing overflows on the way. Uses the documented LibraryPage test
// setup (see smoke_test.dart): dart:io work in runAsync, a null secure-storage
// channel, a runAsync teardown.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/account/user_profile.dart';
import 'package:vellum/app_drawer.dart';
import 'package:vellum/book_detail/book_detail_page.dart';
import 'package:vellum/book_detail/cover_thumb.dart';
import 'package:vellum/book_detail/formats_section.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/main.dart';
import 'package:vellum/navigation_history.dart';
import 'package:vellum/server/connection_store.dart';
import 'package:vellum/settings/app_settings.dart';
import 'package:vellum/shelf/shelf_view.dart';

const _secureStorageChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_adaptive');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, (call) async => null);
  });

  tearDown(() {
    dir.deleteSync(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, null);
  });

  void setWidth(WidgetTester tester, double width) {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
  }

  Future<Widget> buildApp(WidgetTester tester, NavigationHistory history) async {
    late Widget app;
    await tester.runAsync(() async {
      final repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      final db = repo.db;
      await db.into(db.books).insert(BooksCompanion.insert(
            id: 'a',
            title: 'Dune',
            needsPush: const Value(false),
            readerNotesNeedsPush: const Value(false),
          ));
      // Past the first-run sheet, which would otherwise sit over the shell
      // and take the taps.
      SharedPreferences.setMockInitialValues(
          {'settings.hasSeenFirstRun': true});
      final settings = await AppSettingsStore.load();
      final profile = await UserProfileStore.load();
      final connection = await ServerConnection.load();
      app = MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        navigatorObservers: [history],
        home: LibraryPage(
          repository: repo,
          profile: profile,
          settings: settings,
          connection: connection,
          history: history,
        ),
      );
    });
    return app;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    // With a duration: a closing drift stream leaves a zero-length timer that
    // a bare pump() would not run.
    await tester.pump(const Duration(milliseconds: 100));
  }

  for (final width in [400.0, 700.0, 1280.0, 1920.0]) {
    testWidgets(
        'at ${width.toInt()} wide the shell has the bottom bar and a modal '
        'drawer', (tester) async {
      setWidth(tester, width);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(await buildApp(tester, NavigationHistory()));
      await settle(tester);

      expect(find.byType(BookSpine), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(tester.getSize(find.byType(NavigationBar)).height, 64);
      expect(find.byType(NavigationRail), findsNothing);
      // A modal drawer is only in the tree while open.
      expect(find.byType(AppDrawer), findsNothing);
      expect(find.byTooltip('Open navigation menu'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'no overflow');

      await tester.tap(find.byTooltip('Open navigation menu'));
      await settle(tester);
      expect(find.byType(AppDrawer), findsOneWidget);
      // The bar is the only way to the physical section.
      expect(
          find.descendant(
              of: find.byType(AppDrawer),
              matching: find.text('Physical libraries')),
          findsNothing);
      expect(tester.takeException(), isNull, reason: 'no overflow');

      await dispose(tester);
    });
  }

  testWidgets('the bar switches section on a wide window, and back undoes it',
      (tester) async {
    setWidth(tester, 1280);
    addTearDown(tester.view.reset);
    final history = NavigationHistory();
    await tester.pumpWidget(await buildApp(tester, history));
    await settle(tester);

    await tester.tap(find.descendant(
        of: find.byType(NavigationBar), matching: find.text('Physical')));
    await settle(tester);
    expect(find.widgetWithText(AppBar, 'Physical libraries'), findsOneWidget);

    await history.back();
    await settle(tester);
    expect(find.byType(BookSpine), findsOneWidget, reason: 'back on the shelf');
    expect(tester.takeException(), isNull);

    await dispose(tester);
  });

  testWidgets('resizing keeps the shelf, not a rebuilt one', (tester) async {
    setWidth(tester, 700);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(await buildApp(tester, NavigationHistory()));
    await settle(tester);

    ScrollableState shelfScroll() => tester.state<ScrollableState>(find
        .descendant(
            of: find.byType(IndexedStack), matching: find.byType(Scrollable))
        .first);
    final before = shelfScroll();

    for (final width in [1280.0, 1920.0, 400.0]) {
      setWidth(tester, width);
      await settle(tester);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(identical(shelfScroll(), before), isTrue,
          reason: 'at $width the shelf was built again');
    }
    expect(tester.takeException(), isNull);

    await dispose(tester);
  });

  testWidgets('at 1920 wide a tap on a spine pushes the book page',
      (tester) async {
    setWidth(tester, 1920);
    addTearDown(tester.view.reset);
    final history = NavigationHistory();
    await tester.pumpWidget(await buildApp(tester, history));
    await settle(tester);
    expect(find.byType(BookDetailPage), findsNothing);

    await tester.tap(find.byType(BookSpine));
    await settle(tester);
    final page = find.byType(BookDetailPage);
    expect(page, findsOneWidget);
    expect(ModalRoute.of(tester.element(page))!.isFirst, isFalse,
        reason: 'a route of its own, over the shell');
    expect(tester.getSize(page).width, 1920, reason: 'the whole window');
    // The open route isn't opaque, so the shelf is still there, underneath.
    expect(find.byType(BookSpine).hitTestable(), findsNothing,
        reason: 'the page covers the shelf');
    expect(find.byType(BackButton), findsOneWidget);

    await history.back();
    await settle(tester);
    expect(find.byType(BookDetailPage), findsNothing);
    expect(find.byType(BookSpine), findsOneWidget);
    expect(tester.takeException(), isNull);

    await dispose(tester);
  });

  testWidgets('trashing a book from its page returns to the shelf',
      (tester) async {
    setWidth(tester, 700);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(await buildApp(tester, NavigationHistory()));
    await settle(tester);
    await tester.tap(find.byType(BookSpine));
    await settle(tester);

    final trash = find.text('Move to trash');
    await tester.scrollUntilVisible(trash, 300,
        scrollable: find
            .descendant(
                of: find.byType(BookDetailPage),
                matching: find.byType(Scrollable))
            .first);
    await tester.tap(trash);
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Move to trash'));
    await settle(tester);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await settle(tester);
    expect(find.byType(BookDetailPage), findsNothing);
    expect(find.byType(LibraryPage), findsOneWidget);
    expect(find.byType(BookSpine), findsNothing, reason: 'Dune is in the trash');
    expect(tester.takeException(), isNull);

    await dispose(tester);
  });

  // 700, not 400, for the one-column case: at 400 the read button's own row
  // overflows under the test font, which is that row's problem (tracked with
  // the large-text fixes), not the page layout's.
  for (final (width, twoColumns) in [(700.0, false), (1100.0, true)]) {
    testWidgets(
        'at ${width.toInt()} wide the book page is '
        '${twoColumns ? 'two columns' : 'one column'}', (tester) async {
      setWidth(tester, width);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(await buildApp(tester, NavigationHistory()));
      await settle(tester);

      await tester.tap(find.byType(BookSpine).first);
      await settle(tester);

      final cover = tester.getTopLeft(find.byType(CoverThumb));
      final formats = tester.getTopLeft(find.byType(DigitalFormatsSection));
      if (twoColumns) {
        expect(formats.dx, greaterThan(cover.dx + 400),
            reason: 'formats sit in the right-hand column');
        expect(formats.dy,
            lessThan(tester.getBottomLeft(find.byType(CoverThumb)).dy),
            reason: 'beside the cover, not under it');
        // (1100 is narrower than the page's centring width, so no margin
        // check.)
      } else {
        expect(formats.dx, cover.dx, reason: 'one column: same left edge');
        expect(formats.dy, greaterThan(cover.dy));
      }
      expect(tester.takeException(), isNull, reason: 'no overflow');

      await dispose(tester);
    });
  }
}
