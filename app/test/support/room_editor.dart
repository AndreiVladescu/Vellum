import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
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
import 'package:vellum/settings/app_settings.dart';
import 'package:vellum/shelf/shelf_view.dart' show SpineFace;

/// How thick the books of a [RoomEditor] are: 400 pages.
const bookThickness = 400 * 40 / 720 / 1000;

/// The real room editor over an in-memory library of books b0, b1, … titled
/// "Book 0", "Book 1", …
class RoomEditor {
  RoomEditor._(this.tester, this.dir);

  final WidgetTester tester;
  final Directory dir;
  late final LibraryRepository repo;
  late final AppSettingsStore settings;
  late final String env;

  LayoutRepository get layout => repo.layout;

  static Future<RoomEditor> open(
    WidgetTester tester,
    Future<void> Function(RoomEditor room) fill, {
    int books = 4,
    Size size = const Size(1000, 800),
    Locale? locale,
    ThemeData? theme,
    double textScale = 1,
    Future<String?> Function(RoomEditor room)? focus,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('vellum_room');
    addTearDown(() => dir.deleteSync(recursive: true));
    final room = RoomEditor._(tester, dir);
    String? focusId;
    await tester.runAsync(() async {
      room.repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      for (var i = 0; i < books; i++) {
        await room.repo.db.into(room.repo.db.books).insert(
              BooksCompanion.insert(
                id: 'b$i',
                title: 'Book $i',
                pageCount: const Value(400),
                needsPush: const Value(false),
              ),
            );
      }
      SharedPreferences.setMockInitialValues({});
      room.settings = await AppSettingsStore.load();
      room.env = await room.layout.createEnvironment('Study');
      await fill(room);
      focusId = await focus?.call(room);
    });
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      theme: theme,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: EnvironmentEditorPage(
        repository: room.repo,
        settings: room.settings,
        environmentId: room.env,
        environmentName: 'Study',
        focusPlacementId: focusId,
      ),
    ));
    await room.settle();
    return room;
  }

  Future<void> close() async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle();
    await tester.runAsync(() => repo.db.close());
  }

  Future<void> settle() async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<T> run<T>(Future<T> Function() body) async =>
      (await tester.runAsync(body)) as T;

  // ---- filling it, before it is on screen ----------------------------------

  Future<String> shelf({
    double x1 = 0,
    double x2 = 2,
    double y = 1,
    String? label,
    bool locked = true,
  }) async {
    await layout.addShelf(env, x1: x1, y1: y, x2: x2, y2: y, label: label);
    return _newest(locked: locked);
  }

  Future<String> upright(double x, double from, double to,
      {ShelfKind kind = ShelfKind.panel}) async {
    await layout.addShelf(env, x1: x, y1: from, x2: x, y2: to, kind: kind);
    return _newest();
  }

  final _known = <String>{};
  Future<String> _newest({bool locked = true}) async {
    final id = (await layout.watchShelves(env).first)
        .firstWhere((s) => _known.add(s.id))
        .id;
    if (!locked) await layout.setAnchored(env, [id], anchored: false);
    return id;
  }

  /// Puts book [i] at ([x], [y]), standing or [flat].
  Future<String> book(int i,
      {required double x, double y = 1, bool flat = false, double? thick}) async {
    await layout.placeBook(env, 'b$i', x: x, y: y);
    final id = (await layout.watchPlacedBooks(env, withTrashed: true).first)
        .lastWhere((pb) => pb.book.id == 'b$i')
        .placement
        .id;
    if (flat) await layout.updatePlacement(id, rotation: 90);
    if (thick != null) {
      await layout.updatePlacement(id, widthOverride: Value(thick));
    }
    return id;
  }

  // ---- looking at it -------------------------------------------------------

  Finder spine(int i) =>
      find.ancestor(of: find.text('Book $i'), matching: find.byType(SpineFace));

  RoomPainter get painter => tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((w) => w.painter)
      .whereType<RoomPainter>()
      .single;

  /// Where a point of the room is on the screen.
  Offset at(double x, double y) {
    final canvas = tester.getTopLeft(find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is RoomPainter));
    final p = painter;
    return canvas +
        p.origin +
        Offset(x * p.scale, -y * p.scale);
  }

  /// Where every book is, in metres: `top` is its bottom edge, y growing up.
  Future<Map<String, Rect>> boxes() => run(() async => {
        for (final pb
            in await layout.watchPlacedBooks(env, withTrashed: true).first)
          pb.book.id: () {
            final f = footprintOf(pb.placement, pb.book);
            return Rect.fromLTWH(pb.placement.x, pb.placement.y, f.w, f.h);
          }(),
      });

  Future<Map<String, Offset>> props() => run(() async => {
        for (final p in await layout.watchProps(env).first)
          p.kind: Offset(p.x, p.y),
      });

  Future<List<PhysicalShelf>> shelves() =>
      run(() => layout.watchShelves(env).first);

  void expectNoOverlap(Map<String, Rect> boxes) {
    final all = boxes.entries.toList();
    for (var i = 0; i < all.length; i++) {
      for (var j = i + 1; j < all.length; j++) {
        expect(all[i].value.overlaps(all[j].value.deflate(0.0006)), isFalse,
            reason: '${all[i].key} and ${all[j].key}: $boxes');
      }
    }
  }

  // ---- working on it -------------------------------------------------------

  Future<void> select(int i) async {
    await tester.tapAt(tester.getCenter(spine(i)));
    await settle();
  }

  Future<void> menuAt(Offset where, String item) async {
    await tester.tapAt(where, buttons: kSecondaryButton);
    await settle();
    await tester.tap(find.text(item));
    await settle();
  }

  Future<void> drag(Offset from, Offset to,
      {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    final g = await tester.startGesture(from, kind: kind);
    // Small steps, as a hand makes: a drag is recognised a few pixels in.
    final steps = ((to - from).distance / 3).ceil();
    for (var i = 1; i <= steps; i++) {
      await g.moveTo(Offset.lerp(from, to, i / steps)!);
      await tester.pump(const Duration(milliseconds: 8));
    }
    await g.up();
    await settle();
  }
}
