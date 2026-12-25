import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/data/backup_service.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/dedupe/merge_service.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late VellumDatabase db;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('vellum_up_next');
    db = VellumDatabase(NativeDatabase.memory());
    repo = await LibraryRepository.forTesting(db, dir);
    for (final id in ['a', 'b', 'c', 'd']) {
      await db.into(db.books).insert(
          BooksCompanion.insert(id: id, title: id.toUpperCase()));
    }
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<List<String>> list() async =>
      [for (final b in await repo.upNext.books()) b.id];
  Future<UpNextEntry> row(String id) =>
      (db.select(db.upNext)..where((u) => u.bookId.equals(id))).getSingle();
  Future<Book> book(String id) async => (await repo.watchBook(id).first)!;

  /// A row as a sync would leave it.
  Future<void> put(String id, String position, {DateTime? at}) =>
      db.into(db.upNext).insertOnConflictUpdate(UpNextCompanion.insert(
            bookId: id,
            position: position,
            updatedAt: Value(at ?? DateTime.utc(2026)),
            needsPush: const Value(false),
          ));

  group('the list', () {
    test('takes books in the order given and leaves the ones already on it',
        () async {
      expect(await repo.upNext.add(['c', 'a']), ['c', 'a']);
      expect(await repo.upNext.add(['b', 'c', 'b']), ['b']);
      expect(await list(), ['c', 'a', 'b']);
      expect(await repo.upNext.watchIds().first, ['c', 'a', 'b']);
    });

    test('moves a book to any place, writing only its own row', () async {
      for (final id in ['a', 'b', 'c', 'd']) {
        await put(id, id);
      }
      Future<void> moves(String id, String? after, List<String> then) async {
        await db.update(db.upNext)
            .write(const UpNextCompanion(needsPush: Value(false)));
        await repo.upNext.move(id, after: after);
        expect(await list(), then, reason: '$id after $after');
        final changed = await (db.select(db.upNext)
              ..where((u) => u.needsPush.equals(true)))
            .get();
        expect([for (final r in changed) r.bookId], [id]);
      }

      await moves('d', null, ['d', 'a', 'b', 'c']);
      await moves('d', 'c', ['a', 'b', 'c', 'd']);
      await moves('a', 'b', ['b', 'a', 'c', 'd']);
      await moves('d', 'b', ['b', 'd', 'a', 'c']);
    });

    test('a book taken off keeps its row, and goes back to its place',
        () async {
      await repo.upNext.add(['a', 'b', 'c']);
      expect(await repo.upNext.remove(['b', 'd']), ['b']);
      expect(await list(), ['a', 'c']);
      expect((await row('b')).removed, isTrue);
      expect(await repo.upNext.watchContains('b').first, isFalse);
      await repo.upNext.putBack(['b']);
      expect(await list(), ['a', 'b', 'c']);
      // Added anew instead, it goes to the end like any other.
      await repo.upNext.remove(['b']);
      await repo.upNext.add(['b']);
      expect(await list(), ['a', 'c', 'b']);
    });

    test('a change is never dated before the one it replaces', () async {
      // As left by a device whose clock runs ahead of this one's.
      final ahead = DateTime.utc(2090);
      await put('a', 'V', at: ahead);
      await repo.upNext.remove(['a']);
      final after = await row('a');
      expect(after.updatedAt.isBefore(ahead), isFalse,
          reason: 'the server would drop the removal as an old edit');
      expect((after.removed, after.needsPush), (true, true));
    });
  });

  group('two books with one key', () {
    test('go by id, and a third fits between them', () async {
      await put('a', 'V');
      await put('b', 'V');
      await put('c', 'V');
      await put('d', 'W');
      expect(await list(), ['a', 'b', 'c', 'd']);
      await repo.upNext.move('d', after: 'a');
      expect(await list(), ['a', 'd', 'b', 'c']);
      // The two that made room were not moved by the reader, so any real
      // change to them elsewhere still wins.
      expect((await row('b')).updatedAt.toUtc(), DateTime.utc(2026, 1, 1, 0, 0, 1));
      expect((await row('b')).needsPush, isTrue);
      expect((await row('a')).needsPush, isFalse);
    });

    test('can be swapped', () async {
      await put('a', 'V');
      await put('b', 'V');
      await repo.upNext.move('a', after: 'b');
      expect(await list(), ['b', 'a']);
      await repo.upNext.move('a', after: null);
      expect(await list(), ['a', 'b']);
    });
  });

  group('reading', () {
    test('starting a book leaves it on the list', () async {
      await repo.upNext.add(['a', 'b']);
      await repo.readingStatus.noteOpened('a');
      expect(await repo.readingStatus.setStatus('b', ReadingStatus.reading),
          isFalse);
      expect(await list(), ['a', 'b']);
    });

    test('finishing one takes it off and says so', () async {
      await repo.upNext.add(['a', 'b']);
      expect(await repo.readingStatus.setStatus('a', ReadingStatus.finished),
          isTrue);
      expect(await list(), ['b']);
      expect((await row('a')).needsPush, isTrue);
      // Undone, it is back in its place, and still finished.
      await repo.upNext.putBack(['a']);
      expect(await list(), ['a', 'b']);
      expect((await book('a')).status, 'finished');
      expect(await repo.readingStatus.setStatus('c', ReadingStatus.finished),
          isFalse,
          reason: 'it was not on the list');
    });

    test('a book put back on the wishlist is not shown', () async {
      await repo.upNext.add(['a', 'b']);
      await repo.wishlist.markWanted('a');
      expect(await list(), ['b']);
      await repo.wishlist.markOwned('a');
      expect(await list(), ['a', 'b']);
    });
  });

  group('the trash', () {
    test('hides a book, and gives its place back with it', () async {
      await repo.upNext.add(['a', 'b', 'c']);
      await repo.trashBook('b');
      expect(await list(), ['a', 'c']);
      expect(await repo.upNext.watchIds().first, ['a', 'c']);
      // Moving the others around meanwhile must not trip over it.
      await repo.upNext.move('c', after: null);
      await repo.trash.restore('b');
      expect(await list(), ['c', 'a', 'b']);
    });

    test('"Remove every book from this device" hides them all until undone',
        () async {
      await repo.upNext.add(['b', 'a']);
      await repo.trash.clearLibrary();
      expect(await list(), isEmpty);
      await repo.trash.restoreCleared();
      expect(await list(), ['b', 'a']);
    });

    test('deleting a book for good takes its row', () async {
      await repo.upNext.add(['a', 'b']);
      await repo.trashBook('a');
      await repo.trash.deleteNow(await book('a'));
      expect([for (final r in await db.select(db.upNext).get()) r.bookId], ['b']);
    });
  });

  group('merging duplicates', () {
    Future<void> merge(String keeper, String loser) =>
        MergeService(repo).merge(keeperId: keeper, loserId: loser);

    test('keeps the place the duplicate had', () async {
      await repo.upNext.add(['b', 'c', 'd']);
      await merge('a', 'c');
      expect(await list(), ['b', 'a', 'd']);
      expect((await row('a')).needsPush, isTrue,
          reason: 'the server drops the duplicate\'s row with the book');
    });

    test('with both on it, the one that stays keeps its own', () async {
      await repo.upNext.add(['a', 'b', 'c']);
      await merge('c', 'a');
      expect(await list(), ['b', 'c']);
    });

    test('a place given up earlier counts for nothing', () async {
      await repo.upNext.add(['a', 'b', 'c']);
      await repo.upNext.remove(['a', 'b']);
      await merge('c', 'b');
      expect(await list(), ['c']);
      await merge('a', 'c');
      expect(await list(), ['a']);
    });
  });

  test('a backup brings the list back', () async {
    final live = File('${dir.path}/live/vellum.sqlite');
    live.parent.createSync();
    var fileDb = VellumDatabase(NativeDatabase(live));
    var library = await LibraryRepository.forTesting(fileDb, live.parent);
    await fileDb.into(fileDb.books).insert(
        BooksCompanion.insert(id: 'a', title: 'A'));
    await fileDb.into(fileDb.books).insert(
        BooksCompanion.insert(id: 'b', title: 'B'));
    await library.upNext.add(['b', 'a']);
    final backup = File('${dir.path}/backup.zip');
    await BackupService(library, databaseFile: live).exportTo(backup);
    await library.upNext.remove(['a', 'b']);
    expect(await BackupService(library, databaseFile: live).restoreFrom(backup), isTrue);

    fileDb = VellumDatabase(NativeDatabase(live));
    library = await LibraryRepository.forTesting(fileDb, live.parent);
    expect([for (final b in await library.upNext.books()) b.id], ['b', 'a']);
    await fileDb.close();
  });
}
