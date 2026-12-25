import 'package:drift/drift.dart';

import 'database.dart';
import 'sort_key.dart';

/// "Up next": the books you want to read, in your own order.
///
/// Personal, so it lives in a table of its own and travels on the per-user
/// channel (server migration 0048), never on the book row: in a shared library
/// everybody has their own list.
///
/// Taking a book off marks its row [UpNextEntry.removed] rather than deleting
/// it, which is how the other devices hear about it. A trashed book keeps its
/// row and is only left out of what is shown, so restoring it brings its place
/// back too.
class UpNextService {
  UpNextService(this.db);

  final VellumDatabase db;

  /// The books on the list, first to read first. Books in the trash, and ones
  /// that went back to being only wanted, are left out while they are.
  Stream<List<Book>> watchBooks() => _shown()
      .watch()
      .map((rows) => [for (final r in rows) r.readTable(db.books)]);

  /// [watchBooks], as it is now.
  Future<List<Book>> books() async =>
      [for (final r in await _shown().get()) r.readTable(db.books)];

  /// The same as [watchBooks], ids only.
  Stream<List<String>> watchIds() {
    final query = db.selectOnly(db.upNext).join([
      innerJoin(db.books, db.books.id.equalsExp(db.upNext.bookId),
          useColumns: false),
    ])
      ..addColumns([db.upNext.bookId])
      ..where(_isShown)
      ..orderBy(_order);
    return query
        .watch()
        .map((rows) => [for (final r in rows) r.read(db.upNext.bookId)!]);
  }

  /// Whether one book is on the list, live.
  Stream<bool> watchContains(String bookId) => (db.select(db.upNext)
        ..where((u) => u.bookId.equals(bookId) & u.removed.equals(false)))
      .watchSingleOrNull()
      .map((row) => row != null)
      .distinct();

  /// Puts [bookIds] at the end, in the order given. One already on the list
  /// stays where it is. Returns the ones that were added.
  Future<List<String>> add(Iterable<String> bookIds) =>
      db.transaction(() async {
        final rows = {for (final r in await _all().get()) r.bookId: r};
        var last = rows.values.where((r) => !r.removed).lastOrNull?.position;
        final added = <String>[];
        for (final id in bookIds) {
          if (rows[id]?.removed == false || added.contains(id)) continue;
          last = sortKeyBetween(last, null);
          await _write(id, position: last, removed: false);
          added.add(id);
        }
        return added;
      });

  /// Takes [bookIds] off the list. Returns the ones that were on it, which is
  /// what [putBack] needs to undo it.
  Future<List<String>> remove(Iterable<String> bookIds) =>
      db.transaction(() async {
        final removed = <String>[];
        for (final id in bookIds) {
          final row = await _row(id);
          if (row == null || row.removed) continue;
          await _write(id, position: row.position, removed: true);
          removed.add(id);
        }
        return removed;
      });

  /// Undoes [remove]: each book goes back to the place it had.
  Future<void> putBack(Iterable<String> bookIds) => db.transaction(() async {
        for (final id in bookIds) {
          final row = await _row(id);
          if (row == null || !row.removed) continue;
          await _write(id, position: row.position, removed: false);
        }
      });

  /// Moves a book to stand right after [after], or first when that is null.
  ///
  /// Told by its neighbour rather than by a number, because a sync can change
  /// the list while a book is being dragged.
  Future<void> move(String bookId, {required String? after}) =>
      db.transaction(() async {
        final list = [
          for (final r in await _shown().get())
            if (r.readTable(db.upNext).bookId != bookId) r.readTable(db.upNext),
        ];
        final row = await _row(bookId);
        if (row == null || row.removed) return;
        final at =
            after == null ? 0 : list.indexWhere((r) => r.bookId == after) + 1;
        // [after] left the list in the meantime.
        if (after != null && at == 0) return;
        final before = at == 0 ? null : list[at - 1];
        final following = list.sublist(at);

        // Two devices can give two books the same key, and nothing fits
        // between those. The ones behind the gap that share it move up, just
        // far enough. Their clock only ticks on by a second: this is not
        // something the reader did to them, so it must not beat a real change
        // made to them elsewhere.
        final tied = [
          for (final r in following)
            if (before != null && r.position == before.position) r,
        ];
        final next = following.skip(tied.length).firstOrNull?.position;
        var key = sortKeyBetween(before?.position, next);
        await _write(bookId, position: key, removed: false);
        for (final r in tied) {
          key = sortKeyBetween(key, next);
          await (db.update(db.upNext)..where((u) => u.bookId.equals(r.bookId)))
              .write(UpNextCompanion(
            position: Value(key),
            updatedAt: Value(r.updatedAt.add(const Duration(seconds: 1))),
            needsPush: const Value(true),
          ));
        }
      });

  /// Merging duplicates: [to] takes over the place [from] had, unless it has
  /// one of its own. Returns whether it did. Part of the merge's transaction;
  /// [from]'s own row goes with its book.
  Future<bool> takeOver({required String from, required String to}) async {
    final theirs = await _row(from);
    if (theirs == null || theirs.removed) return false;
    final mine = await _row(to);
    if (mine != null && !mine.removed) return false;
    await _write(to, position: theirs.position, removed: false);
    return true;
  }

  List<OrderingTerm> get _order => [
        OrderingTerm.asc(db.upNext.position),
        // The same tie-break on every device, or they would show two books
        // with one key in different orders.
        OrderingTerm.asc(db.upNext.bookId),
      ];

  Expression<bool> get _isShown =>
      db.upNext.removed.equals(false) &
      db.books.deletedAt.isNull() &
      db.books.status.equals('wishlist').not();

  JoinedSelectStatement<HasResultSet, dynamic> _shown() =>
      db.select(db.upNext).join([
        innerJoin(db.books, db.books.id.equalsExp(db.upNext.bookId)),
      ])
        ..where(_isShown)
        ..orderBy(_order);

  SimpleSelectStatement<$UpNextTable, UpNextEntry> _all() =>
      db.select(db.upNext)
        ..orderBy([
          (u) => OrderingTerm.asc(u.position),
          (u) => OrderingTerm.asc(u.bookId),
        ]);

  Future<UpNextEntry?> _row(String bookId) => (db.select(db.upNext)
        ..where((u) => u.bookId.equals(bookId)))
      .getSingleOrNull();

  /// Every change a reader makes goes through here, so none can forget the
  /// clock or the flag.
  ///
  /// Stamped now, but never before the row it replaces: on a device whose clock
  /// runs behind, a removal would otherwise look older than the entry it
  /// removes, and the server would drop it.
  Future<void> _write(
    String bookId, {
    required String position,
    required bool removed,
  }) async {
    final old = (await _row(bookId))?.updatedAt;
    final now = DateTime.now();
    await db.into(db.upNext).insertOnConflictUpdate(UpNextCompanion.insert(
          bookId: bookId,
          position: position,
          removed: Value(removed),
          updatedAt: Value(old != null && old.isAfter(now) ? old : now),
          needsPush: const Value(true),
        ));
  }
}
