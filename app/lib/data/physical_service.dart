import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import 'copy_photo_service.dart';
import 'database.dart';
import 'sync_clock.dart';

/// A loan joined with the book it's for, for the cross-library Loans overview.
typedef LoanEntry = ({Loan loan, Book book});

/// Physical copies and loan history. Split out of `LibraryRepository`
/// (plan 5 §A10). Both sync since plan 5 #4 (copies, then loans) — LWW on
/// `updatedAt`, no owner of their own (access derives from the parent book
/// server-side, and for a loan, from its copy's book).
class PhysicalService {
  PhysicalService(this.db, [this._photos]);

  final VellumDatabase db;

  /// Condition photos (plan 5 #51), so deleting a copy can take its photos with
  /// it. Optional because photos need a data directory and a database-only
  /// `PhysicalService` (tests, tooling) has nothing to delete blobs from — the
  /// rows are still cleared either way, which is what the foreign key needs.
  final CopyPhotoService? _photos;

  static const _uuid = Uuid();

  Stream<List<PhysicalCopy>> watchCopiesOf(String bookId) => (db.select(
    db.physicalCopies,
  )..where((c) => c.bookId.equals(bookId))).watch();

  /// Adds a physical copy and returns its new id (so a caller can, e.g., lend it
  /// straight away). `needsPush` defaults true, so the next push sends it.
  Future<String> addPhysicalCopy(
    String bookId, {
    String? location,
    String? notes,
  }) async {
    final id = _uuid.v4();
    await db
        .into(db.physicalCopies)
        .insert(
          PhysicalCopiesCompanion.insert(
            id: id,
            bookId: bookId,
            location: Value(location),
            notes: Value(notes),
          ),
        );
    return id;
  }

  /// Deletes a physical copy along with its loan history and any layout
  /// placement referencing it. Both `Loans.copyId` and `BookPlacements.copyId`
  /// reference this row with no cascade — as does `CopyPhotos.copyId` since
  /// plan 5 #51 — so any left behind would make the
  /// final delete throw a foreign-key error — notably on a pull-driven delete,
  /// which must not fail. [recordTombstone] is false for that pull-driven case
  /// (the server already knows), same convention as deleteShelf/deleteBook.
  ///
  /// [keepPhotoFiles] leaves the photos' files for a caller that may put the
  /// copy back (undo in a room), and that calls [deleteUnusedPhotoFiles] once
  /// it no longer will.
  Future<void> deletePhysicalCopy(
    String id, {
    bool recordTombstone = true,
    bool keepPhotoFiles = false,
  }) async {
    // Read the photo rows first: the transaction below deletes them, and a blob
    // sweep that ran afterwards would find nothing and leak every file.
    final photos = await _photos?.photosOf(id) ?? const <CopyPhoto>[];
    await db.transaction(() async {
      if (recordTombstone) {
        await db.into(db.localDeletions).insertOnConflictUpdate(
              LocalDeletionsCompanion.insert(
                bookId: id,
                kind: const Value('copy'),
              ),
            );
      }
      await (db.delete(db.bookPlacements)..where((p) => p.copyId.equals(id))).go();
      await (db.delete(db.loans)..where((l) => l.copyId.equals(id))).go();
      await (db.delete(db.copyPhotos)..where((ph) => ph.copyId.equals(id))).go();
      await (db.delete(db.physicalCopies)..where((c) => c.id.equals(id))).go();
    });
    // Blobs after the commit, never inside it: a failed unlink must not roll
    // back a delete the database has already agreed to.
    if (!keepPhotoFiles) await _photos?.deleteBlobs(photos);
  }

  /// Whether the photo stored at [path] still has its file.
  Future<bool> hasPhotoFile(String path) async =>
      await _photos?.hasFile(path) ?? true;

  /// Unlinks the photo files at [paths] that no photo row uses.
  Future<void> deleteUnusedPhotoFiles(Iterable<String> paths) async =>
      _photos?.deleteUnusedFiles(paths);

  /// Loan history for a physical copy, most recent first. The active loan (if
  /// any) is the row whose returnedAt is null.
  Stream<List<Loan>> watchLoansOf(String copyId) =>
      (db.select(db.loans)
            ..where((l) => l.copyId.equals(copyId))
            ..orderBy([(l) => OrderingTerm.desc(l.loanedAt)]))
          .watch();

