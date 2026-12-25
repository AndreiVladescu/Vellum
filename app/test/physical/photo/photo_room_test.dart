// From a photo to a room: the arithmetic of the plan, and which copies the
// books in it use when it is written.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/physical/photo/photo_room.dart';
import 'package:vellum/physical/photo/seen_shelf.dart';
import 'package:vellum/physical/physical_metrics.dart';
import 'package:vellum/physical/room_measure.dart' show ShelfKind;
import 'package:vellum/physical/room_prop.dart';

Book book(String id, {int? pages}) => Book(
      id: id,
      title: id,
      pageCount: pages,
      needsPush: true, syncExcluded: false, readerNotesNeedsPush: false,
      statusNeedsPush: false, statusInferred: false, needsProgressPush: false,
      status: 'unread', readCount: 0, //
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

SeenBook at(double x, double top, double bottom, {double wide = 20}) =>
    SeenBook(box: PhotoBox(x - wide / 2, top, x + wide / 2, bottom), text: 'x');

SeenBook lying(double left, double right, double y) => SeenBook(
    box: PhotoBox(left, y - 10, right, y + 10), pose: SeenPose.flat, text: 'x');

SeenShelf shelf(List<SeenBook> books,
        {List<SeenOrnament> ornaments = const [],
        List<double> dividers = const []}) =>
    SeenShelf(
      box: books.map((b) => b.box).reduce((a, b) => a.union(b)),
      books: books,
      ornaments: ornaments,
      dividers: dividers,
    );

SeenPhoto photo(List<SeenShelf> shelves, {SeenBy by = SeenBy.model}) =>
    SeenPhoto(width: 1000, height: 1000, shelves: shelves, by: by);

/// No two books of a plan in the same place, all of them inside, and none in the
/// 18 mm the editor gives an upright.
void expectSound(PhotoRoomPlan plan) {
  for (final (i, a) in plan.books.indexed) {
    expect(a.x, greaterThanOrEqualTo(uprightThickness - 1e-6));
    for (final s in plan.segments.where((s) => s.kind == ShelfKind.divider)) {
      final level = a.y >= s.y1 - 1e-6 && a.y < s.y2;
      expect(!level || a.x + a.width <= s.x1 + 1e-6 ||
          a.x >= s.x1 + uprightThickness - 1e-6, isTrue);
    }
    expect(a.x + a.width, lessThanOrEqualTo(plan.width + 1e-6));
    for (final b in plan.books.skip(i + 1)) {
      final apart = a.x + a.width <= b.x + 1e-6 ||
          b.x + b.width <= a.x + 1e-6 ||
          a.y + a.height <= b.y + 1e-6 ||
          b.y + b.height <= a.y + 1e-6;
      expect(apart, isTrue, reason: '${a.book.id} in ${b.book.id}');
    }
  }
}

void main() {
  group('the plan', () {
    test('keeps shelves from the bottom up and books from left to right', () {
      final upper = [at(100, 0, 200), at(200, 0, 200), at(300, 0, 200)];
      final lower = [at(100, 300, 500), at(300, 300, 500)];
      final plan = planRoom(photo([shelf(upper), shelf(lower)]), {
        upper[0]: book('u0'), upper[1]: book('u1'), upper[2]: book('u2'),
        lower[0]: book('l0'), lower[1]: book('l1'), //
      });
      expectSound(plan);
      final ys = {for (final b in plan.books) b.book.id: b.y};
      expect(ys['u0'], greaterThan(ys['l0']!));
      final xs = {for (final b in plan.books) b.book.id: b.x};
      expect(xs['u0'], lessThan(xs['u1']!));
      expect(xs['u1'], lessThan(xs['u2']!));
      expect(plan.segments.where((s) => s.kind == ShelfKind.shelf), hasLength(2));
      expect(plan.segments.where((s) => s.kind == ShelfKind.panel), hasLength(2));
    });

    test('works the width out from books of known thickness', () {
      // Ten books of 500 pages standing side by side: the row is as wide as ten
      // of them, whatever the photo's size.
      final books = {for (var i = 0; i < 10; i++) at(50 + i * 30, 0, 200): book('$i', pages: 500)};
      final plan = planRoom(photo([shelf(books.keys.toList())]), books);
      final thick = PhysicalMetrics.thickness(books.values.first);
      expect(plan.scale, PhotoScale.books);
      expect(plan.width, closeTo(10 * thick, 1.5 * thick));
      expectSound(plan);
    });

    test('or from how tall they are, when no pages are known', () {
      final row = [at(100, 0, 200), at(400, 0, 200), at(700, 10, 200)];
      final plan = planRoom(photo([shelf(row)]),
          {for (final (i, b) in row.indexed) b: book('$i')});
      // 200 pixels are 20 cm, so 620 are 62.
      expect(plan.scale, PhotoScale.books);
      expect(plan.width, closeTo(0.62, 0.05));
    });

    test('guesses from a single line of print, and says so', () {
      final one = at(100, 0, 200);
      final seen = photo([shelf([one])], by: SeenBy.device);
      expect(planRoom(seen, {one: book('a')}).scale, PhotoScale.assumed);
    });

    test('leaves the place of an unknown book empty', () {
      final row = [at(100, 0, 200), at(200, 0, 200), at(900, 0, 200)];
      final plan = planRoom(
          photo([shelf(row)]), {row[0]: book('a'), row[2]: book('b')},
          width: 1);
      final [a, b] = plan.books;
      expect(b.x - (a.x + a.width), greaterThan(0.5));
    });

    test('a typed width is kept, and says what does not fit', () {
      final books = {for (var i = 0; i < 20; i++) at(50 + i * 30, 0, 200): book('$i', pages: 900)};
      final plan = planRoom(photo([shelf(books.keys.toList())]), books, width: 0.3);
      expect(plan.width, 0.3);
      expect(plan.scale, PhotoScale.typed);
      expect(plan.leftOut, isNotEmpty);
      expect(plan.books.length + plan.leftOut.length, 20);
      expectSound(plan);
    });

    test('a pile stays a pile, and books on top of a row stay there', () {
      final low = lying(100, 300, 190), high = lying(110, 290, 165);
      final stand = [at(500, 50, 200), at(530, 50, 200), at(560, 50, 200)];
      final top = lying(480, 600, 30);
      final plan = planRoom(photo([shelf([low, high, ...stand, top])]), {
        low: book('low'), high: book('high'), top: book('top'),
        for (final (i, s) in stand.indexed) s: book('s$i'), //
      }, width: 1);
      expectSound(plan);
      final by = {for (final b in plan.books) b.book.id: b};
      expect(by['low']!.flat && by['high']!.flat && by['top']!.flat, isTrue);
      expect(by['high']!.y, closeTo(by['low']!.y + by['low']!.height, 1e-6));
      expect(by['top']!.y, greaterThan(by['s1']!.y + 0.1));
    });

    test('dividers and ornaments it knows; names it does not know are left out', () {
      final row = [at(100, 0, 200), at(900, 0, 200)];
      final plan = planRoom(
          photo([
            shelf(row, dividers: [600], ornaments: const [
              SeenOrnament(kind: 'potted plant', box: PhotoBox(300, 50, 400, 200)),
              SeenOrnament(kind: 'dragon', box: PhotoBox(700, 50, 750, 200)),
            ]),
          ]),
          {row[0]: book('a'), row[1]: book('b')},
          width: 1);
      expect(plan.props.map((p) => p.kind), [PropKind.plant]);
      expect(plan.segments.where((s) => s.kind == ShelfKind.divider), hasLength(1));
    });

    test('every kind is found by its name, and the words around it', () {
      for (final kind in PropKind.values) {
        expect(propKindNamed(kind.name,
            onShelf: kind.place == PropPlace.shelf), kind);
      }
      expect(propKindNamed('small lamp'), PropKind.tableLamp);
      expect(propKindNamed('lamp', onShelf: false), PropKind.floorLamp);
      expect(propKindNamed('picture frame'), PropKind.photoFrame);
      expect(propKindNamed('picture', onShelf: false), PropKind.framedPicture);
      expect(propKindNamed('wall clock'), PropKind.wallClock);
      expect(propKindNamed('pile of laundry'), isNull);
      expect(propKindNamed(''), isNull);
    });

    test('a picture hangs beside the bookcase and a chair stands on the floor',
        () {
      final row = [for (var i = 0; i < 5; i++) at(300 + i * 30, 300, 500)];
      final seen = SeenPhoto(
        width: 1000, height: 1000, by: SeenBy.model, //
        shelves: [
          // Both said to be on the shelf, where neither can be.
          shelf(row, ornaments: const [
            SeenOrnament(kind: 'poster', box: PhotoBox(320, 350, 380, 400)),
            SeenOrnament(kind: 'mug', box: PhotoBox(430, 460, 460, 500)),
          ]),
        ],
        around: const [
          SeenOrnament(kind: 'framedPicture', box: PhotoBox(20, 100, 120, 200)),
          SeenOrnament(kind: 'armchair', box: PhotoBox(500, 300, 900, 700)),
          SeenOrnament(kind: 'unicorn', box: PhotoBox(500, 300, 900, 700)),
        ],
      );
      final plan = planRoom(
          seen, {for (final (i, b) in row.indexed) b: book('$i')}, width: 0.8);
      expect(plan.props.map((p) => p.kind), unorderedEquals([
        PropKind.mug, PropKind.framedPicture, PropKind.framedPicture,
        PropKind.armchair, //
      ]));
      for (final p in plan.props) {
        if (p.kind == PropKind.mug) {
          expect(p.y, plan.segments.first.y1);
          continue;
        }
        final clear = p.x >= 0.8 - 1e-6 || p.x + p.width <= 1e-6 ||
            p.y >= plan.height + 0.05;
        expect(clear, isTrue, reason: '${p.kind} is behind the bookcase');
        p.kind == PropKind.armchair
            ? expect(p.y, 0)
            : expect(p.y, greaterThanOrEqualTo(0.6));
      }
      expect(plan.extent.right, greaterThan(1.3));
      expectSound(plan);
    });

    test('a divider between books that touch pushes them apart', () {
      final row = [for (var i = 0; i < 6; i++) at(100 + i * 30, 0, 200)];
      final plan = planRoom(photo([shelf(row, dividers: [175])]),
          {for (final (i, b) in row.indexed) b: book('$i', pages: 500)});
      expect(plan.segments.where((s) => s.kind == ShelfKind.divider), hasLength(1));
      expect(plan.books, hasLength(6));
      expectSound(plan);
    });

    test('nothing seen is an empty plan', () {
      expect(planRoom(photo(const []), const {}).isEmpty, isTrue);
    });
  });

  group('written', () {
    late Directory dir;
    late LibraryRepository repo;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('photo-room');
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      for (final id in ['a', 'b', 'c']) {
        await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
            id: id, title: id, pageCount: const Value(400)));
      }
    });
    tearDown(() async {
      await repo.db.close();
      dir.deleteSync(recursive: true);
    });

    Future<PhotoRoomPlan> planOf(List<String> ids) async {
      final books = {
        for (final b in await repo.db.select(repo.db.books).get()) b.id: b,
      };
      final seen = {
        for (final (i, id) in ids.indexed) at(100 + i * 50, 0, 200): books[id]!,
      };
      return planRoom(photo([shelf(seen.keys.toList())]), seen, width: 1);
    }

    Future<void> copy(String id, String bookId) => repo.db
        .into(repo.db.physicalCopies)
        .insert(PhysicalCopiesCompanion.insert(id: id, bookId: bookId));
    Future<List<PhysicalCopy>> copies() =>
        repo.db.select(repo.db.physicalCopies).get();
    Future<Map<String, String>> placed(String room) async => {
          for (final p in await repo.db.select(repo.db.bookPlacements).get())
            if (p.environmentId == room) p.copyId: p.environmentId,
        };

    test('uses a copy that stands nowhere; adds one only where there is none',
        () async {
      await copy('ca', 'a');
      final room = await applyPhotoRoom(repo.layout, await planOf(['a', 'b']),
          name: 'New');
      final all = await copies();
      expect(all, hasLength(2));
      expect(all.where((c) => c.bookId == 'a').single.id, 'ca');
      expect((await placed(room)).keys, contains('ca'));
      expect((await repo.layout.environment(room))!.name, 'New');
    });

    test('a lent copy is not on the shelf', () async {
      await copy('ca', 'a');
      await repo.db.into(repo.db.loans).insert(
          LoansCompanion.insert(id: 'l', copyId: 'ca', borrower: 'Ana'));
      final [from] = await copiesFor(repo.db, await planOf(['a']));
      expect(from.source, CopySource.added);
    });

    test('a book in another room moves, or is left there', () async {
      final old = await repo.layout.createEnvironment('Old');
      await repo.layout.placeBook(old, 'a', x: 0, y: 0);
      final plan = await planOf(['a', 'b']);
      expect((await copiesFor(repo.db, plan)).first.room, 'Old');

      final without = await applyPhotoRoom(repo.layout, plan,
          name: 'One', moveFromOtherRooms: false);
      expect(await placed(old), hasLength(1));
      expect(await placed(without), hasLength(1));

      final into = await applyPhotoRoom(repo.layout, plan, name: 'Two');
      expect(await placed(old), isEmpty);
      expect(await placed(into), hasLength(2));
      expect(await copies(), hasLength(2), reason: 'no duplicates');
    });

    test('replacing empties the room, keeps every copy, and its sizes', () async {
      final room = await repo.layout.createEnvironment('Study');
      await repo.layout.placeBook(room, 'a', x: 0, y: 0);
      await repo.layout.placeBook(room, 'c', x: 1, y: 0);
      await repo.layout.addProp(room, kind: PropKind.vase, x: 0, y: 0);
      await repo.db.update(repo.db.bookPlacements).write(
          const BookPlacementsCompanion(heightOverride: Value(0.31)));
      final sizes = await givenSizes(repo.db, ['a']);
      expect(sizes['a']!.height, 0.31);
      final a = (await repo.db.select(repo.db.books).get()).first;
      final seen = at(100, 0, 200);
      await applyPhotoRoom(repo.layout,
          planRoom(photo([shelf([seen])]), {seen: a}, width: 1, sizes: sizes),
          replacing: room);
      expect(await placed(room), hasLength(1));
      expect(await copies(), hasLength(2));
      final p = (await repo.db.select(repo.db.bookPlacements).get()).single;
      expect(p.heightOverride, 0.31);
      expect(await repo.db.select(repo.db.roomProps).get(), isEmpty);
    });

    test('replacing is one step back, with copies, loans, photos and rooms',
        () async {
      final room = await repo.layout.createEnvironment('Study');
      final hall = await repo.layout.createEnvironment('Hall');
      await repo.db.into(repo.db.books).insert(
          BooksCompanion.insert(id: 'd', title: 'd', pageCount: const Value(400)));
      await repo.layout.addShelf(room, x1: 0, y1: 0.1, x2: 1, y2: 0.1);
      await repo.layout.placeBook(room, 'a', x: 0.1, y: 0.1);
      await repo.layout.placeBook(room, 'd', x: 0.2, y: 0.1);
      await repo.layout.placeBook(hall, 'b', x: 0.1, y: 0);
      await repo.layout.addProp(room, kind: PropKind.vase, x: 0.5, y: 0.1);
      await copy('loose', 'c');
      // Everything that could be lost hangs off every copy there is.
      for (final c in await copies()) {
        await repo.db.into(repo.db.loans).insert(LoansCompanion.insert(
            id: 'loan-${c.id}', copyId: c.id, borrower: 'Ana',
            returnedAt: Value(c.bookId == 'd' ? null : DateTime(2026))));
        File('${dir.path}/${c.id}.jpg').writeAsBytesSync([1]);
        await repo.db.into(repo.db.copyPhotos).insert(CopyPhotosCompanion.insert(
            id: 'photo-${c.id}', copyId: c.id, path: '${c.id}.jpg'));
      }
      Future<String> rows() async {
        final out = StringBuffer();
        for (final (table, but) in [
          ('physical_shelves', ''), ('room_props', ''), ('book_placements', ''),
          ('physical_copies', 'needs_push'), ('loans', 'needs_push'),
          ('copy_photos', 'needs_push'), ('local_deletions', ''), //
        ]) {
          final order = table == 'local_deletions' ? 'book_id' : 'id';
          for (final row in await repo.db
              .customSelect('SELECT * FROM $table ORDER BY $order')
              .get()) {
            out.writeln('$table ${{...row.data}..remove(but)}');
          }
        }
        return '$out';
      }

      final history = repo.layout.openHistory(room);
      final before = await rows();
      await applyPhotoRoom(repo.layout, await planOf(['a', 'b', 'c']),
          replacing: room);
      final after = await rows();
      expect(await placed(room), hasLength(3));
      expect(await copies(), hasLength(4));

      expect(await repo.layout.undo(room), isTrue);
      expect(await rows(), before);
      expect(history.canUndo, isFalse, reason: 'one step, not several');
      expect(await repo.layout.redo(room), isTrue);
      expect(await rows(), after);
      expect(await repo.layout.undo(room), isTrue);
      expect(await rows(), before);
      repo.layout.closeHistory(room);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      for (final c in await copies()) {
        expect(File('${dir.path}/${c.id}.jpg').existsSync(), isTrue);
      }
    });

    test('ornaments are saved in the colour and the size they were seen in',
        () async {
      final row = [at(100, 0, 200), at(900, 0, 200)];
      final a = (await repo.db.select(repo.db.books).get()).first;
      final room = await applyPhotoRoom(
          repo.layout,
          planRoom(
              photo([
                shelf(row, ornaments: const [
                  SeenOrnament(kind: 'globe', box: PhotoBox(400, 0, 500, 200)),
                ]),
              ]),
              {row[0]: a},
              width: 1),
          name: 'New');
      final [globe] = await repo.layout.watchProps(room).first;
      expect(globe.color, PropKind.globe.natural.argb);
      expect(globe.heightM, lessThan(PropKind.globe.height));
      expect(globe.widthM / globe.heightM,
          closeTo(PropKind.globe.width / PropKind.globe.height, 1e-9));
    });

    test('a copy the replacing added goes with it', () async {
      final room = await repo.layout.createEnvironment('Study');
      repo.layout.openHistory(room);
      await applyPhotoRoom(repo.layout, await planOf(['a']), replacing: room);
      expect(await copies(), hasLength(1));
      await repo.layout.undo(room);
      expect(await copies(), isEmpty);
      repo.layout.closeHistory(room);
    });

    test('going back when the other room is gone keeps the copy', () async {
      final room = await repo.layout.createEnvironment('Study');
      final hall = await repo.layout.createEnvironment('Hall');
      await repo.layout.placeBook(hall, 'a', x: 0, y: 0);
      repo.layout.openHistory(room);
      await applyPhotoRoom(repo.layout, await planOf(['a']), replacing: room);
      await repo.layout.deleteEnvironment(hall);
      expect(await repo.layout.undo(room), isTrue);
      expect(await placed(room), isEmpty);
      expect(await copies(), hasLength(1));
      repo.layout.closeHistory(room);
    });

    test('nothing moves when the room settles', () async {
      final room =
          await applyPhotoRoom(repo.layout, await planOf(['a', 'b']), name: 'N');
      final before = await repo.db.select(repo.db.bookPlacements).get();
      await repo.layout.settleRoom(room);
      expect(await repo.db.select(repo.db.bookPlacements).get(), before);
    });

    test('lands whole or not at all', () async {
      final room = await repo.layout.createEnvironment('Study');
      await repo.layout.placeBook(room, 'a', x: 0, y: 0);
      final plan = await planOf(['a', 'b']);
      // A book deleted while the preview was open.
      await repo.db.customStatement('PRAGMA foreign_keys = ON');
      await repo.db.customStatement("DELETE FROM books WHERE id = 'b'");
      await expectLater(
          applyPhotoRoom(repo.layout, plan, replacing: room), throwsA(anything));
      expect(await placed(room), hasLength(1));
      await expectLater(
          applyPhotoRoom(repo.layout, plan, name: 'Half'), throwsA(anything));
      expect(await repo.db.select(repo.db.physicalEnvironments).get(),
          hasLength(1));
    });

    test('a book lying down is stored turned, at its corner', () async {
      final low = lying(100, 300, 190);
      final books = await repo.db.select(repo.db.books).get();
      final plan = planRoom(photo([shelf([low])]), {low: books[0]}, width: 1);
      await applyPhotoRoom(repo.layout, plan, name: 'New');
      final row = (await repo.db.select(repo.db.bookPlacements).get()).single;
      expect(row.rotation, 90);
      expect((row.x, row.y), (plan.books.single.x, plan.books.single.y));
    });
  });
}
