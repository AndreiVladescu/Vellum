import 'package:drift/drift.dart';

import 'database.dart';

/// What a book's saved position counts, which differs by the format it opens
/// in: PDF pages, or EPUB chapters. Shared by the reader's label, the jump
/// prompt, and the cross-device push (plan 5 #5) so the three can't drift —
/// a remote row that says "page 214" when it meant chapter 214 is a lie.
String readingUnitForFormats(Iterable<String> formats) =>
    formats.contains('pdf') ? 'page' : 'chapter';

/// Another device is further into the same audiobook: "You were at 5:12:33
/// on Pixel 8 — go there?". Produced by
/// [ReadingPositionService.listenOfferFor]; offered, never adopted.
class ListenJumpOffer {
  const ListenJumpOffer({required this.seconds, this.deviceLabel});

  final double seconds;

  /// Null when that device sent no name; the prompt then says "another
  /// device" in the reader's language.
  final String? deviceLabel;
}

/// Another *file* of the same book is further along — the PDF when you are
/// opening the EPUB, say. Produced by
/// [ReadingPositionService.offerFromAnotherFile].
class FileJumpOffer {
  const FileJumpOffer({
    required this.progress,
    required this.page,
    required this.fromFileId,
  });

  /// How far through the other file you were, 0..1.
  final double progress;

  /// That fraction of *this* file — the page or chapter the offer names.
  final int page;

  final String fromFileId;
}

/// Another device is further along in a book than this one, by enough to be
/// worth offering to jump. Produced by [ReadingPositionService.offerFor].
class ReadingJumpOffer {
  ReadingJumpOffer({
    required this.progress,
    required this.page,
    required this.unit,
    required this.deviceLabel,
  });

  /// The remote global fraction (0..1) — the comparison key, since it means the
  /// same thing regardless of format.
  final double progress;

  /// The remote position in [unit]s, 1-based like the local column.
  final int page;

  /// 'page' or 'chapter'; always equal to the local unit (see [offerFor]).
  final String unit;

  /// Human name of the device that got there, e.g. "desktop".
  final String deviceLabel;

  /// "page 214 on desktop (72%)" — the prompt's middle clause.
  String get description =>
      '$unit $page on $deviceLabel (${(progress * 100).round()}%)';
}

/// The app's side of the optional cross-device reading position (plan 5 #5).
///
/// This device's own position stays on the book row, app-local and off the sync
/// clock exactly as before. What this service adds is the *other* direction:
/// a cache of other devices' positions (`remote_reading_positions`), the dirty
/// flag that decides what gets published, and the pure comparison behind the
/// "jump there?" prompt. Nothing here runs unless the user opts in.
class ReadingPositionService {
  ReadingPositionService(this.db);

  final VellumDatabase db;

  /// How far ahead a remote position has to be before it's worth interrupting
  /// the user for. A page or two of drift between devices is normal; offering
  /// to "jump" to a position they're already at would be noise.
  static const minLead = 0.01;

  /// Other devices' positions for one book, freshest first. Never contains this
  /// device's own row — the sync pass drops it on the way in.
  Stream<List<RemoteReadingPosition>> watchRemotePositions(String bookId) =>
      (db.select(db.remoteReadingPositions)
            ..where((r) => r.bookId.equals(bookId))
            ..orderBy([(r) => OrderingTerm.desc(r.updatedAt)]))
          .watch();

  /// The other devices' rows for [bookId], once.
  Future<List<RemoteReadingPosition>> remotePositions(String bookId) =>
      (db.select(db.remoteReadingPositions)
            ..where((r) => r.bookId.equals(bookId))
            ..orderBy([(r) => OrderingTerm.desc(r.updatedAt)]))
          .get();

  /// The one remote position worth offering for [book], or null.
  ///
  /// Two rules, both deliberate:
  /// - **Strictly ahead by [minLead]**, compared on `progress` because it is
  ///   format-agnostic.
  /// - **Same unit only.** A device that read the EPUB while this one has the
  ///   PDF reports chapters, and converting chapters to a page number would
  ///   land the reader somewhere plausible but wrong. Offering nothing beats
  ///   offering a lie; the position still syncs and still shows up on a device
  ///   reading the same format.
  ReadingJumpOffer? offerFor({
    required Book book,
    required List<RemoteReadingPosition> remotes,
    required String localUnit,
  }) {
    final local = book.readingProgress ?? 0;
    RemoteReadingPosition? best;
    for (final r in remotes) {
      final progress = r.progress;
      if (progress == null || r.page == null) continue;
      if (r.unit != null && r.unit != localUnit) continue;
      if (progress <= local + minLead) continue;
      if (best == null || progress > best.progress!) best = r;
    }
    if (best == null) return null;
    return ReadingJumpOffer(
      progress: best.progress!,
      page: best.page!,
      unit: localUnit,
      deviceLabel: best.deviceLabel?.trim().isNotEmpty == true
          ? best.deviceLabel!.trim()
          : 'another device',
    );
  }