  /// Every loan across the library joined with the book it's for, most recent
  /// first — for the cross-library Loans overview. The UI splits active
  /// (`returnedAt == null`) from returned history.
  Stream<List<LoanEntry>> watchAllLoans() {
    final query = db.select(db.loans).join([
      innerJoin(
        db.physicalCopies,
        db.physicalCopies.id.equalsExp(db.loans.copyId),
      ),
      innerJoin(db.books, db.books.id.equalsExp(db.physicalCopies.bookId)),
    ])
      ..orderBy([OrderingTerm.desc(db.loans.loanedAt)]);
    return query.watch().map(
          (rows) => [
            for (final r in rows)
              (loan: r.readTable(db.loans), book: r.readTable(db.books)),
          ],
        );
  }

  /// Who has the copy now, or null when it is at home.
  Future<Loan?> activeLoanOf(String copyId) => (db.select(db.loans)
        ..where((l) => l.copyId.equals(copyId) & l.returnedAt.isNull())
        ..limit(1))
      .getSingleOrNull();

  /// Who has each copy that is out now, by copy id.
  Future<Map<String, String>> borrowers() async => {
        for (final loan in await (db.select(db.loans)
              ..where((l) => l.returnedAt.isNull()))
            .get())
          loan.copyId: loan.borrower,
      };

  /// Lends a copy to [borrower]. `needsPush` defaults true (an insert), so the
  /// next push sends it.
  ///
  /// A copy can only be in one person's hands at a time, so lending one that is
  /// already out throws rather than recording a second holder. The UI does not
  /// offer the action in that state, but the UI is not the only caller — a
  /// borrow request approved on the server lends too — and the server enforces
  /// the same rule (migration 0028), so a copy lent twice here would only get
  /// as far as the next sync before being refused.
  Future<void> lendCopy(
    String copyId,
    String borrower, {
    DateTime? dueAt,
    String? contact,
    String? notes,
    bool remind = true,
  }) async {
    final out = await activeLoanOf(copyId);
    if (out != null) {
      throw StateError('that copy is already lent to ${out.borrower}');
    }
    await db.into(db.loans).insert(
          LoansCompanion.insert(
            id: _uuid.v4(),
            copyId: copyId,
            borrower: borrower,
            dueAt: Value(dueAt),
            borrowerContact: Value(_blankToNull(contact)),
            notes: Value(_blankToNull(notes)),
            remind: Value(remind),
          ),
        );
  }

  /// Edits an existing loan's agreement — the due date moves, a phone number
  /// turns up later. Bumps the sync clock explicitly, like [returnLoan].
  Future<void> updateLoan(
    String loanId, {
    required DateTime? dueAt,
    String? contact,
    String? notes,
    bool? remind,
  }) async {
    await (db.update(db.loans)..where((l) => l.id.equals(loanId))).write(
      LoansCompanion(
        dueAt: Value(dueAt),
        borrowerContact: Value(_blankToNull(contact)),
        notes: Value(_blankToNull(notes)),
        remind: remind == null ? const Value.absent() : Value(remind),
      ),
    );
    await stampSyncClock(db, SyncedRow.loan, loanId);
  }

  /// Records that a due reminder has been shown, so it isn't shown again.
  Future<void> markReminderSent(String loanId) async {
    await (db.update(db.loans)..where((l) => l.id.equals(loanId))).write(
      LoansCompanion(reminderSentAt: Value(DateTime.now())),
    );
    await stampSyncClock(db, SyncedRow.loan, loanId);
  }

  static String? _blankToNull(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  /// Marks a loan returned as of now, keeping it in the history. `needsPush`
  /// and `updatedAt` are bumped explicitly, same reasoning as
  /// `ShelfService._touch`: this is an update, and column defaults don't
  /// re-run on one -- an unbumped return would never reach the server.
  Future<void> returnLoan(String loanId) async {
    await (db.update(db.loans)..where((l) => l.id.equals(loanId))).write(
      LoansCompanion(returnedAt: Value(DateTime.now())),
    );
    await stampSyncClock(db, SyncedRow.loan, loanId);
  }
}
