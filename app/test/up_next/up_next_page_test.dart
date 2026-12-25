// "Up next" on screen: the list that is put in order by hand, by keyboard and
// by screen reader, and the ways a book gets on it and off it.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/account/user_profile.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/main.dart';
import 'package:vellum/server/connection_store.dart';
import 'package:vellum/settings/app_settings.dart';
import 'package:vellum/settings/book_face.dart';
import 'package:vellum/shelf/shelf_view.dart';
import 'package:vellum/up_next/up_next_page.dart';

const _secureStorageChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

void main() {
  late Directory dir;
  late LibraryRepository repo;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_up_next_page');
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

  /// The whole app, with four books and [listed] of them on the list.
  Future<void> open(
    WidgetTester tester, {
    List<String> listed = const ['a', 'b', 'c'],
    Set<String> reading = const {},
    BookFace face = BookFace.spine,
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Widget app;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      for (final (id, title) in [
        ('a', 'Austerlitz'),
        ('b', 'Beloved'),
        ('c', 'Carol'),
        ('d', 'Dune'),
      ]) {
        await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
              id: id,
              title: title,
              readingProgress: Value(reading.contains(id) ? .5 : null),
              lastReadAt: Value(reading.contains(id) ? DateTime(2026) : null),
            ));
      }
      await repo.upNext.add(listed);
      SharedPreferences.setMockInitialValues(
          {'settings.hasSeenFirstRun': true});
      final settings = await AppSettingsStore.load();
      await settings.setBookFace(face);
      app = VellumApp(
        repository: repo,
        profile: await UserProfileStore.load(),
        settings: settings,
        connection: await ServerConnection.load(),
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

  Future<List<String>> saved(WidgetTester tester) async =>
      (await tester.runAsync(() async =>
          [for (final b in await repo.upNext.books()) b.id]))!;

  Future<void> openList(WidgetTester tester) async {
    await tester.tap(find.text('Up next'));
    await settle(tester);
    expect(find.byType(UpNextPage), findsOneWidget);
  }

  /// A book's row on the list page. By the row's own title, because a cover
  /// made from the title says it too.
  Finder row(String title) => find.byWidgetPredicate((w) =>
      w is ListTile && w.title is Text && (w.title! as Text).data == title);

  /// The titles on the list page, from the top.
  List<String> rows(WidgetTester tester) {
    final titles = [
      for (final t in ['Austerlitz', 'Beloved', 'Carol', 'Dune'])
        if (row(t).evaluate().isNotEmpty) t,
    ];
    double top(String t) =>
        tester.getTopLeft(row(t)).dy;
    return titles..sort((x, y) => top(x).compareTo(top(y)));
  }

  Future<void> menu(WidgetTester tester, String title, String item) async {
    await tester.tap(find.byTooltip('Options for “$title”'));
    await settle(tester);
    await tester.tap(find.text(item));
    await settle(tester);
  }

  group('the list', () {
    testWidgets('a book dragged by its handle stays where it is dropped',
        (tester) async {
      await open(tester);
      await openList(tester);
      expect(rows(tester), ['Austerlitz', 'Beloved', 'Carol']);
      final drag = await tester
          .startGesture(tester.getCenter(find.byIcon(Icons.drag_handle).first));
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 10; i++) {
        await drag.moveBy(const Offset(0, 16));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await drag.up();
      await settle(tester);
      expect(rows(tester), ['Beloved', 'Carol', 'Austerlitz']);
      expect(await saved(tester), ['b', 'c', 'a']);
      await close(tester);
    });

    testWidgets('the menu moves a book, and offers no move that does nothing',
        (tester) async {
      await open(tester);
      await openList(tester);
      await menu(tester, 'Austerlitz', 'Move down');
      expect(rows(tester), ['Beloved', 'Austerlitz', 'Carol']);
      await menu(tester, 'Carol', 'Move to the top');
      expect(rows(tester), ['Carol', 'Beloved', 'Austerlitz']);
      await menu(tester, 'Austerlitz', 'Move up');
      expect(await saved(tester), ['c', 'a', 'b']);

      await tester.tap(find.byTooltip('Options for “Carol”'));
      await settle(tester);
      bool enabled(String label) => tester
          .widget<PopupMenuItem<VoidCallback>>(
              find.widgetWithText(PopupMenuItem<VoidCallback>, label))
          .enabled;
      expect(enabled('Move up'), isFalse);
      expect(enabled('Move to the top'), isFalse);
      expect(enabled('Move down'), isTrue);
      await close(tester);
    });

    testWidgets('Alt and the arrows move the focused book, which keeps focus',
        (tester) async {
      await open(tester);
      await openList(tester);
      FocusNode nodeOf(String title) => tester
          .widget<ListTile>(row(title))
          .focusNode!;
      nodeOf('Austerlitz').requestFocus();
      await tester.pump();
      Future<void> alt(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await settle(tester);
      }

      await alt(LogicalKeyboardKey.arrowDown);
      await alt(LogicalKeyboardKey.arrowDown);
      await alt(LogicalKeyboardKey.arrowDown);
      expect(rows(tester), ['Beloved', 'Carol', 'Austerlitz']);
      expect(nodeOf('Austerlitz').hasFocus, isTrue);
      await alt(LogicalKeyboardKey.arrowUp);
      expect(await saved(tester), ['b', 'a', 'c']);
      await close(tester);
    });

    testWidgets('a screen reader can move a row', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester);
      await openList(tester);
      final node = tester.getSemantics(row('Beloved'));
      final labels = <String, int>{};
      void collect(SemanticsNode n) {
        for (final id
            in n.getSemanticsData().customSemanticsActionIds ?? const <int>[]) {
          labels[CustomSemanticsAction.getAction(id)!.label!] = id;
        }
      }

      for (SemanticsNode? n = node; n != null; n = n.parent) {
        collect(n);
      }
      expect(labels.keys, containsAll(['Move up', 'Move down']));
      handle.dispose();
      await close(tester);
    });

    testWidgets('a book taken off can be put back in its place',
        (tester) async {
      await open(tester);
      await openList(tester);
      await menu(tester, 'Beloved', 'Remove from Up next');
      expect(rows(tester), ['Austerlitz', 'Carol']);
      expect(find.text('Removed from Up next'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(rows(tester), ['Austerlitz', 'Beloved', 'Carol']);
      await close(tester);
    });

    testWidgets('says how to fill it when it is empty', (tester) async {
      await open(tester, listed: ['a']);
      await openList(tester);
      await menu(tester, 'Austerlitz', 'Remove from Up next');
      expect(find.text('Nothing up next'), findsOneWidget);
      await close(tester);
    });
  });

  group('on the main window', () {
    testWidgets('stands after what is being read, covers out', (tester) async {
      await open(tester, listed: ['b', 'a', 'c'], reading: {'d', 'a'});
      final reading = tester.getTopLeft(find.text('Continue reading')).dx;
      final next = tester.getTopLeft(find.text('Up next')).dx;
      expect(reading, lessThan(next));
      // Two being read and two waiting; "a" is not shown twice.
      expect(find.byType(CoverFace), findsNWidgets(4));
      await close(tester);
    });

    testWidgets('is not there with an empty list, and hides with the cross',
        (tester) async {
      await open(tester, listed: const []);
      expect(find.text('Up next'), findsNothing);
      await tester.runAsync(() => repo.upNext.add(['c']));
      await settle(tester);
      expect(find.text('Up next'), findsOneWidget);
      await tester.tap(find.byTooltip('Hide for now'));
      await settle(tester);
      expect(find.text('Up next'), findsNothing);
      await close(tester);
    });

    testWidgets('its title opens the list from the list view too',
        (tester) async {
      await open(tester, face: BookFace.list);
      await openList(tester);
      expect(rows(tester), ['Austerlitz', 'Beloved', 'Carol']);
      await close(tester);
    });

    testWidgets('a selection is added in the order it was ticked, or taken off',
        (tester) async {
      await open(tester, listed: const []);
      await tester.longPress(find.byType(BookSpine).at(2));
      await settle(tester);
      await tester.tap(find.byType(BookSpine).at(0));
      await settle(tester);
      await tester.tap(find.text('Add to Up next'));
      await settle(tester);
      expect(await saved(tester), ['c', 'a']);
      expect(find.text('Added 2 books to Up next'), findsOneWidget);
      expect(find.text('Move to trash'), findsNothing,
          reason: 'the selection is over');

      await tester.longPress(find.byType(BookSpine).at(0));
      await settle(tester);
      await tester.tap(find.text('Remove from Up next'));
      await settle(tester);
      expect(await saved(tester), ['c']);
      await close(tester);
    });
  });

  group('on a book\'s page', () {
    testWidgets('the bar adds the book and takes it off', (tester) async {
      await open(tester, listed: const []);
      await tester.tap(find.byType(BookSpine).last);
      await settle(tester);
      await tester.tap(find.byTooltip('Add to Up next'));
      await settle(tester);
      expect(await saved(tester), ['d']);
      await tester.tap(find.byTooltip('Remove from Up next'));
      await settle(tester);
      expect(await saved(tester), isEmpty);
      await close(tester);
    });

    testWidgets('finishing the book takes it off, with an undo',
        (tester) async {
      await open(tester);
      await tester.tap(find.byType(BookSpine).at(1));
      await settle(tester);
      await tester.tap(find.text('Unread'));
      await settle(tester);
      await tester.tap(find.text('Finished').last);
      await settle(tester);
      expect(await saved(tester), ['a', 'c']);
      // The main window, still there under the page, has the message too.
      expect(find.text('Finished. “Beloved” was removed from Up next.').last,
          findsOneWidget);
      await tester.tap(find.text('Undo').last);
      await settle(tester);
      expect(await saved(tester), ['a', 'b', 'c']);
      await close(tester);
    });
  });
}