  /// Adopt [offer] as this device's position. Writes the same columns a reader
  /// would and, like them, leaves `updatedAt` alone — accepting a jump is still
  /// reading state, not a metadata edit (see `saveReadingPosition`).
  ///
  /// [needsProgressPush] is set so this device republishes where it now is;
  /// otherwise the two devices would disagree until the next page turn.
  Future<void> applyOffer(String bookId, ReadingJumpOffer offer) =>
      (db.update(db.books)..where((b) => b.id.equals(bookId))).write(
        BooksCompanion(
          readingProgress: Value(offer.progress),
          lastReadPage: Value(offer.page),
          lastReadAt: Value(DateTime.now()),
          needsProgressPush: const Value(true),
        ),
      );

  // ---- listening (docs/AUDIOBOOKS.md §4) -----------------------------------

  /// How far ahead, in seconds, another device's listening position has to be
  /// before it is offered.
  static const listenMinLeadSeconds = 30.0;

  /// How close two devices' audio totals must be, in seconds, to count as the
  /// same edition. Seconds from a different narration point somewhere
  /// plausible and wrong, so a mismatch offers nothing.
  static const sameEditionSeconds = 2.0;

  /// The furthest-ahead listening position on another device, or null. The
  /// same rules as [offerFor], with a same-edition guard (the remote's
  /// `audioDuration` within [sameEditionSeconds] of [totalSeconds]) in place
  /// of the same-unit one.
  ListenJumpOffer? listenOfferFor({
    required Book book,
    required List<RemoteReadingPosition> remotes,
    required double totalSeconds,
  }) {
    final local = book.listenPosition ?? 0;
    RemoteReadingPosition? best;
    for (final r in remotes) {
      final at = r.audioPosition;
      final total = r.audioDuration;
      if (at == null || total == null) continue;
      if ((total - totalSeconds).abs() > sameEditionSeconds) continue;
      if (at < local + listenMinLeadSeconds) continue;
      if (best == null || at > best.audioPosition!) best = r;
    }
    if (best == null) return null;
    final label = best.deviceLabel?.trim();
    return ListenJumpOffer(
      seconds: best.audioPosition!,
      deviceLabel: label == null || label.isEmpty ? null : label,
    );
  }

  /// Records where this device is in [bookId]'s audio and queues it for the
  /// reading-progress channel. Never touches the text position: a book with
  /// text and audio keeps two places.
  Future<void> saveListenPosition(String bookId, double seconds) =>
      (db.update(db.books)..where((b) => b.id.equals(bookId))).write(
        BooksCompanion(
          listenPosition: Value(seconds),
          lastListenedAt: Value(DateTime.now()),
          needsProgressPush: const Value(true),
        ),
      );

  /// Replace the cached remote rows for the books in [entries], dropping this
  /// device's own rows ([ownDeviceId]) so a local position never arrives back
  /// as a "remote" one. Called by the sync pass, never by the UI.
  Future<void> cacheRemotePositions(
    Iterable<RemoteReadingPositionsCompanion> entries, {
    required String ownDeviceId,
  }) async {
    final foreign = [
      for (final e in entries)
        if (e.deviceId.value != ownDeviceId) e,
    ];
    if (foreign.isEmpty) return;
    await db.batch((b) => b.insertAllOnConflictUpdate(
          db.remoteReadingPositions,
          foreign,
        ));
  }

  /// Books whose position still needs publishing: dirty *and* actually opened
  /// at least once (an unread book has no position to publish).
  /// Where you are in one file, or null if it has not been opened yet.
  Future<FilePosition?> positionOf(String fileId) =>
      (db.select(db.filePositions)..where((p) => p.fileId.equals(fileId)))
          .getSingleOrNull();

  /// Every file of a book that has a place in it, newest first — what the Read
  /// button lists.
  Future<List<FilePosition>> positionsForBook(String bookId) =>
      (db.select(db.filePositions)
            ..where((p) => p.bookId.equals(bookId))
            ..orderBy([(p) => OrderingTerm.desc(p.lastReadAt)]))
          .get();

