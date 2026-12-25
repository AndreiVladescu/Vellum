// Editing a room through the real editor page: what happens to the books and
// ornaments around the one thing you changed. Books here are 400 pages, about
// 2.2 cm thick, and stand on a shelf at 1 m unless a test says otherwise.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/physical/environment_editor_page.dart';
import 'package:vellum/physical/physical_metrics.dart';
import 'package:vellum/physical/room_measure.dart';
import 'package:vellum/physical/room_painter.dart';
import 'package:vellum/physical/room_prop.dart';
import 'package:vellum/settings/app_settings.dart';
import 'package:vellum/shelf/shelf_view.dart' show SpineFace;

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late String env;

  setUp(() => dir = Directory.systemTemp.createTempSync('vellum_room_edit'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<T> db<T>(WidgetTester tester, Future<T> Function() body) async =>
      (await tester.runAsync(body)) as T;

  /// Opens a room holding what [fill] puts in it, out of books b0, b1, …
  Future<void> open(
    WidgetTester tester,
    Future<void> Function() fill, {
    int books = 4,
  }) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late AppSettingsStore settings;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      for (var i = 0; i < books; i++) {
        await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
              id: 'b$i',
              title: 'Book $i',
              pageCount: const Value(400),
              needsPush: const Value(false),
            ));
      }
      SharedPreferences.setMockInitialValues({});
      settings = await AppSettingsStore.load();
      env = await repo.layout.createEnvironment('Study');
      await fill();
    });
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: EnvironmentEditorPage(
        repository: repo,
        settings: settings,
        environmentId: env,
        environmentName: 'Study',
      ),
    ));
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    await tester.runAsync(() => repo.db.close());
  }

  Finder spine(int i) =>
      find.ancestor(of: find.text('Book $i'), matching: find.byType(SpineFace));

  /// Where every book is, trashed ones included, as metres.
  Future<Map<String, Rect>> boxes(WidgetTester tester) => db(tester, () async {
        final placed = await repo.layout
            .watchPlacedBooks(env, withTrashed: true)
            .first;
        return {
          for (final pb in placed)
            pb.book.id: () {
              final p = pb.placement;
              final thick = PhysicalMetrics.thickness(pb.book,
                  format: BookFormat.byKey(p.format),
                  override: p.widthOverride);
              final tall = PhysicalMetrics.height(pb.book,
                  format: BookFormat.byKey(p.format),
                  override: p.heightOverride);
              final flat = p.rotation == 90;
              return Rect.fromLTWH(
                  p.x, p.y, flat ? tall : thick, flat ? thick : tall);
            }(),
        };
      });

  void expectNoOverlap(Map<String, Rect> boxes) {
    final all = boxes.entries.toList();
    for (var i = 0; i < all.length; i++) {
      for (var j = i + 1; j < all.length; j++) {
        expect(all[i].value.overlaps(all[j].value.deflate(0.0001)), isFalse,
            reason: '${all[i].key} and ${all[j].key}: $boxes');
      }
    }
  }

  Future<void> shelf({double x2 = 2, double y = 1}) =>
      repo.layout.addShelf(env, x1: 0, y1: y, x2: x2, y2: y);

  const thickness = 0.0222;

  /// Opens the shelf's own menu, by its plank just right of book [i].
  Future<void> shelfMenu(WidgetTester tester, int i, String item) async {
    await tester.tapAt(
        tester.getRect(spine(i)).bottomRight + const Offset(60, 4),
        buttons: kSecondaryButton);
    await settle(tester);
    await tester.tap(find.text(item));
    await settle(tester);
  }

  group('a book in the trash', () {
    testWidgets('is not drawn, and comes back where it stood', (tester) async {
      await open(tester, () async {
        await shelf();
        for (var i = 0; i < 3; i++) {
          await repo.layout.placeBook(env, 'b$i', x: thickness * i, y: 1);
        }
      });
      final before = await boxes(tester);
      await db(tester, () => repo.trashBook('b1'));
      await settle(tester);
      expect(spine(1), findsNothing);
      expect(spine(2), findsOneWidget);
      // What the stocktake and publishing read.
      final seen = await db(
          tester, () => repo.layout.watchPlacedBooks(env).first);
      expect({for (final pb in seen) pb.book.id}, {'b0', 'b2'});

      await db(tester, () => repo.restoreBook('b1'));
      await settle(tester);
      expect(spine(1), findsOneWidget);
      expect(await boxes(tester), before);
      await close(tester);
    });

    testWidgets('keeps its place from the books moved meanwhile',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
        await repo.layout.placeBook(env, 'b1', x: 0.1 + thickness, y: 1);
        await repo.layout.placeBook(env, 'b2', x: 0.6, y: 1);
        await repo.trashBook('b1');
      });
      // Drop book 2 right on the gap.
      await tester.tapAt(tester.getCenter(spine(2)));
      await settle(tester);
      final from = tester.getCenter(spine(2));
      final gap = tester.getRect(spine(0)).centerRight + const Offset(4, -6);
      // A mouse: its slop is 2 px, so the drag starts on the thin book.
      final drag =
          await tester.startGesture(from, kind: PointerDeviceKind.mouse);
      await drag.moveBy(const Offset(-2.5, 0));
      await tester.pump();
      for (var i = 1; i <= 10; i++) {
        await drag.moveTo(Offset.lerp(from, gap, i / 10)!);
        await tester.pump();
      }
      await drag.up();
      await settle(tester);

      final after = await boxes(tester);
      expect(after['b2']!.left, lessThan(0.3), reason: 'it did move');
      expectNoOverlap(after);
      await close(tester);
    });

    testWidgets('falls with the shelf it stood on', (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
        await repo.layout.placeBook(env, 'b1', x: 0.3, y: 1);
        await repo.trashBook('b1');
      });
      await shelfMenu(tester, 0, 'Delete this segment');
      final after = await boxes(tester);
      expect(after['b0']!.top, 0);
      expect(after['b1']!.top, 0, reason: 'not left in mid-air');
      await close(tester);
    });
  });

  group('ornaments', () {
    Future<Map<String, Offset>> props(WidgetTester tester) => db(
        tester,
        () async => {
              for (final p in await repo.layout.watchProps(env).first)
                p.kind: Offset(p.x, p.y),
            });

    testWidgets('fall like the books when their shelf is deleted',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await shelf(x2: 0.8, y: 0.4);
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
        await repo.layout.placeBook(env, 'b1', x: 1.2, y: 1);
        await repo.layout.addProp(env, kind: PropKind.vase, x: 0.5, y: 1);
        await repo.layout.addProp(env, kind: PropKind.clock, x: 1.5, y: 1);
      });
      await shelfMenu(tester, 1, 'Delete this segment');
      final books = await boxes(tester);
      expect((books['b0']!.top, books['b1']!.top), (0.4, 0));
      expect(await props(tester), {
        'vase': const Offset(0.5, 0.4), // onto the shelf below
        'clock': const Offset(1.5, 0), // past its end, to the floor
      });
      await close(tester);
    });

    testWidgets('go along when their shelf is moved in its dialog',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
        await repo.layout.addProp(env, kind: PropKind.vase, x: 0.5, y: 1);
      });
      await shelfMenu(tester, 0, 'Edit this segment…');
      await tester.enterText(
          find.descendant(
              of: find.byType(AlertDialog), matching: find.byType(TextField))
              .at(2),
          '1.3');
      await tester.tap(find.byType(FilledButton).last);
      await settle(tester);
      expect((await boxes(tester))['b0']!.top, closeTo(1.3, 1e-9));
      expect((await props(tester))['vase']!.dy, closeTo(1.3, 1e-9));
      await close(tester);
    });

    testWidgets('stay on their shelf when a book leaves it',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
        await repo.layout.addProp(env, kind: PropKind.vase, x: 0.5, y: 1);
      });
      await tester.tapAt(tester.getCenter(spine(0)));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.delete_outline).last);
      await settle(tester);
      expect(await boxes(tester), isEmpty);
      expect((await props(tester))['vase'], const Offset(0.5, 1));
      await close(tester);
    });
  });

  group('on the wall and the floor', () {
    // The room opens at 300 px to the metre, its (0, 0) 40 px in from the left
    // and 90 px up from the bottom of the canvas.
    Offset at(WidgetTester tester, double x, double y) =>
        Offset(40 + x * 300, 800 - 90 - y * 300);

    Future<RoomProp> only(WidgetTester tester, PropKind kind) => db(
        tester,
        () async => (await repo.layout.watchProps(env).first)
            .singleWhere((p) => p.kind == kind.name));

    testWidgets('nothing pushes books about, falls, or rides a shelf',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
        await repo.layout.placeBook(env, 'b1', x: 0.6, y: 1);
        // Both across the shelf, the picture with its foot right on it.
        await repo.layout
            .addProp(env, kind: PropKind.framedPicture, x: 0.3, y: 1);
        await repo.layout.addProp(env, kind: PropKind.floorLamp, x: 1, y: 0);
      });
      await shelfMenu(tester, 0, 'Tidy this shelf…');
      await tester.tap(find.text('By title'));
      await settle(tester);
      final after = await boxes(tester);
      expect(after['b1']!.left, closeTo(thickness, 0.001),
          reason: 'packed straight through both');
      await shelfMenu(tester, 1, 'Edit this segment…');
      await tester.enterText(
          find.descendant(
              of: find.byType(AlertDialog), matching: find.byType(TextField))
              .at(2),
          '0.6');
      await tester.tap(find.byType(FilledButton).last);
      await settle(tester);
      expect((await boxes(tester))['b0']!.top, closeTo(0.6, 1e-9));
      final picture = await only(tester, PropKind.framedPicture);
      final lamp = await only(tester, PropKind.floorLamp);
      expect((picture.x, picture.y), (0.3, 1.0));
      expect((lamp.x, lamp.y), (1.0, 0.0));
      await close(tester);
    });

    testWidgets('a picture stays where it is dragged, a lamp on the floor',
        (tester) async {
      await open(tester, () async {
        await shelf(x2: 0.5);
        await repo.layout
            .addProp(env, kind: PropKind.framedPicture, x: 1, y: 1);
        await repo.layout.addProp(env, kind: PropKind.floorLamp, x: 2, y: 0);
      });
      await tester.dragFrom(at(tester, 1.2, 1.2), const Offset(150, -90));
      await settle(tester);
      final picture = await only(tester, PropKind.framedPicture);
      expect(picture.x, closeTo(1.5, 0.07));
      expect(picture.y, closeTo(1.3, 0.07));
      await tester.dragFrom(at(tester, 2.2, 0.5), const Offset(150, -90));
      await settle(tester);
      final lamp = await only(tester, PropKind.floorLamp);
      expect(lamp.x, closeTo(2.5, 0.07));
      expect(lamp.y, 0);
      await close(tester);
    });

    testWidgets('they go behind the shelves until brought in front',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.5, y: 1);
        await repo.layout.addProp(env, kind: PropKind.armchair, x: 0.1, y: 0.4);
      });
      Iterable<PropKind> behind() => tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((p) => p.painter)
          .whereType<RoomPainter>()
          .single
          .pieces
          .map((p) => p.kind);
      expect(behind(), [PropKind.armchair]);
      // The book in front of it is what a right-click reaches.
      await tester.tapAt(tester.getCenter(spine(0)), buttons: kSecondaryButton);
      await settle(tester);
      expect(find.text('Open book'), findsOneWidget);
      await tester.tapAt(const Offset(900, 100));
      await settle(tester);

      await tester.tapAt(at(tester, 0.3, 0.6), buttons: kSecondaryButton);
      await settle(tester);
      await tester.tap(find.text('Bring in front of the shelves'));
      await settle(tester);
      expect(behind(), isEmpty);
      expect(find.byType(PropArt), findsOneWidget);
      await tester.tapAt(tester.getCenter(spine(0)), buttons: kSecondaryButton);
      await settle(tester);
      expect(find.text('Send behind the shelves'), findsOneWidget,
          reason: 'now the chair is on top');
      await tester.tap(find.text('Send behind the shelves'));
      await settle(tester);
      expect(behind(), [PropKind.armchair]);
      await close(tester);
    });

    testWidgets('a colour and a size picked in the sheet go on the ornament',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.62, y: 1);
        await repo.layout.addProp(env, kind: PropKind.vase, x: 0.5, y: 1);
      });
      await tester.tapAt(tester.getCenter(find.byType(PropArt)),
          buttons: kSecondaryButton);
      await settle(tester);
      await tester.tap(find.text('Colour and size…'));
      await settle(tester);
      await tester.tap(find.text('Sea'));
      await settle(tester);
      var vase = await only(tester, PropKind.vase);
      expect(vase.color, PropColor.sea.argb);
      expect((vase.x, vase.widthM), (0.5, PropKind.vase.width));

      await tester.drag(find.byType(Slider), const Offset(1000, 0));
      await settle(tester);
      vase = await only(tester, PropKind.vase);
      expect(vase.widthM, closeTo(PropKind.vase.width * 1.6, 1e-9));
      expect(vase.heightM, closeTo(PropKind.vase.height * 1.6, 1e-9));
      expect(vase.y, 1);
      final solid = PropKind.vase.solidSpan(vase.x, vase.widthM);
      final book = (await boxes(tester))['b0']!;
      expect(solid.x + solid.w <= book.left + 1e-6 || solid.x >= book.right,
          isTrue,
          reason: 'it grew into the book');

      await tester.tap(find.text('Normal size'));
      await tester.tap(find.text('Match the room'));
      await settle(tester);
      vase = await only(tester, PropKind.vase);
      expect(vase.color, isNull);
      expect(vase.x, closeTo(0.5, 1e-9));
      expect(vase.widthM, closeTo(PropKind.vase.width, 1e-9));
      await close(tester);
    });

    testWidgets('one added from the picker is not put behind a bookcase',
        (tester) async {
      await open(tester, () async {
        // Across the middle of the view.
        for (final y in [0.4, 0.8, 1.2, 1.6]) {
          await repo.layout.addShelf(env, x1: 1, y1: y, x2: 2, y2: y);
        }
        await repo.layout.addShelf(env,
            x1: 1, y1: 0, x2: 1, y2: 1.6, kind: ShelfKind.panel);
        await repo.layout.addShelf(env,
            x1: 2, y1: 0, x2: 2, y2: 1.6, kind: ShelfKind.panel);
      });
      Future<void> add(String name) async {
        await tester.tap(find.byIcon(Icons.more_vert));
        await settle(tester);
        await tester.tap(find.text('Add a decoration…'));
        await settle(tester);
        await tester.scrollUntilVisible(find.text(name), 200,
            scrollable: find
                .descendant(
                    of: find.byType(CustomScrollView),
                    matching: find.byType(Scrollable))
                .first);
        await tester.tap(find.text(name));
        await settle(tester);
      }

      await add('Wall clock');
      final clock = await only(tester, PropKind.wallClock);
      expect(clock.x + clock.widthM <= 1 || clock.x >= 2 || clock.y >= 1.6,
          isTrue,
          reason: 'at ${clock.x}, ${clock.y}');
      await add('Armchair');
      final chair = await only(tester, PropKind.armchair);
      expect(chair.y, 0);
      expect(chair.x + chair.widthM <= 1 || chair.x >= 2, isTrue,
          reason: 'at ${chair.x}');
      await add('Globe');
      expect((await only(tester, PropKind.globe)).y, isIn([0.4, 0.8, 1.2, 1.6]));
      await close(tester);
    });
  });

  group('tidying a shelf', () {
    Future<void> tidy(WidgetTester tester, int beside) async {
      await shelfMenu(tester, beside, 'Tidy this shelf…');
      await tester.tap(find.text('By title'));
      await settle(tester);
    }

    testWidgets('goes around a divider and an ornament', (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.addShelf(env,
            x1: 0.05, y1: 1, x2: 0.05, y2: 1.4, kind: ShelfKind.divider);
        await repo.layout
            .addProp(env, kind: PropKind.bookend, x: 0.1, y: 1);
        for (var i = 0; i < 6; i++) {
          await repo.layout.placeBook(env, 'b$i', x: 0.9 - 0.1 * i, y: 1);
        }
      }, books: 6);
      await tidy(tester, 0);
      final after = await boxes(tester);
      expectNoOverlap(after);
      for (final MapEntry(key: id, value: box) in after.entries) {
        for (final (from, to) in [(0.05, 0.068), (0.1, 0.12)]) {
          expect(box.right <= from + 0.0006 || box.left >= to - 0.0006, isTrue,
              reason: '$id at $box stands in $from–$to');
        }
      }
      final order = after.keys.toList()
        ..sort((a, b) => after[a]!.left.compareTo(after[b]!.left));
      expect(order, ['b0', 'b1', 'b2', 'b3', 'b4', 'b5']);
      await close(tester);
    });

    testWidgets('and so does adding books', (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout
            .addProp(env, kind: PropKind.bookend, x: 0.03, y: 1);
        await repo.layout.placeBook(env, 'b0', x: 0.6, y: 1);
      });
      await shelfMenu(tester, 0, 'Add books to this shelf…');
      await tester.tap(find.text('Select these 3'));
      await settle(tester);
      await tester.tap(find.text('Add 3'));
      await settle(tester);
      final after = await boxes(tester);
      expect(after, hasLength(4));
      expectNoOverlap(after);
      for (final box in after.values) {
        expect(box.right <= 0.0306 || box.left >= 0.0494, isTrue,
            reason: '$box stands in the bookend');
      }
      await close(tester);
    });

    testWidgets('changes nothing when they would no longer fit',
        (tester) async {
      // By title the fat book comes first. It is too wide for the part left
      // of the divider, and past it there is no room for the others as well.
      await open(tester, () async {
        await shelf(x2: 0.13);
        await repo.layout.addShelf(env,
            x1: 0.05, y1: 1, x2: 0.05, y2: 1.4, kind: ShelfKind.divider);
        await repo.layout.placeBook(env, 'b1', x: 0.0, y: 1);
        await repo.layout.placeBook(env, 'b2', x: 0.0225, y: 1);
        await repo.layout.placeBook(env, 'b0', x: 0.07, y: 1);
        final placed = await repo.layout.watchPlacedBooks(env).first;
        final fat = placed.firstWhere((pb) => pb.book.id == 'b0').placement;
        await repo.layout
            .updatePlacement(fat.id, widthOverride: const Value(0.055));
      }, books: 3);
      final before = await boxes(tester);
      await tester.tapAt(
          tester.getRect(spine(1)).bottomLeft + const Offset(-8, 4),
          buttons: kSecondaryButton);
      await settle(tester);
      await tester.tap(find.text('Tidy this shelf…'));
      await settle(tester);
      await tester.tap(find.text('By title'));
      await settle(tester);
      expect(find.textContaining('nothing was changed'), findsOneWidget);
      expect(await boxes(tester), before);
      await close(tester);
    });

    testWidgets('leaves no hole for a trashed book, and keeps it a place',
        (tester) async {
      await open(tester, () async {
        await shelf();
        for (var i = 0; i < 4; i++) {
          await repo.layout.placeBook(env, 'b$i', x: 0.5 - 0.1 * i, y: 1);
        }
        await repo.trashBook('b1');
      });
      await tidy(tester, 0);
      expect(find.text('Tidied 3 of 3 books.'), findsOneWidget);
      final after = await boxes(tester);
      expect(after['b2']!.left, closeTo(after['b0']!.right, 1e-9));
      expect(after['b1']!.left, closeTo(after['b3']!.right, 1e-9));
      await close(tester);
    });
  });

  group('laying a book flat', () {
    Future<void> turn(WidgetTester tester, int i) async {
      await tester.tapAt(tester.getCenter(spine(i)));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.rotate_90_degrees_cw));
      await settle(tester);
    }

    testWidgets('on a full shelf leaves it as it was', (tester) async {
      await open(tester, () async {
        await shelf(x2: 0.7, y: 0.4);
        await shelf(x2: 0.7);
        for (var i = 0; i < 30; i++) {
          await repo.layout.placeBook(env, 'b$i', x: 0.0225 * i, y: 1);
        }
      }, books: 30);
      final before = await boxes(tester);
      await turn(tester, 14);
      expect(find.textContaining('nothing was changed'), findsOneWidget);
      expect(await boxes(tester), before);
      await close(tester);
    });

    testWidgets('with room beside it lies on the same shelf, and stands up again',
        (tester) async {
      await open(tester, () async {
        await shelf(y: 0.4);
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
        await repo.layout.placeBook(env, 'b1', x: 0.1 + thickness, y: 1);
      });
      await turn(tester, 1);
      var after = await boxes(tester);
      expect(after['b1']!.width, greaterThan(after['b1']!.height));
      expect(after['b1']!.top, 1);
      expectNoOverlap(after);

      await tester.tap(find.byIcon(Icons.rotate_90_degrees_cw));
      await settle(tester);
      after = await boxes(tester);
      expect(after['b1']!.width, lessThan(after['b1']!.height));
      expect(after['b1']!.top, 1);
      expectNoOverlap(after);
      await close(tester);
    });

    testWidgets('works on the floor, clear of the book beside it',
        (tester) async {
      await open(tester, () async {
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 0);
        await repo.layout.placeBook(env, 'b1', x: 0.1 + thickness, y: 0);
      });
      await turn(tester, 0);
      final after = await boxes(tester);
      expect(after['b0']!.width, greaterThan(after['b0']!.height));
      expect(after['b0']!.top, 0);
      expectNoOverlap(after);
      await close(tester);
    });
  });

  group('a thicker book', () {
    Future<void> thickness(WidgetTester tester, int i, String cm) async {
      await tester.tapAt(tester.getCenter(spine(i)));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.straighten));
      await settle(tester);
      await tester.enterText(
          find
              .descendant(
                  of: find.byType(AlertDialog),
                  matching: find.byType(TextField))
              .first,
          cm);
      await tester.tap(find.text('Save'));
      await settle(tester);
    }

    testWidgets('pushes its neighbours along', (tester) async {
      await open(tester, () async {
        await shelf();
        for (var i = 0; i < 3; i++) {
          await repo.layout.placeBook(env, 'b$i', x: 0.1 + 0.0225 * i, y: 1);
        }
      });
      await thickness(tester, 0, '8');
      final after = await boxes(tester);
      expect(after['b0']!.left, 0.1);
      expect(after['b0']!.width, closeTo(0.08, 1e-9));
      expect(after['b1']!.left, closeTo(0.18, 1e-9));
      expectNoOverlap(after);
      await close(tester);
    });

    testWidgets('stays as it was when the shelf is full', (tester) async {
      await open(tester, () async {
        await shelf(x2: 0.095);
        for (var i = 0; i < 4; i++) {
          await repo.layout.placeBook(env, 'b$i', x: 0.0225 * i, y: 1);
        }
      });
      final before = await boxes(tester);
      await thickness(tester, 1, '8');
      expect(find.textContaining('nothing was changed'), findsOneWidget);
      expect(await boxes(tester), before);
      await close(tester);
    });
  });

  group('undo and redo', () {
    Future<void> press(WidgetTester tester, LogicalKeyboardKey key,
        {bool shift = false}) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(key);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
    }

    Future<Map<String, Offset>> props(WidgetTester tester) => db(
        tester,
        () async => {
              for (final p in await repo.layout.watchProps(env).first)
                p.kind: Offset(p.x, p.y),
            });

    testWidgets('one step takes back a removal and the stack it brought down',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
        await repo.layout.placeBook(env, 'b1', x: 0.1, y: 1);
        final placed = await repo.layout.watchPlacedBooks(env).first;
        for (final (i, pb) in placed.indexed) {
          await repo.layout.updatePlacement(pb.placement.id,
              rotation: 90, y: 1 + i * thickness);
        }
        await repo.layout.settleRoom(env);
      });
      final before = await boxes(tester);
      expect(before.values.map((b) => b.top).toSet(), hasLength(2));
      await tester.tapAt(tester.getCenter(spine(0)));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.delete_outline).last);
      await settle(tester);
      final after = await boxes(tester);
      expect(after.keys, ['b1']);
      expect(after['b1']!.top, 1);

      await press(tester, LogicalKeyboardKey.keyZ);
      expect(await boxes(tester), before);
      expect(spine(0), findsOneWidget);
      await press(tester, LogicalKeyboardKey.keyY);
      expect(await boxes(tester), after);
      await tester.tap(find.byTooltip('Undo (Ctrl+Z)'));
      await settle(tester);
      expect(await boxes(tester), before);
      await press(tester, LogicalKeyboardKey.keyZ, shift: true);
      expect(await boxes(tester), after);
      await close(tester);
    });

    testWidgets('a shelf dragged with what stands on it is one step',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
        await repo.layout.addProp(env, kind: PropKind.vase, x: 0.5, y: 1);
        final id = (await repo.layout.watchShelves(env).first).single.id;
        await repo.layout.setAnchored(env, [id], anchored: false);
      });
      final before = await boxes(tester);
      final drag = await tester.startGesture(
          tester.getRect(spine(0)).bottomRight + const Offset(30, 2),
          kind: PointerDeviceKind.mouse);
      await drag.moveBy(const Offset(3, 0));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await drag.moveBy(const Offset(10, -15));
        await tester.pump();
      }
      await drag.up();
      await settle(tester);
      expect((await boxes(tester))['b0']!.top, greaterThan(1.2));

      await press(tester, LogicalKeyboardKey.keyZ);
      expect(await boxes(tester), before);
      expect((await props(tester))['vase'], const Offset(0.5, 1));
      final left = await db(
          tester, () => repo.layout.watchShelves(env).first);
      expect((left.single.x1, left.single.y1), (0, 1));
      expect(tester
          .widget<IconButton>(find.ancestor(
              of: find.byIcon(Icons.undo), matching: find.byType(IconButton)))
          .onPressed, isNull);
      await close(tester);
    });

    testWidgets('covers an ornament added from the menu and a wall colour',
        (tester) async {
      await open(tester, () async => shelf());
      Future<void> more(String item) async {
        await tester.tap(find.byTooltip('More'));
        await settle(tester);
        await tester.tap(find.text(item));
        await settle(tester);
      }

      tester.view.physicalSize = const Size(1000, 1200);
      await settle(tester);
      await more('Put something on a shelf…');
      await tester.tap(find.text('Vase'));
      await settle(tester);
      expect(await props(tester), hasLength(1));
      await more('Wall and floor…');
      await tester.tap(find.text('Sage'));
      await settle(tester);
      // Not while the sheet is open: it would change colours under it.
      await press(tester, LogicalKeyboardKey.keyZ);
      Future<int?> wall() => db(tester,
          () async => (await repo.layout.environment(env))!.wallColor);
      expect(await wall(), 0xFFBFC9BA);
      await tester.tapAt(const Offset(500, 100));
      await settle(tester);

      await press(tester, LogicalKeyboardKey.keyZ);
      expect(await wall(), isNull);
      expect(
          tester
              .widgetList<CustomPaint>(find.byType(CustomPaint))
              .map((w) => w.painter)
              .whereType<RoomPainter>()
              .single
              .wallColor,
          isNull);
      await press(tester, LogicalKeyboardKey.keyZ);
      expect(await props(tester), isEmpty);
      await close(tester);
    });

    testWidgets('leaves the keys to the search field while it has them',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
      });
      await tester.tapAt(tester.getCenter(spine(0)));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.delete_outline).last);
      await settle(tester);
      await tester.tap(find.byIcon(Icons.search));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'dune');
      await press(tester, LogicalKeyboardKey.keyZ);
      expect(await boxes(tester), isEmpty);
      await tester.tap(find.byIcon(Icons.close));
      await settle(tester);
      await press(tester, LogicalKeyboardKey.keyZ);
      expect(await boxes(tester), hasLength(1));
      await close(tester);
    });

    testWidgets('on a phone the buttons are over the room, once needed',
        (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
      });
      tester.view.physicalSize = const Size(360, 780);
      await settle(tester);
      expect(find.byIcon(Icons.undo), findsNothing);
      await tester.tapAt(tester.getCenter(spine(0)));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.delete_outline).last);
      await settle(tester);
      expect(await boxes(tester), isEmpty);
      await tester.tap(find.byTooltip('Undo'));
      await settle(tester);
      expect(await boxes(tester), hasLength(1));
      await close(tester);
    });

    testWidgets('takes back what a stocktake removed', (tester) async {
      await open(tester, () async {
        await shelf();
        await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
      });
      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.tap(find.text('Stocktake this room…'));
      await settle(tester);
      await tester.tap(find.text('Finish'));
      await settle(tester);
      await tester.tap(find.text('Remove from map'));
      await settle(tester);
      await tester.tap(find.byType(FilledButton).last);
      await settle(tester);
      expect(await boxes(tester), isEmpty);
      await tester.pageBack();
      await settle(tester);
      await press(tester, LogicalKeyboardKey.keyZ);
      expect(await boxes(tester), hasLength(1));
      await close(tester);
    });
  });
}