  /// Records where you are in [fileId].
  ///
  /// The book row is written too, because that is what the shelf, the Continue
  /// row and the statistics have always read — so "where I am in this book"
  /// means "where I am in the one I read last", which is what a reader means
  /// by it.
  Future<void> saveFilePosition({
    required String fileId,
    required String bookId,
    required double progress,
    required int page,
    double? scroll,
    DateTime? at,
  }) async {
    // Drift stores a `dateTime` as whole Unix seconds, so two files read
    // inside one second are a genuine tie for "most recent" — which is why
    // this takes the moment rather than only reading the clock: a test that
    // wants an order has to be able to state one.
    final now = at ?? DateTime.now();
    await db.into(db.filePositions).insertOnConflictUpdate(
          FilePositionsCompanion.insert(
            fileId: fileId,
            bookId: bookId,
            progress: Value(progress),
            lastReadPage: Value(page),
            scroll: Value(scroll),
            lastReadAt: Value(now),
          ),
        );
  }

  /// [book] as the reader of one of its *several* files should see it: with
  /// that file's own place, not the book row's, which is wherever the file read
  /// last had got to.
  ///
  /// A file not read yet starts at its beginning. The one exception is a book
  /// none of whose files has a place although the book itself does (read
  /// before places were kept per file): which file that was is not known, so
  /// the book's place stands.
  Future<Book> atPlaceInFile(Book book, String fileId) async {
    final places = await positionsForBook(book.id);
    if (places.isEmpty) return book;
    final here = places.where((p) => p.fileId == fileId).firstOrNull;
    return book.copyWith(
      readingProgress: Value(here?.progress),
      lastReadPage: Value(here?.lastReadPage),
    );
  }

  /// Whether another *file* of the same book is further along, and by enough to
  /// be worth offering.
  ///
  /// Deliberately an offer rather than a jump: a translation and a first
  /// edition do not share a page number, and the percentage is a guess about
  /// where the same passage falls. A guess is a fine thing to offer and a
  /// terrible thing to apply — which is why this returns what to *say*, and the
  /// caller asks.
  Future<FileJumpOffer?> offerFromAnotherFile({
    required String bookId,
    required String openingFileId,
    required int pageCount,
  }) async {
    if (pageCount <= 0) return null;
    final here = await positionOf(openingFileId);
    // Somewhere already in this file: it knows better than any translation of
    // another file's percentage.
    if ((here?.progress ?? 0) > 0.001) return null;
    final others = [
      for (final p in await positionsForBook(bookId))
        if (p.fileId != openingFileId && (p.progress ?? 0) > 0.02) p,
    ];
    if (others.isEmpty) return null;
    final best = others.first;
    final progress = best.progress!;
    if (progress >= 0.995) return null;
    return FileJumpOffer(
      progress: progress,
      page: (progress * pageCount).round().clamp(1, pageCount),
      fromFileId: best.fileId,
    );
  }

  /// A book read *or* listened to: an audiobook has no text progress, and its
  /// listening position rides the same row (docs/AUDIOBOOKS.md §4).
  Future<List<Book>> booksNeedingProgressPush() => (db.select(db.books)
        ..where((b) =>
            b.needsProgressPush.equals(true) &
            (b.readingProgress.isNotNull() | b.listenPosition.isNotNull()) &
            // Kept on this device only (the samples): the server has no such
            // book, and would answer every sync with an error.
            b.syncExcluded.equals(false)))
      .get();

  Future<void> clearProgressDirty(String bookId) =>
      (db.update(db.books)..where((b) => b.id.equals(bookId)))
          .write(const BooksCompanion(needsProgressPush: Value(false)));

  /// Mark every already-read book for publishing — run when the user switches
  /// the feature on. Without this, "off" would have quietly published positions
  /// saved before the switch, and the opt-in wouldn't mean what it says.
  Future<void> markReadBooksForProgressPush() async {
    await (db.update(db.books)
          ..where((b) => b.readingProgress.isNotNull() | b.listenPosition.isNotNull()))
        .write(const BooksCompanion(needsProgressPush: Value(true)));
  }

  /// Forget everything this feature accumulated locally — the cached remote
  /// rows and every dirty flag. Run when the user switches the feature off, so
  /// no stale jump is offered and nothing is queued for a later push.
  Future<void> forgetLocally() async {
    await db.delete(db.remoteReadingPositions).go();
    await db
        .update(db.books)
        .write(const BooksCompanion(needsProgressPush: Value(false)));
  }
}
