import 'dart:io';

import '../audio/audio_formats.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pool/pool.dart';

import '../account/user_profile.dart';
import '../data/database.dart';
import '../data/file_hash.dart';
import '../data/library_repository.dart';
import '../data/reading_status.dart';
import '../data/shelf_service.dart';
import '../data/sync_clock.dart';
import '../shelf/spine_style.dart';
import 'server_client.dart';
import 'sync_scope.dart';

/// Whether a server-supplied id/format is safe to embed in a local file path.
/// A pull builds `covers/<id>.jpg` and `files/<id>.<format>` from values that
/// come off the wire; a malicious or compromised server must not be able to
/// smuggle a `../` and steer a write outside the data dir (path traversal). See
/// docs/SECURITY_AUDIT.md (M2).
bool _isSafeSegment(String s) =>
    s.isNotEmpty &&
    !s.contains('/') &&
    !s.contains(r'\') &&
    !s.contains('..') &&
    !s.contains('\u0000') &&
    s != '.';

/// Whether [error] may be gone by the next sync: no network, a timeout, an
/// expired session, a server in trouble. A plain refusal ("no such file",
/// "read-only"), or an answer this app cannot read, will be the same every time.
bool _worthRetrying(Object error) {
  if (error is Error) return false;
  final code = error is ServerException ? error.statusCode : null;
  return code == null ||
      code == 401 ||
      code == 408 ||
      code == 429 ||
      code >= 500;
}

/// One thing that went wrong for a single book during a sync. Collected rather
/// than swallowed, so a half-synced library is diagnosable instead of looking
/// identical to a clean one.
class SyncIssue {
  SyncIssue({
    required this.bookId,
    required this.title,
    required this.stage,
    this.message = '',
    this.note,
    this.error,
  });

  /// Empty for a personal-data issue, which names no single book.
  final String bookId;
  final String title;

  /// Where it failed: 'delete', 'cover', 'file', 'render', 'push', ...
  final String stage;

  /// Raw detail: an exception's text, or the id a [note] refers to.
  final String message;

  /// A known problem, worded for the user by `SyncNoteL10n` (labels.dart).
  /// The service has no BuildContext, so it records which problem and the UI
  /// words it. Null when [message] is the whole story.
  final SyncNote? note;

  /// The exception behind [message], when there was one, so the dialog can
  /// classify it (unreachable, timeout, 401, ...) and word it in the reader's
  /// language while [message] stays as the diagnostic line.
  final Object? error;
}

/// The known problems a sync can report. Each one is a sentence in
/// `lib/l10n/app_en.arb`; the detail (an error, an id) goes in
/// [SyncIssue.message].
enum SyncNote {
  overwritten,
  unsafeBookId,
  unsafeFileId,
  copyMissing,
  loanCopyMissing,
  copyPhotoDownload,
  copyPhotosPull,
  copyPhotoDelete,
  copyPhotoPush,
  profilePush,
  annotationsPull,
  readingSessionsPull,
  readingStatusesPull,
  readerNotesPull,
  annotationDelete,
  annotationPush,
  readingSessionPush,
  readerNotePush,
  readingStatusPush,
  upNextPull,
  upNextPush,
}

/// The outcome of a pull or push: counts plus any per-book failures.
class SyncReport {
  SyncReport({
    this.pulled = 0,
    this.pushed = 0,
    this.deletedLocally = 0,
    this.deletedRemotely = 0,
    this.issues = const [],
  });

  final int pulled;
  final int pushed;
  final int deletedLocally;
  final int deletedRemotely;
  final List<SyncIssue> issues;

  bool get hasIssues => issues.isNotEmpty;
}

/// What a sync is busy with, for the progress line and the status-bar
/// notification. Words for each live in `labels.dart` (`SyncPhaseL10n`).
enum SyncPhase { downloadingCovers, downloadingFiles, pushingBooks }

/// Progress signal: [done] of [total] items processed in the named [phase].
typedef SyncProgress = void Function(int done, int total, SyncPhase phase);

/// On the end of a cursor: languages have been exchanged with that server
/// ([SyncService._meetLanguages]). Kept there so that whatever drops the cursor
/// (signing in again, restoring a backup) also makes it happen again.
const _languagesMet = '+languages';

/// Two-way sync between the local library and a Vellum server. Owns no state of
/// its own beyond a re-entrancy guard; it operates on the [repository]'s
/// database and file store. Kept separate from [LibraryRepository] because sync
/// has distinct dependencies (a server client) and side effects (a "pull" also
/// pushes covers back). Reuse one instance so [pull]/[push] can't overlap.
class SyncService {
  SyncService(this.repository, {this.profile});

  final LibraryRepository repository;

  /// The local profile, when there is one to keep in step with the account.
  /// Optional so background sync and tests can run without it — the library
  /// syncs perfectly well on its own; this only carries your name and photo.
  final UserProfileStore? profile;

  /// How many blob transfers (cover/file up/downloads) run at once. Independent
  /// transfers otherwise serialize into a sum-of-latencies; 4 keeps a personal
  /// server comfortable. DB writes still serialize inside drift.
  static const _blobConcurrency = 4;

  /// Up to this many books with files, a push asks the server about each one's
  /// files; past it, it lists the whole library once instead.
  static const _perBookFileQueries = 20;

  /// How many books go in one `POST /api/books:batch` (plan 5 #7). Must not
  /// exceed the server's own cap (`books.rs::batch_upsert`'s `MAX_BATCH`),
  /// which rejects an oversized batch outright rather than truncating it.
  static const _batchPushChunk = 200;

  /// Capabilities of the last server we probed, memoized so a push doesn't pay
  /// a handshake round trip every time. Keyed by base URL, because the same
  /// [SyncService] outlives a reconnect to a different server. A server
  /// up/downgraded mid-session is safe either way: a stale "no batch" only
  /// costs the per-book path, and a stale "has batch" 404s and falls back.
  Capabilities? _caps;
  String? _capsBaseUrl;

  /// True while a pull or push is in flight; a second concurrent call throws.
  ///
  /// **Observable**, because the launch sync (`main.dart`'s `_autoSync`) is
  /// deliberately silent: it starts before any screen is open and says nothing
  /// unless it found something. A Sync button that only knew about its own
  /// page's busy flag would therefore look idle, be pressed, and answer "a sync
  /// is already in progress" for a sync the reader never saw start. Anything
  /// offering to sync listens to this instead.
  final ValueNotifier<bool> running = ValueNotifier<bool>(false);

  bool get _running => running.value;

  set _running(bool value) => running.value = value;

  /// Whether a pull/push/sync is currently in flight. Callers use this to
  /// disable actions (e.g. restore) that must not run concurrently with a sync.
  bool get isRunning => running.value;

  VellumDatabase get _db => repository.db;
  Directory get _dataDir => repository.dataDir;

  /// Pulls the server library onto this device: applies the server's deletions,
  /// upserts book metadata (last-write-wins by `updatedAt`), downloads covers
  /// and files we don't already hold, and renders+pushes back covers for books
  /// the server has none for.
  ///
  /// [cursor] is the server clock from the previous pull; when set, only rows
  /// changed since it are fetched (delta pull). On success [onCursor] is called
  /// with the new server clock to persist for next time. [onProgress] reports
  /// blob-transfer progress. Returns a [SyncReport] with counts and any issues.
  ///
  /// [bringBack] undoes "Remove every book from this device": the whole library
  /// is fetched again, whatever [cursor] says. Only a sync the user asked for
  /// passes it, or the next automatic one would refill the device.
  Future<SyncReport> pull(
    VellumServerClient client, {
    String? cursor,
    void Function(String serverNow)? onCursor,
    SyncProgress? onProgress,
    SyncScope scope = SyncScope.everything,
    bool bringBack = false,
  }) async {
    if (_running) {
      throw StateError('a sync is already in progress');
    }
    _running = true;
    try {
      return await _pull(
        client,
        cursor: cursor,
        onCursor: onCursor,
        onProgress: onProgress,
        scope: scope,
        bringBack: bringBack,
      );
    } finally {
      _running = false;
    }
  }

  /// Full two-way sync in one guarded run: pull first (the server is the
  /// ground truth for anything edited elsewhere), then push whatever is still
  /// locally dirty. Returns the two phases' reports merged into one.
  /// [bringBack] as in [pull].
  Future<SyncReport> sync(
    VellumServerClient client, {
    String? cursor,
    void Function(String serverNow)? onCursor,
    SyncProgress? onProgress,
    SyncScope scope = SyncScope.everything,
    bool bringBack = false,
  }) async {
    if (_running) {
      throw StateError('a sync is already in progress');
    }
    _running = true;
    try {
      final pulled = await _pull(
        client,
        cursor: cursor,
        onCursor: onCursor,
        onProgress: onProgress,
        scope: scope,
        bringBack: bringBack,
      );
      final pushed = await _push(client, onProgress: onProgress, scope: scope);
      return SyncReport(
        pulled: pulled.pulled,
        pushed: pushed.pushed,
        deletedLocally: pulled.deletedLocally,
        deletedRemotely: pushed.deletedRemotely,
        issues: [...pulled.issues, ...pushed.issues],
      );
    } finally {
      _running = false;
    }
  }

  Future<SyncReport> _pull(
    VellumServerClient client, {
    String? cursor,
    void Function(String serverNow)? onCursor,
    SyncProgress? onProgress,
    SyncScope scope = SyncScope.everything,
    bool bringBack = false,
  }) async {
    final db = _db;
    final issues = <SyncIssue>[];
    final languagesMet = cursor?.endsWith(_languagesMet) ?? false;
    if (languagesMet) {
      cursor = cursor!.substring(0, cursor.length - _languagesMet.length);
    }
    final requests = _PullRequests(client, bringBack ? null : cursor)
      ..sendAll(scope, profile: profile != null);
    // Asked for even with books switched off: the answer carries the server's
    // clock, which every other resource's delta needs.
    final listed = await requests.books;
    final books = scope.books ? listed.books : const <ServerBook>[];
    // Only once the server has answered: a sync that cannot reach it must
    // leave the cleared library where the user put it.
    if (bringBack) await repository.trash.restoreCleared();

    // Apply the server's deletions locally. The server already knows, so pass
    // recordTombstone: false — otherwise we'd re-push this delete forever.
    var deletedLocally = 0;
    for (final id in scope.books ? await requests.bookDeletions : const <String>[]) {
      final row = await (db.select(
        db.books,
      )..where((b) => b.id.equals(id))).getSingleOrNull();
      if (row == null) continue;
      try {
        await repository.deleteBook(row, recordTombstone: false);
        deletedLocally++;
      } catch (e) {
        issues.add(
          SyncIssue(
            bookId: id,
            title: row.title,
            stage: 'delete',
            message: '$e',
            error: e,
          ),
        );
      }
    }

    // Books deleted locally but not yet pushed: skip them below so a pull can't
    // revive a book the next push is about to delete on the server.
    final localTombstoned = {
      for (final d in await db.select(db.localDeletions).get()) d.bookId,
    };

    // Books this device has opted out of. Off means off in *both* directions —
    // the rule SyncScope already follows — so a book excluded here is not
    // overwritten by whatever the server holds for it either.
    final syncExcluded = {
      for (final row in await (db.select(
        db.books,
      )..where((b) => b.syncExcluded.equals(true))).get())
        row.id,
    };

    // Local timestamps (to avoid clobbering edits made on this device) and the
    // cover ETag we last stored per book (to revalidate covers cheaply below).
    final localRows = await db.select(db.books).get();
    final localUpdatedAt = {for (final row in localRows) row.id: row.updatedAt};
    final localCoverEtag = {for (final row in localRows) row.id: row.coverEtag};
    final localLanguage = {for (final row in localRows) row.id: row.language};
    // Books with edits made here that haven't reached the server yet. If one of
    // those is overwritten below, the edit is gone — see the note there.
    final locallyEdited = {
      for (final row in localRows)
        if (row.needsPush) row.id: row.title,
    };

    // Books whose metadata we actually applied this pull; their authors/genres
    // are replaced afterwards (outside the metadata transaction).
    final applied = <ServerBook>[];
    // Collected inside the transaction, reported after it — adding to `issues`
    // from in here would be undone by a rollback.
    final overwritten = <SyncIssue>[];

    await db.transaction(() async {
      for (final b in books) {
        if (localTombstoned.contains(b.id)) continue;
        if (syncExcluded.contains(b.id)) continue;

        // Skip when we already hold a copy at least as new as the server's
        // (local edits win until pushed). Overwrite when the server is strictly
        // newer, when the row is new here, or when the server sent no timestamp
        // to compare (fall back to the old always-overwrite behavior).
        final local = localUpdatedAt[b.id];
        final server = b.updatedAt;
        if (local != null && server != null && !local.isBefore(server)) {
          continue;
        }
        // Last-write-wins is the rule and is not being reopened — field-level
        // merge was considered and rejected in plan 3. But *silence* is a
        // separate choice from last-write-wins, and it is the one worth
        // changing: an edit made here, never pushed, and now replaced by a
        // newer one from elsewhere used to vanish with nothing said anywhere.
        // The sync report already exists and already surfaces; use it.
        final pendingTitle = locallyEdited[b.id];
        if (pendingTitle != null) {
          overwritten.add(
            SyncIssue(
              bookId: b.id,
              title: pendingTitle,
              stage: 'overwritten',
              note: SyncNote.overwritten,
            ),
          );
        }
        applied.add(b);

        final spine =
            b.spineStyle ??
            SpineStyle.generate(
              title: b.title,
              pageCount: b.pageCount,
            ).toJson();
        await db
            .into(db.books)
            .insertOnConflictUpdate(
              BooksCompanion.insert(
                id: b.id,
                title: b.title,
                subtitle: Value(b.subtitle),
                description: Value(b.description),
                isbn: Value(b.isbn),
                publisher: Value(b.publisher),
                publishedYear: Value(b.publishedYear),
                pageCount: Value(b.pageCount),
                spineStyle: Value(spine),
                // Who added it, cached for display. Absent — not null — when
                // the server didn't say: an older server has no answer, and
                // overwriting a name we already have with nothing would make
                // the label flicker away on every pull.
                addedBy: b.ownerName == null
                    ? const Value.absent()
                    : Value(b.ownerName),
                // Nobody having told the server is no reason to forget it here.
                language: b.language == null
                    ? const Value.absent()
                    : Value(b.language),
                // Adopt the server's timestamp so this row isn't re-pulled every
                // time, but a later server edit (newer) still wins. Absent when
                // the server sent none, so the local default (now) applies.
                updatedAt: server == null
                    ? const Value.absent()
                    : Value(server),
              ),
            );
      }
    });
    // The transaction stuck, so the overwrites really happened.
    issues.addAll(overwritten);

    // Series membership for the adopted rows (plan 5 #17). Resolved by name, so
    // two devices converge on one series row; null means the server says the
    // book is in none, while a server that predates the feature sends nothing at
    // all and `series` stays null — indistinguishable, and harmless: the next
    // push re-asserts whatever this device knows.
    for (final b in applied) {
      await repository.seriesService.setSeries(
        b.id,
        b.series,
        b.seriesIndex,
        markDirty: false,
      );
    }

    // Replace authors/genres for the rows we adopted. Null means the server
    // didn't send them (old server) — leave the local joins untouched.
    // Applied with `markDirty: false`: these names came *from* the server, so
    // the row is not "edited here". Marking it dirty was survivable — the
    // needsPush clear below undid it — but the clock bump that now comes with
    // an edit is not: it would push every pulled book's timestamp to this
    // device's "now", and every later edit from elsewhere would then look older
    // and never be adopted. `sync_model_test` catches exactly that.
    for (final b in applied) {
      if (b.authors != null) {
        await repository.setAuthors(b.id, b.authors!, markDirty: false);
      }
      if (b.genres != null) {
        await repository.setGenres(b.id, b.genres!, markDirty: false);
      }
    }

    // Everything below writes *against* a local book row — a cover path onto
    // it, a `book_files` row referencing it. The upsert above deliberately
    // skips books that are trashed here, excluded from sync, or older on the
    // server than the copy we hold, so the server's list is not the set of
    // books this device actually has.
    //
    // Working from the full list anyway is how a pull ended with
    // `FOREIGN KEY constraint failed` inserting `book_files`: the parent row
    // had been skipped (a trashed book leaves a tombstone and no row), and the
    // file was fetched and recorded regardless. Ask the database which ids are
    // really here instead of assuming.
    // Everything we adopted matches the server at this point, so none of it is
    // waiting to go. Before the downloads, not after them: they can take
    // minutes, and a book edited meanwhile has something to send again.
    if (applied.isNotEmpty) {
      await (db.update(db.books)
            ..where((x) => x.id.isIn([for (final b in applied) b.id])))
          .write(const BooksCompanion(needsPush: Value(false)));
    }
    // Unless the edit just replaced also gave a language the server has none
    // of: that part was kept, so it is still to be sent.
    for (final b in applied) {
      if (b.knowsLanguages &&
          b.language == null &&
          localLanguage[b.id] != null &&
          locallyEdited.containsKey(b.id)) {
        await stampSyncClock(db, SyncedRow.book, b.id);
      }
    }
    final languagesMetNow = languagesMet ||
        (scope.books &&
            await _meetLanguages(
              client,
              hadAll: bringBack || (cursor ?? '').isEmpty ? books : null,
            ));

    final presentIds = {
      for (final row
          in await (db.selectOnly(db.books)
                ..addColumns([db.books.id])
                ..where(db.books.id.isIn([for (final b in books) b.id])))
              .get())
        row.read(db.books.id)!,
    };
    final local = books.where((b) => presentIds.contains(b.id)).toList();

    // Whether a download failed in a way that may pass. The server's delta only
    // names what changed since the cursor, so moving it past a file that never
    // arrived would mean never asking for that file again.
    var retry = false;

    // Fetch cover art outside the transaction; a failed cover never fails the
    // whole pull.
    final coverBooks = local.where((b) => b.hasCover).toList();
    var coverDone = 0;
    await _forEachBounded(coverBooks, (b) async {
      if (!_isSafeSegment(b.id)) {
        issues.add(
          SyncIssue(
            bookId: b.id,
            title: b.title,
            stage: 'cover',
            note: SyncNote.unsafeBookId,
          ),
        );
        return;
      }
      try {
        // Always revalidate with the stored ETag rather than trusting a local
        // file to be current: a cover changed on the server (console edit,
        // better art) must reach a device that already holds an old one. A 304
        // is cheap — the server's 304 path never opens the file.
        final res = await client.downloadCover(
          b.id,
          etag: localCoverEtag[b.id],
        );
        if (res.bytes != null) {
          final rel = p.join('covers', '${b.id}.jpg');
          await File(p.join(_dataDir.path, rel)).writeAsBytes(res.bytes!);
          await (db.update(db.books)..where((x) => x.id.equals(b.id))).write(
            BooksCompanion(coverPath: Value(rel), coverEtag: Value(res.etag)),
          );
          // Keep the dominant-colour spine in step with the new art.
          await repository.updateCoverColor(b.id, res.bytes!);
        }
      } catch (e) {
        // Leave this book cover-less; it still shows a generated spine.
        retry |= _worthRetrying(e);
        issues.add(
          SyncIssue(
            bookId: b.id,
            title: b.title,
            stage: 'cover',
            message: '$e',
            error: e,
          ),
        );
      } finally {
        onProgress?.call(
          ++coverDone,
          coverBooks.length,
          SyncPhase.downloadingCovers,
        );
      }
    });

    // Download digital files the device doesn't already have. Dedup by content
    // hash, so a file pushed under a different id isn't downloaded twice.
    // Books run concurrently; a book's own files stay ordered (each row is
    // recorded only after its .part is renamed into place).
    var fileDone = 0;
    await _forEachBounded(local, (b) async {
      try {
        // Files come from the books-list enrichment, so no per-book round-trip.
        for (final f in b.files) {
          final have =
              await (db.select(db.bookFiles)..where(
                    (x) => x.bookId.equals(b.id) & x.sha256.equals(f.sha256),
                  ))
                  .getSingleOrNull();
          if (have != null) continue;
          // Never let a server-chosen id/format escape the files/ dir.
          if (!_isSafeSegment(f.id) || !_isSafeSegment(f.format)) {
            issues.add(
              SyncIssue(
                bookId: b.id,
                title: b.title,
                stage: 'file',
                note: SyncNote.unsafeFileId,
              ),
            );
            continue;
          }
          final rel = p.join('files', '${f.id}.${f.format}');
          // Audio comes on demand (docs/AUDIOBOOKS.md §6): an audiobook can be
          // gigabytes, and a phone that syncs should not fetch every one. The
          // row arrives now, so the book shows its duration, its parts and the
          // listening position; the bytes wait for Listen (AudioDownloads).
          if (isAudioFormat(f.format)) {
            await db
                .into(db.bookFiles)
                .insertOnConflictUpdate(
                  BookFilesCompanion.insert(
                    id: f.id,
                    bookId: b.id,
                    format: f.format,
                    path: rel,
                    sizeBytes: f.sizeBytes,
                    sha256: f.sha256,
                    durationMs: Value(f.durationMs),
                    track: Value(f.track),
                    label: Value(f.label),
                    narrator: Value(f.narrator),
                    present: const Value(false),
                  ),
                );
            continue;
          }
          // Stream to a .part file first so an interrupted download isn't
          // mistaken for a complete one, then move it into place.
          final dest = File(p.join(_dataDir.path, rel));
          final part = File('${dest.path}.part');
          await client.downloadFileTo(f.id, part);
          await part.rename(dest.path);
          await db
              .into(db.bookFiles)
              .insertOnConflictUpdate(
                BookFilesCompanion.insert(
                  id: f.id,
                  bookId: b.id,
                  format: f.format,
                  path: rel,
                  sizeBytes: f.sizeBytes,
                  sha256: f.sha256,
                  durationMs: Value(f.durationMs),
                  track: Value(f.track),
                  label: Value(f.label),
                  narrator: Value(f.narrator),
                ),
              );
        }
      } catch (e) {
        // Metadata and cover are already pulled; skip files on error.
        retry |= _worthRetrying(e);
        issues.add(
          SyncIssue(bookId: b.id, title: b.title, stage: 'file', message: '$e', error: e),
        );
      } finally {
        onProgress?.call(++fileDone, local.length, SyncPhase.downloadingFiles);
      }
    });

    // For books the server has no cover for (e.g. PDFs uploaded on the server,
    // which can't render covers there): make sure we have a local cover
    // (rendering the first PDF page if needed) and push it back, so the
    // server/console shows the same cover the app does.
    for (final b in books) {
      if (b.hasCover) continue; // the server already has a cover
      // b.id feeds a local cover path below; skip anything unsafe.
      if (!_isSafeSegment(b.id)) continue;
      final row = await (db.select(
        db.books,
      )..where((x) => x.id.equals(b.id))).getSingleOrNull();
      if (row == null) continue;
      var localCover = row.coverPath;
      if (localCover == null) {
        try {
          if (await repository.setCoverFromEmbedded(b.id)) {
            localCover = p.join('covers', '${b.id}.jpg');
          }
        } catch (e) {
          issues.add(
            SyncIssue(
              bookId: b.id,
              title: b.title,
              stage: 'render',
              message: '$e',
            error: e,
            ),
          );
        }
      }
      if (localCover == null) continue;
      final coverFile = File(p.join(_dataDir.path, localCover));
      if (await coverFile.exists()) {
        try {
          final etag = await client.uploadCover(
            b.id,
            await coverFile.readAsBytes(),
          );
          await _rememberCoverEtag(b.id, etag);
        } catch (e) {
          // View-only or offline — the cover stays local to this device.
          issues.add(
            SyncIssue(
              bookId: b.id,
              title: b.title,
              stage: 'cover',
              message: '$e',
            error: e,
            ),
          );
        }
      }
    }

    // Shelves, copies, and loans ride the same cursor window as books; pulled
    // after books' metadata is applied above so a shelf/copy/loan naming a
    // book new this same pull finds it already present (see their FK-safety
    // filters). Loans run after copies for the same reason.
    const nothing = (pulled: 0, deletedLocally: 0);
    final shelfResult = scope.books
        ? await _pullShelves(requests, issues, refill: bringBack)
        : nothing;
    final copyResult = scope.copies
        ? await _pullCopies(requests, issues)
        : nothing;
    final loanResult = scope.loans
        ? await _pullLoans(requests, issues)
        : nothing;
    // Personal data last: an annotation or a sitting names a book, and its
    // foreign key needs that book already applied above.
    final photoResult = scope.copyPhotos
        ? await _pullCopyPhotos(client, requests, issues)
        : nothing;
    final personalPulled = await _pullPersonal(requests, issues, scope);
    await _syncProfile(client, requests, issues);

    // Advance the cursor to the server's clock so the next pull is a delta.
    // Done last, so a mid-pull failure leaves the old cursor and the next pull
    // safely re-fetches this window.
    // The same goes for a download, or a list of highlights, notes or sittings,
    // worth asking for again: the next pull covers this window once more, and
    // skips whatever did arrive.
    final serverNow = listed.serverNow;
    retry |= issues.any(
      (i) =>
          (i.stage == 'pull' || i.note == SyncNote.copyPhotoDownload) &&
          i.error != null &&
          _worthRetrying(i.error!),
    );
    if (retry) {
      // The window was the whole library, whatever cursor is stored.
      if (bringBack) onCursor?.call('');
    } else if (serverNow != null) {
      onCursor?.call(languagesMetNow ? '$serverNow$_languagesMet' : serverNow);
    }
    return SyncReport(
      pulled:
          applied.length +
          shelfResult.pulled +
          copyResult.pulled +
          loanResult.pulled +
          photoResult.pulled +
          personalPulled,
      deletedLocally:
          deletedLocally +
          shelfResult.deletedLocally +
          copyResult.deletedLocally +
          loanResult.deletedLocally +
          photoResult.deletedLocally,
      issues: issues,
    );
  }

  /// Whether the server already holds exactly [cover] for [book] — so pushing
  /// the book need not send it (performance round #4).
  ///
  /// A cover used to go up with every push of its book, whatever had changed.
  /// The server's cover ETag is the SHA-256 of its bytes, and `coverEtag` holds
  /// the one we last downloaded or uploaded, so equal hashes mean the server
  /// has these bytes. An older server's weak ETag never matches a hash, which
  /// keeps that server on the old always-upload behaviour.
  Future<bool> _serverHasCover(Book book, File cover) async {
    final stored = book.coverEtag;
    if (stored == null) return false;
    return stored == '"${await sha256OfFileInBackground(cover.path)}"';
  }

  /// Stores the ETag an upload answered with, so the next push can skip the
  /// same cover and the next pull revalidates it with a `304` rather than
  /// downloading our own upload back. Null (an older server) leaves it alone.
  Future<void> _rememberCoverEtag(String bookId, String? etag) async {
    if (etag == null) return;
    await (_db.update(_db.books)..where((x) => x.id.equals(bookId))).write(
      BooksCompanion(coverEtag: Value(etag)),
    );
  }

  /// Pulls shelves: applies the server's shelf tombstones, then upserts
  /// shelves LWW by `updatedAt` (same convention as books' metadata above).
  /// Incoming membership is filtered to book ids this device actually has —
  /// `shelf_books.book_id` has a foreign key, and a shared library or a book
  /// that failed its own pull must not make this throw. Adopted shelves have
  /// `needsPush` cleared, same as books' `applied` handling.
  ///
  /// [refill] takes the server's membership even for a shelf that is no newer
  /// than ours: clearing the device emptied the shelves without editing them.
  Future<({int pulled, int deletedLocally})> _pullShelves(
    _PullRequests requests,
    List<SyncIssue> issues, {
    bool refill = false,
  }) async {
    final db = _db;

    var deletedLocally = 0;
    for (final id in await requests.shelfDeletions) {
      final row = await (db.select(
        db.shelves,
      )..where((s) => s.id.equals(id))).getSingleOrNull();
      if (row == null) continue;
      try {
        await repository.deleteShelf(id, recordTombstone: false);
        deletedLocally++;
      } catch (e) {
        issues.add(
          SyncIssue(
            bookId: id,
            title: row.name,
            stage: 'delete',
            message: '$e',
            error: e,
          ),
        );
      }
    }

    // Shelves deleted locally but not yet pushed: skip them below, same
    // reasoning as books' localTombstoned.
    final localTombstoned = {
      for (final d in await (db.select(
        db.localDeletions,
      )..where((d) => d.kind.equals('shelf'))).get())
        d.bookId,
    };

    final listed = await requests.shelves;
    final localShelves = await db.select(db.shelves).get();
    final localUpdatedAt = {for (final s in localShelves) s.id: s.updatedAt};
    final unsent = {
      for (final s in localShelves)
        if (s.needsPush) s.id,
    };
    final localSmart = {
      for (final s in localShelves)
        if (s.isSmart) s.id,
    };
    final localBookIds = {
      for (final b in await db.select(db.books).get()) b.id,
    };

    final adopted = <String>[];
    await db.transaction(() async {
      for (final s in listed.shelves) {
        if (localTombstoned.contains(s.id)) continue;
        // A server that has never heard of rules can only hold an empty husk
        // of a smart shelf. Ours is the real one.
        if (!s.knowsRules && localSmart.contains(s.id)) continue;

        final local = localUpdatedAt[s.id];
        final server = s.updatedAt;
        if (local != null &&
            server != null &&
            !local.isBefore(server) &&
            !(refill && !unsent.contains(s.id))) {
          continue;
        }
        adopted.add(s.id);

        // `accepted` is this device's own answer about someone else's shelf,
        // so a pull must never write it: an upsert that set it would reset a
        // decision every time the shelf's name changed. A shelf arriving for
        // the first time simply has no answer yet (null), which the library
        // reads as "follow the preference".
        await db
            .into(db.shelves)
            .insertOnConflictUpdate(
              ShelvesCompanion.insert(
                id: s.id,
                name: s.name,
                sortOrder: Value(s.sortOrder),
                updatedAt: server == null
                    ? const Value.absent()
                    : Value(server),
                isPersonal: Value(s.personal),
                ownerId: Value(s.ownerId),
                rules: Value(s.rules),
              ),
            );

        final filtered = s.bookIds.where(localBookIds.contains).toList();
        await (db.delete(
          db.shelfBooks,
        )..where((sb) => sb.shelfId.equals(s.id))).go();
        for (var i = 0; i < filtered.length; i++) {
          await db
              .into(db.shelfBooks)
              .insert(
                ShelfBooksCompanion.insert(
                  shelfId: s.id,
                  bookId: filtered[i],
                  position: Value(i),
                ),
              );
        }
      }
    });

    if (adopted.isNotEmpty) {
      await (db.update(db.shelves)..where((s) => s.id.isIn(adopted))).write(
        const ShelvesCompanion(needsPush: Value(false)),
      );
    }
    return (pulled: adopted.length, deletedLocally: deletedLocally);
  }

  /// Pulls physical copies: applies the server's copy tombstones, then
  /// upserts copies LWW by `updatedAt`. A copy naming a book this device
  /// doesn't hold (a share that hasn't reached this book yet, or a book that
  /// failed its own pull) is skipped and recorded as an issue rather than
  /// adopted with a dangling `bookId` — `physical_copies.bookId` has a
  /// foreign key, and unlike a shelf's membership list a copy *is* its one
  /// book, so there is no partial form to fall back to. It must be an issue,
  /// not a silent skip: the cursor still advances past this pull window, so
  /// an unflagged copy would never be retried and would be lost on this
  /// device for good. Adopted copies have `needsPush` cleared, same as
  /// books'/shelves' handling.
  Future<({int pulled, int deletedLocally})> _pullCopies(
    _PullRequests requests,
    List<SyncIssue> issues,
  ) async {
    final db = _db;

    var deletedLocally = 0;
    for (final id in await requests.copyDeletions) {
      final row = await (db.select(
        db.physicalCopies,
      )..where((c) => c.id.equals(id))).getSingleOrNull();
      // Changed here since, or taken off the server from here ("Remove from
      // server" in What syncs): either way this device's row is to be sent, not
      // thrown away. The same goes for loans, photos and highlights below.
      if (row == null || row.needsPush) continue;
      try {
        await repository.deletePhysicalCopy(id, recordTombstone: false);
        deletedLocally++;
      } catch (e) {
        issues.add(
          SyncIssue(
            bookId: id,
            title: row.location ?? id,
            stage: 'delete',
            message: '$e',
            error: e,
          ),
        );
      }
    }

    // Copies deleted locally but not yet pushed: skip them below, same
    // reasoning as books'/shelves' localTombstoned.
    final localTombstoned = {
      for (final d in await (db.select(
        db.localDeletions,
      )..where((d) => d.kind.equals('copy'))).get())
        d.bookId,
    };

    final listed = await requests.copies;
    final localCopies = await db.select(db.physicalCopies).get();
    final localUpdatedAt = {for (final c in localCopies) c.id: c.updatedAt};
    final localBookIds = {
      for (final b in await db.select(db.books).get()) b.id,
    };

    final adopted = <String>[];
    await db.transaction(() async {
      for (final c in listed.copies) {
        if (localTombstoned.contains(c.id)) continue;
        if (!localBookIds.contains(c.bookId)) {
          // Recorded as an issue, not silently dropped: the cursor still
          // advances past this pull window, so an un-flagged skip here would
          // never be retried and the copy would be lost on this device for
          // good (unlike a shelf's per-book-id filter, a copy *is* its one
          // book — there's no partial form to keep retrying towards).
          issues.add(
            SyncIssue(
              bookId: c.id,
              title: c.location ?? c.id,
              stage: 'copy',
              note: SyncNote.copyMissing,
              message: c.bookId,
            ),
          );
          continue;
        }

        final local = localUpdatedAt[c.id];
        final server = c.updatedAt;
        if (local != null && server != null && !local.isBefore(server)) {
          continue;
        }
        adopted.add(c.id);

        await db
            .into(db.physicalCopies)
            .insertOnConflictUpdate(
              PhysicalCopiesCompanion.insert(
                id: c.id,
                bookId: c.bookId,
                location: Value(c.location),
                condition: Value(c.condition),
                notes: Value(c.notes),
                updatedAt: server == null
                    ? const Value.absent()
                    : Value(server),
              ),
            );
      }
    });

    if (adopted.isNotEmpty) {
      await (db.update(db.physicalCopies)..where((c) => c.id.isIn(adopted)))
          .write(const PhysicalCopiesCompanion(needsPush: Value(false)));
    }
    return (pulled: adopted.length, deletedLocally: deletedLocally);
  }

  /// Pulls loans: applies the server's loan tombstones (rare in practice — a
  /// loan is normally removed only via its copy's cascade, not its own
  /// delete), then upserts loans LWW by `updatedAt`. A loan naming a copy
  /// this device doesn't hold is skipped and recorded as an issue, same
  /// FK-safety-with-visibility reasoning as `_pullCopies` (and the same
  /// permanent-loss risk a silent skip would create). Adopted loans have
  /// `needsPush` cleared, same as copies' handling.
  Future<({int pulled, int deletedLocally})> _pullLoans(
    _PullRequests requests,
    List<SyncIssue> issues,
  ) async {
    final db = _db;

    var deletedLocally = 0;
    for (final id in await requests.loanDeletions) {
      final row = await (db.select(
        db.loans,
      )..where((l) => l.id.equals(id))).getSingleOrNull();
      if (row == null || row.needsPush) continue;
      try {
        // Raw delete, not a service method: there is no deleteLoan, and this
        // must not record a tombstone (the server already knows) — same
        // contract as the recordTombstone: false calls in _pullShelves/
        // _pullCopies. If a deleteLoan is ever added, it must take the same
        // parameter and be called that way here.
        await (db.delete(db.loans)..where((l) => l.id.equals(id))).go();
        deletedLocally++;
      } catch (e) {
        issues.add(
          SyncIssue(
            bookId: id,
            title: row.borrower,
            stage: 'delete',
            message: '$e',
            error: e,
          ),
        );
      }
    }

    // Loans deleted locally but not yet pushed: skip them below, same
    // reasoning as books'/shelves'/copies' localTombstoned. (No app code path
    // creates one of these today, but the pull side stays symmetric with push.)
    final localTombstoned = {
      for (final d in await (db.select(
        db.localDeletions,
      )..where((d) => d.kind.equals('loan'))).get())
        d.bookId,
    };

    final listed = await requests.loans;
    final localLoans = await db.select(db.loans).get();
    final localUpdatedAt = {for (final l in localLoans) l.id: l.updatedAt};
    final localCopyIds = {
      for (final c in await db.select(db.physicalCopies).get()) c.id,
    };

    final adopted = <String>[];
    await db.transaction(() async {
      for (final l in listed.loans) {
        if (localTombstoned.contains(l.id)) continue;
        if (!localCopyIds.contains(l.copyId)) {
          issues.add(
            SyncIssue(
              bookId: l.id,
              title: l.borrower,
              stage: 'loan',
              note: SyncNote.loanCopyMissing,
              message: l.copyId,
            ),
          );
          continue;
        }

        final local = localUpdatedAt[l.id];
        final server = l.updatedAt;
        if (local != null && server != null && !local.isBefore(server)) {
          continue;
        }
        adopted.add(l.id);

        await db
            .into(db.loans)
            .insertOnConflictUpdate(
              LoansCompanion.insert(
                id: l.id,
                copyId: l.copyId,
                borrower: l.borrower,
                loanedAt: Value(l.loanedAt),
                returnedAt: Value(l.returnedAt),
                dueAt: Value(l.dueAt),
                borrowerContact: Value(l.borrowerContact),
                notes: Value(l.notes),
                reminderSentAt: Value(l.reminderSentAt),
                remind: Value(l.remind),
                updatedAt: server == null
                    ? const Value.absent()
                    : Value(server),
              ),
            );
      }
    });

    if (adopted.isNotEmpty) {
      await (db.update(db.loans)..where((l) => l.id.isIn(adopted))).write(
        const LoansCompanion(needsPush: Value(false)),
      );
    }
    return (pulled: adopted.length, deletedLocally: deletedLocally);
  }

  /// Copies of books the server is not told about: kept on this device, or in
  /// the trash. Nor is it told about their loans and photos; it would only
  /// refuse them, on every sync.
  Future<Set<String>> _copiesKeptHere() async {
    final books = _db.selectOnly(_db.books)
      ..addColumns([_db.books.id])
      ..where(
        _db.books.syncExcluded.equals(true) | _db.books.deletedAt.isNotNull(),
      );
    final copies = await (_db.select(
      _db.physicalCopies,
    )..where((c) => c.bookId.isInQuery(books))).get();
    return {for (final c in copies) c.id};
  }

  /// Clears a pushed row's dirty flag, unless the row changed while the request
  /// was out: that change has not been sent, so it keeps its place in the queue.
  ///
  /// Compares the whole row rather than its clock, which only counts seconds.
  Future<void> _sentUnlessEdited<T extends Table, R>(
    TableInfo<T, R> table,
    R sent,
    Expression<bool> Function(T) where,
    Insertable<R> clear,
  ) => _db.transaction(() async {
    final now = await (_db.select(table)..where(where)).getSingleOrNull();
    if (now == sent) await (_db.update(table)..where(where)).write(clear);
  });

  /// Pushes local books (and their covers/files) up to the server, propagating
  /// local deletes first and upserting by id so pull and push stay consistent.
  /// Only dirty books are sent. Books the caller can't write on the server (e.g.
  /// shared read-only) are recorded as issues and skipped. [onProgress] reports
  /// per-book progress. Returns a [SyncReport].
  Future<SyncReport> push(
    VellumServerClient client, {
    SyncProgress? onProgress,
    SyncScope scope = SyncScope.everything,
  }) async {
    if (_running) {
      throw StateError('a sync is already in progress');
    }
    _running = true;
    try {
      return await _push(client, onProgress: onProgress, scope: scope);
    } finally {
      _running = false;
    }
  }

  Future<SyncReport> _push(
    VellumServerClient client, {
    SyncProgress? onProgress,
    SyncScope scope = SyncScope.everything,
  }) async {
    final db = _db;
    final issues = <SyncIssue>[];

    // Propagate local deletes first, then stop tracking them regardless of the
    // outcome: 404 = already gone; 403 = we don't own the server copy (deleting
    // a shared book locally is a local-only act — it will legitimately return
    // on the next pull).
    var deletedRemotely = 0;
    final deletions = scope.books
        ? await (db.select(
            db.localDeletions,
          )..where((d) => d.kind.equals('book'))).get()
        : const <LocalDeletion>[];
    for (final d in deletions) {
      try {
        await client.deleteBook(d.bookId);
      } on ServerException catch (e) {
        // Already gone or not permitted: drop the tombstone. Anything that can
        // pass (an expired session, a server in trouble) keeps it for later.
        if (_worthRetrying(e)) continue;
      }
      await (db.delete(
        db.localDeletions,
      )..where((t) => t.bookId.equals(d.bookId))).go();
      deletedRemotely++;
    }

    // Only push books changed since their last successful push. `needsPush`
    // defaults true, so a fresh library still pushes everything once; the
    // server's no-op guard keeps that first sweep from churning timestamps.
    //
    // Trashed books (plan 5 #52) are excluded: they are neither dirty nor
    // deleted as far as the server is concerned, and won't be either way until
    // the grace period expires — at which point the real delete writes a
    // tombstone and the loop above pushes *that*. Pushing them meanwhile would
    // send edits the user has already taken back.
    // Books kept on this device only are skipped for the same reason trashed
    // ones are: the server is not owed them. An excluded book that was pushed
    // before stays on the server — stopping the traffic is not the same as
    // recalling what already went, and taking it back would remove it from
    // everyone the library is shared with.
    final books = !scope.books
        ? const <Book>[]
        : await (db.select(db.books)..where(
                (b) =>
                    b.needsPush.equals(true) &
                    b.deletedAt.isNull() &
                    b.syncExcluded.equals(false),
              ))
              .get();

    // Which files the server already has, so they aren't uploaded again. Only
    // books with local files need asking (performance round #5). A few ask
    // about themselves, one `GET .../files` each; past that, one listing of
    // the whole library is cheaper than a request per book. That listing used
    // to be fetched for every push, though: at 5,000 books it is 4.4 MB, for
    // the one book an auto-push after an edit usually carries.
    final booksWithFiles = {
      for (final row in await (db.selectOnly(
        db.bookFiles,
        distinct: true,
      )..addColumns([db.bookFiles.bookId])).get())
        row.read(db.bookFiles.bookId)!,
    };
    final asking = books.where((b) => booksWithFiles.contains(b.id)).length;
    final remoteHashesByBook = asking > _perBookFileQueries
        ? {
            for (final sb in (await client.listBooks()).books)
              sb.id: {for (final f in sb.files) f.sha256},
          }
        : null;

    // Batch-push metadata up front when the server supports it (plan 5 #7):
    // one or a few round trips instead of one PUT per book. Null (rather than
    // an empty map) means "use the per-book PUT below instead" -- an older
    // server, or the batch call itself failing outright, both fall back the
    // same way a missing capability would.
    Map<String, BatchPushResult>? batched;
    // One book is already one request: batching it would only add a handshake.
    if (books.length > 1) {
      try {
        if (await _supportsBatchPush(client)) {
          batched = await _pushBooksMetadataBatch(client, books);
        }
      } catch (_) {
        // Capability probe or the batch call failed outright -- fall back
        // silently to the per-book path below, same as an older server would.
        // Re-pushing a book the batch already applied is a no-op server-side
        // (upsert's unchanged-data guard), so the fallback is safe mid-way.
        batched = null;
      }
    }

    var pushed = 0;
    var pushDone = 0;
    // Books push concurrently; the metadata upsert, cover, and files for one
    // book stay ordered within its task.
    await _forEachBounded(books, (b) async {
      try {
        if (batched != null) {
          // Metadata already applied server-side by the batch call above;
          // an item missing from the response (shouldn't happen, but the
          // server is a separate process) is treated the same as an error.
          final result = batched[b.id];
          if (result == null || result.isError) {
            throw ServerException(
              result?.message ?? 'batch push did not report this book',
            );
          }
        } else {
          final details = await repository.detailsFor(b.id);
          await client.pushBook(
            id: b.id,
            title: b.title,
            subtitle: b.subtitle,
            description: b.description,
            isbn: b.isbn,
            publisher: b.publisher,
            publishedYear: b.publishedYear,
            pageCount: b.pageCount,
            spineStyle: b.spineStyle,
            updatedAt: b.updatedAt,
            authors: details.authors,
            genres: details.genres,
            // '' rather than null clears the membership server-side; null would
            // mean "nothing to say" and leave a stale series in place.
            series: await repository.seriesService.nameOf(b.id) ?? '',
            seriesIndex: b.seriesIndex,
            language: b.language,
          );
        }
        final cover = repository.coverFileOf(b);
        if (cover != null &&
            await cover.exists() &&
            !await _serverHasCover(b, cover)) {
          final etag = await client.uploadCover(
            b.id,
            await cover.readAsBytes(),
            contentType: p.extension(cover.path).toLowerCase() == '.png'
                ? 'image/png'
                : 'image/jpeg',
          );
          await _rememberCoverEtag(b.id, etag);
        }

        // Upload local files the server doesn't already have (dedup by hash).
        final localFiles = await (db.select(
          db.bookFiles,
        )..where((f) => f.bookId.equals(b.id))).get();
        if (localFiles.isNotEmpty) {
          // After the metadata push above, so a book new to the server is
          // there to be asked about.
          final remoteHashes = remoteHashesByBook != null
              ? remoteHashesByBook[b.id] ?? const <String>{}
              : {for (final f in await client.listFiles(b.id)) f.sha256};
          for (final lf in localFiles) {
            if (remoteHashes.contains(lf.sha256)) continue;
            // A server without audiobooks (before migration 0043) refuses the
            // upload; the audio stays here rather than failing the book.
            if (isAudioFormat(lf.format) && !await _supportsAudiobooks(client)) {
              continue;
            }
            // Not downloaded to this device: there are no bytes to send, and
            // the server is where the row came from anyway.
            if (!lf.present) continue;
            final file = repository.fileOf(lf);
            if (await file.exists()) {
              await client.uploadFileFrom(
                b.id,
                file,
                format: lf.format,
                durationMs: lf.durationMs,
                track: lf.track,
                label: lf.label,
                narrator: lf.narrator,
              );
            }
          }
        }
        // Fully pushed: clear the dirty flag so the next sync skips this book
        // until it changes again. Which it may have done already: a big file
        // takes minutes to go up, and an edit made meanwhile has moved the
        // clock on. That edit is still to be sent.
        await (db.update(db.books)..where(
              (x) => x.id.equals(b.id) & x.updatedAt.equals(b.updatedAt),
            ))
            .write(const BooksCompanion(needsPush: Value(false)));
        pushed++;
      } catch (e) {
        // Read-only, rejected, or a blob error — leave it dirty and record it.
        issues.add(
          SyncIssue(
            bookId: b.id,
            title: b.title,
            stage: 'push',
            message: e is ServerException ? e.message : '$e',
            error: e,
          ),
        );
      } finally {
        onProgress?.call(++pushDone, books.length, SyncPhase.pushingBooks);
      }
    });

    // Shelves and copies before loans: either referencing a book pushed for
    // the first time just above must find that book already on the server,
    // or the server rejects/drops the reference (shelves.rs::
    // existing_book_ids; physical_copies.rs::upsert requires the book to
    // already exist). Loans go last for the same reason, one level down:
    // a loan for a copy pushed for the first time just above needs that
    // copy already on the server.
    const nothing = (pushed: 0, deletedRemotely: 0);
    final shelfResult = scope.books
        ? await _pushShelves(client, issues)
        : nothing;
    final copyResult = scope.copies
        ? await _pushCopies(client, issues)
        : nothing;
    final loanResult = scope.loans ? await _pushLoans(client, issues) : nothing;
    final photoPushed = scope.copyPhotos
        ? await _pushCopyPhotos(client, issues)
        : 0;
    final personalPushed = await _pushPersonal(client, issues, scope);

    return SyncReport(
      pushed:
          pushed +
          shelfResult.pushed +
          copyResult.pushed +
          loanResult.pushed +
          photoPushed +
          personalPushed,
      deletedRemotely:
          deletedRemotely +
          shelfResult.deletedRemotely +
          copyResult.deletedRemotely +
          loanResult.deletedRemotely,
      issues: issues,
    );
  }

  // ---- copy photos (plan 6 #4) --------------------------------------------
  //
  // Library data, so this is the blob pattern rather than the personal one: a
  // row, then its bytes. Photos ride *after* copies in both directions — a
  // photo names a copy, and the foreign key needs it there first.

  Future<({int pulled, int deletedLocally})> _pullCopyPhotos(
    VellumServerClient client,
    _PullRequests requests,
    List<SyncIssue> issues,
  ) async {
    final db = _db;
    var pulled = 0;
    var deletedLocally = 0;
    try {
      for (final id in await requests.copyPhotoDeletions) {
        final rows = await (db.select(
          db.copyPhotos,
        )..where((ph) => ph.id.equals(id) & ph.needsPush.equals(false))).get();
        for (final row in rows) {
          final file = File(p.join(_dataDir.path, row.path));
          if (file.existsSync()) {
            try {
              await file.delete();
            } catch (_) {
              // The row goes either way; a stray image is swept by Library
              // health rather than being worth failing a sync over.
            }
          }
        }
        deletedLocally += await (db.delete(
          db.copyPhotos,
        )..where((ph) => ph.id.equals(id) & ph.needsPush.equals(false))).go();
      }

      final known = {
        for (final c in await db.select(db.physicalCopies).get()) c.id,
      };
      final remote = await requests.copyPhotos;
      for (final photo in remote.entries) {
        // A copy this device doesn't have — a share it hasn't taken, or a copy
        // whose own pull failed. The foreign key would otherwise abort.
        if (!known.contains(photo.copyId)) continue;
        final local = await (db.select(
          db.copyPhotos,
        )..where((ph) => ph.id.equals(photo.id))).getSingleOrNull();
        if (local != null &&
            photo.updatedAt != null &&
            !local.updatedAt.isBefore(photo.updatedAt!)) {
          continue;
        }
        // The id comes off the wire and is about to become a file path, so it
        // goes through the same check covers and book files use (M2).
        if (!_isSafeSegment(photo.id)) continue;
        final rel = p.join(CopyPhotoService.dirName, '${photo.id}.jpg');
        final file = File(p.join(_dataDir.path, rel));
        if (!file.existsSync()) {
          try {
            final bytes = await client.downloadCopyPhotoImage(photo.id);
            if (bytes != null) {
              await file.parent.create(recursive: true);
              await file.writeAsBytes(bytes, flush: true);
            }
          } catch (e) {
            issues.add(_personalIssue('file', SyncNote.copyPhotoDownload, e));
            continue; // no row without its image — it would render as a gap
          }
        }
        await db
            .into(db.copyPhotos)
            .insertOnConflictUpdate(
              CopyPhotosCompanion.insert(
                id: photo.id,
                copyId: photo.copyId,
                path: rel,
                caption: Value(photo.caption),
                takenAt: Value(photo.takenAt ?? DateTime.now()),
                updatedAt: Value(photo.updatedAt ?? DateTime.now()),
                needsPush: const Value(false),
              ),
            );
        pulled++;
      }
    } catch (e) {
      if (!_serverLacksPersonal(e)) {
        issues.add(_personalIssue('pull', SyncNote.copyPhotosPull, e));
      }
    }
    return (pulled: pulled, deletedLocally: deletedLocally);
  }

  Future<int> _pushCopyPhotos(
    VellumServerClient client,
    List<SyncIssue> issues,
  ) async {
    final db = _db;
    var pushed = 0;

    final tombstones = await (db.select(
      db.localDeletions,
    )..where((d) => d.kind.equals('copy_photo'))).get();
    for (final t in tombstones) {
      try {
        await client.deleteCopyPhoto(t.bookId);
        await (db.delete(
          db.localDeletions,
        )..where((d) => d.bookId.equals(t.bookId))).go();
        pushed++;
      } catch (e) {
        if (_serverLacksPersonal(e)) {
          await (db.delete(
            db.localDeletions,
          )..where((d) => d.bookId.equals(t.bookId))).go();
        } else {
          issues.add(_personalIssue('delete', SyncNote.copyPhotoDelete, e));
        }
      }
    }

    final dirty = await (db.select(
      db.copyPhotos,
    )..where((ph) => ph.needsPush.equals(true))).get();
    final keptHere = dirty.isEmpty ? const <String>{} : await _copiesKeptHere();
    for (final photo in dirty) {
      if (keptHere.contains(photo.copyId)) continue;
      try {
        await client.pushCopyPhoto(
          id: photo.id,
          copyId: photo.copyId,
          caption: photo.caption,
          takenAt: photo.takenAt,
          updatedAt: photo.updatedAt,
        );
        final file = File(p.join(_dataDir.path, photo.path));
        if (file.existsSync()) {
          await client.uploadCopyPhotoImage(photo.id, await file.readAsBytes());
        }
        await _sentUnlessEdited(
            db.copyPhotos, photo, (row) => row.id.equals(photo.id),
            const CopyPhotosCompanion(needsPush: Value(false)));
        pushed++;
      } catch (e) {
        // View-only, or a copy the server doesn't have yet. It stays dirty and
        // rides the next sync.
        issues.add(_personalIssue('push', SyncNote.copyPhotoPush, e));
      }
    }
    return pushed;
  }

  // ---- personal data ------------------------------------------------------
  //
  // Highlights, notes, bookmarks and reading sittings. Everything here is
  // scoped to the account server-side, so a shared library holds several
  // people's marks in the same book without any of them seeing the others'.
  //
  // Two shapes, handled differently on purpose:
  //
  // - **Annotations are mutable**, so they are last-write-wins on `updatedAt`
  //   with tombstones, exactly like books.
  // - **Sessions are immutable facts**, so the merge is a union keyed by id.
  //   Nothing is ever edited, so nothing can conflict — a re-push is the same
  //   fact arriving twice, and the server ignores it.

  /// Brings the local profile and the account's in step.
  ///
  /// Last-write-wins on the server's `profile_updated_at` against the local
  /// stamp, and the photo follows the name: whichever side is newer wins both,
  /// so a device never ends up with one person's name and another's face.
  ///
  /// Runs on the pull side and pushes as part of it, because the comparison
  /// needs both stamps in hand at once — splitting it across the two passes
  /// would mean fetching the profile twice to answer one question.
  Future<void> _syncProfile(
    VellumServerClient client,
    _PullRequests requests,
    List<SyncIssue> issues,
  ) async {
    final local = profile;
    if (local == null) return;
    try {
      final remote = await requests.profile;
      final localStamp = local.updatedAt;
      final remoteStamp = remote.updatedAt;
      final remoteIsNewer =
          localStamp == null ||
          (remoteStamp != null && remoteStamp.isAfter(localStamp));

      if (remoteIsNewer) {
        if (remote.displayName.isNotEmpty && remote.displayName != local.name) {
          await local.adopt(name: remote.displayName, at: remoteStamp);
        }
        final bytes = await client.fetchAvatar();
        if (bytes != null) {
          await local.adoptPhoto(bytes, at: remoteStamp);
        } else if (local.photoPath != null) {
          await local.clearPhoto();
        }
        return;
      }

      // Ours is newer (or the account has nothing yet): publish it.
      if (local.name.isNotEmpty && local.name != remote.displayName) {
        await client.pushDisplayName(local.name);
      }
      final path = local.photoPath;
      if (path != null) {
        final file = File(path);
        if (file.existsSync()) {
          await client.pushAvatar(await file.readAsBytes());
        }
      } else if (remote.hasAvatar) {
        await client.deleteAvatar();
      }
    } catch (e) {
      if (!_serverLacksPersonal(e)) {
        issues.add(_personalIssue('push', SyncNote.profilePush, e));
      }
    }
  }

  /// Whether this failure is just an older server that predates personal data.
  ///
  /// A server without migration 0023 has no `/api/annotations` at all, and
  /// answers 404. That is not a problem to report on every sync forever — it is
  /// a server that hasn't been upgraded, and the library still syncs perfectly
  /// well without it. Same reasoning as the batch-push capability probe.
  ///
  /// Reads the status off the exception rather than matching on the message:
  /// a 404 whose body happens to spell out something else is still a 404, and
  /// a message containing "404" for another reason is not.
  bool _serverLacksPersonal(Object error) =>
      error is ServerException && error.statusCode == 404;

  /// Personal-data failures have no single book to name, so they report under
  /// the category rather than pretending to.
  SyncIssue _personalIssue(String stage, SyncNote note, Object error) =>
      SyncIssue(
        bookId: '',
        title: '',
        stage: stage,
        message: '$error',
        error: error,
        note: note,
      );

  /// Combines the server's copy of a book's status with this device's, by the
  /// same rules the server merges a push with (`mergeStatus`), and writes the
  /// result here if it differs. Returns whether anything was written.
  ///
  /// [pending] says this device has a change the server has not had yet. Then
  /// the local copy is the one *arriving* — it is about to be pushed, and the
  /// server will merge it the same way — and it stays queued. Otherwise the
  /// server's copy is the newcomer, and the flag is set only if the merge kept
  /// something the server lacks: a rating it has never heard of, or a finish
  /// it would otherwise not count.
  Future<bool> _adoptStatus(
    Book local,
    RemoteBookStatus remote, {
    required bool pending,
  }) async {
    final mine = StatusState.ofBook(local);
    final theirs = StatusState(
      status: remote.status,
      startedAt: remote.startedAt,
      finishedAt: remote.finishedAt,
      readCount: remote.readCount,
      inferred: remote.hasRating && remote.inferred,
      updatedAt: remote.updatedAt,
      // A server that predates ratings is silent about this one, not saying
      // "unrated": undated, so the merge keeps what this device holds.
      rating: remote.hasRating ? remote.rating : null,
      ratingUpdatedAt: remote.hasRating ? remote.ratingUpdatedAt : null,
    );
    final merged = pending
        ? mergeStatus(theirs, mine)
        : mergeStatus(mine, theirs);
    final needsPush =
        pending || !merged.sameAs(theirs, withRating: remote.hasRating);
    final unchanged =
        merged.sameAs(mine) &&
        merged.updatedAt == mine.updatedAt &&
        merged.ratingUpdatedAt == mine.ratingUpdatedAt &&
        needsPush == local.statusNeedsPush;
    if (unchanged) return false;
    await (_db.update(_db.books)..where((b) => b.id.equals(local.id))).write(
      BooksCompanion(
        status: Value(merged.status),
        startedAt: Value(merged.startedAt),
        finishedAt: Value(merged.finishedAt),
        readCount: Value(merged.readCount),
        statusInferred: Value(merged.inferred),
        statusUpdatedAt: Value(merged.updatedAt),
        rating: Value(merged.rating),
        ratingUpdatedAt: Value(merged.ratingUpdatedAt),
        statusNeedsPush: Value(needsPush),
      ),
    );
    return true;
  }

  Future<int> _pullPersonal(
    _PullRequests requests,
    List<SyncIssue> issues,
    SyncScope scope,
  ) async {
    if (!scope.annotations && !scope.sessions && !scope.books) return 0;
    final db = _db;
    var pulled = 0;
    // Books this device actually has. An annotation whose book failed its own
    // pull — or belongs to a share this device hasn't taken — would otherwise
    // violate the foreign key and abort the whole sync.
    final known = {for (final b in await db.select(db.books).get()) b.id};

    // Annotations and reader notes travel together: a note *is* a
    // `book_note` row on the same personal channel, and "sync my highlights but
    // not my private note on the same book" is a distinction nobody asked for.
    if (scope.annotations) {
      try {
        final deletions = await requests.annotationDeletions;
        for (final tombstone in deletions.entries) {
          final removed = await (db.delete(
            db.annotations,
          )..where(
                (a) => a.id.equals(tombstone.id) & a.needsPush.equals(false),
              )).go();
          if (removed > 0) pulled++;
        }

        final remote = await requests.annotations;
        for (final a in remote.entries) {
          if (!known.contains(a.bookId)) continue;
          final local = await (db.select(
            db.annotations,
          )..where((row) => row.id.equals(a.id))).getSingleOrNull();
          // Last-write-wins, and a tie keeps what is already here: re-applying
          // an identical row would only clear its `needsPush` for no reason.
          if (local != null &&
              a.updatedAt != null &&
              !local.updatedAt.isBefore(a.updatedAt!)) {
            continue;
          }
          await db
              .into(db.annotations)
              .insertOnConflictUpdate(
                AnnotationsCompanion.insert(
                  id: a.id,
                  bookId: a.bookId,
                  kind: a.kind,
                  page: Value(a.page),
                  chapter: Value(a.chapter),
                  locator: Value(a.locator),
                  quotedText: Value(a.quotedText),
                  note: Value(a.note),
                  color: Value(a.color),
                  ink: Value(a.ink),
                  createdAt: Value(a.createdAt ?? DateTime.now()),
                  updatedAt: Value(a.updatedAt ?? DateTime.now()),
                  // It came *from* the server, so it is not waiting to go there.
                  needsPush: const Value(false),
                ),
              );
          pulled++;
        }
      } catch (e) {
        if (!_serverLacksPersonal(e)) {
          issues.add(_personalIssue('pull', SyncNote.annotationsPull, e));
        }
      }
    }

    if (scope.sessions) {
      try {
        final remote = await requests.sessions;
        for (final s in remote.entries) {
          if (!known.contains(s.bookId)) continue;
          await db
              .into(db.readingSessions)
              .insertOnConflictUpdate(
                ReadingSessionsCompanion.insert(
                  id: s.id,
                  bookId: s.bookId,
                  startedAt: s.startedAt,
                  endedAt: s.endedAt,
                  startPage: Value(s.startPage),
                  endPage: Value(s.endPage),
                  deviceId: Value(s.deviceId),
                  deviceLabel: Value(s.deviceLabel),
                  kind: Value(s.kind),
                  startSecond: Value(s.startSecond),
                  endSecond: Value(s.endSecond),
                  needsPush: const Value(false),
                ),
              );
          pulled++;
        }
      } catch (e) {
        if (!_serverLacksPersonal(e)) {
          issues.add(_personalIssue('pull', SyncNote.readingSessionsPull, e));
        }
      }
    }

    if (scope.books) {
      // No capability probe on this side: `/api/statuses` carries no book id,
      // so a 404 here means the endpoint is missing and nothing else — the
      // same reading `_serverLacksPersonal` makes for every other personal
      // list. The push is the ambiguous one.
      try {
        final statuses = await requests.statuses;
        for (final remote in statuses.entries) {
          if (!known.contains(remote.bookId)) continue;
          final local = await (db.select(
            db.books,
          )..where((b) => b.id.equals(remote.bookId))).getSingleOrNull();
          if (local == null) continue;
          if (await _adoptStatus(
            local,
            remote,
            pending: local.statusNeedsPush,
          )) {
            pulled++;
          }
        }
      } catch (e) {
        if (!_serverLacksPersonal(e)) {
          issues.add(_personalIssue('pull', SyncNote.readingStatusesPull, e));
        }
      }

      try {
        for (final remote in (await requests.upNext).entries) {
          if (!known.contains(remote.bookId)) continue;
          if (await _adoptUpNext(remote)) pulled++;
        }
      } catch (e) {
        if (!_serverLacksPersonal(e)) {
          issues.add(_personalIssue('pull', SyncNote.upNextPull, e));
        }
      }
    }

    if (scope.annotations) {
      try {
        final notes = await requests.notes;
        for (final n in notes.entries) {
          final local = await (db.select(
            db.books,
          )..where((b) => b.id.equals(n.bookId))).getSingleOrNull();
          if (local == null) continue;
          // Last-write-wins, as for annotations. Our own push comes back on
          // the next pull, so without this a note written on since then was
          // replaced by its earlier self.
          final mine = local.readerNotesUpdatedAt;
          final theirs = n.updatedAt;
          if (mine != null && (theirs == null || !mine.isBefore(theirs))) {
            continue;
          }
          await (db.update(
            db.books,
          )..where((b) => b.id.equals(n.bookId))).write(
            BooksCompanion(
              readerNotes: Value(n.note.isEmpty ? null : n.note),
              readerNotesUpdatedAt: Value(n.updatedAt),
              readerNotesNeedsPush: const Value(false),
            ),
          );
          pulled++;
        }
      } catch (e) {
        if (!_serverLacksPersonal(e)) {
          issues.add(_personalIssue('pull', SyncNote.readerNotesPull, e));
        }
      }
    }
    return pulled;
  }

  Future<int> _pushPersonal(
    VellumServerClient client,
    List<SyncIssue> issues,
    SyncScope scope,
  ) async {
    if (!scope.annotations && !scope.sessions && !scope.books) return 0;
    final db = _db;
    var pushed = 0;

    // Books this device keeps to itself (the bundled samples among them) were
    // never pushed, so the server answers every personal row for them with
    // "no such book" — one issue per sync, for ever. Nothing personal about
    // such a book leaves the device.
    final excluded = {
      for (final row in await (db.selectOnly(db.books)
            ..addColumns([db.books.id])
            ..where(db.books.syncExcluded.equals(true)))
          .get())
        row.read(db.books.id)!,
    };

    // Deletions first, so a delete followed by a re-add in the same window
    // lands in that order rather than the reverse.
    final tombstones = scope.annotations
        ? await (db.select(
            db.localDeletions,
          )..where((d) => d.kind.equals('annotation'))).get()
        : const <LocalDeletion>[];
    for (final t in tombstones) {
      try {
        await client.deleteAnnotation(t.bookId);
        await (db.delete(
          db.localDeletions,
        )..where((d) => d.bookId.equals(t.bookId))).go();
        pushed++;
      } catch (e) {
        // A 404 means the server never had it — the tombstone has done its job
        // either way, so it goes rather than being retried forever.
        //
        // Asked of the status code, not of the message: `ServerException`
        // prints the server's own words ("no such annotation") and nothing
        // else, so a `contains('404')` never matched and every erased mark the
        // server had not seen — a page drawn on and rubbed out between two
        // syncs — was reported as a failed deletion, on every sync, for good.
        if (e is ServerException && e.statusCode == 404) {
          await (db.delete(
            db.localDeletions,
          )..where((d) => d.bookId.equals(t.bookId))).go();
        } else {
          issues.add(_personalIssue('delete', SyncNote.annotationDelete, e));
        }
      }
    }

    // Writing on the page is a kind an older server does not know: it answers
    // 400, which is an error rather than a 404's "no such endpoint", so a
    // client that pushed it anyway would report a failed sync on every pass
    // and never clear the flag. Ask instead — and only when there is ink
    // waiting, so an ordinary sync still costs no handshake.
    final inkWaiting =
        scope.annotations &&
        await (db.select(db.annotations)
                  ..where(
                    (a) =>
                        a.needsPush.equals(true) &
                        a.kind.equals(AnnotationKind.ink.name),
                  )
                  ..limit(1))
                .getSingleOrNull() !=
            null;
    final canInk = !inkWaiting || await _supportsInk(client);

    final dirty = scope.annotations
        ? await (db.select(
            db.annotations,
          )..where((a) => a.needsPush.equals(true))).get()
        : const <Annotation>[];
    for (final a in dirty) {
      if (excluded.contains(a.bookId)) continue;
      // Ink waits for a server that can take it, rather than failing every
      // sync until one arrives. The flag stays set, so it goes the moment the
      // server is upgraded.
      if (!canInk && AnnotationKind.parse(a.kind) == AnnotationKind.ink) {
        continue;
      }
      try {
        await client.pushAnnotation(
          id: a.id,
          bookId: a.bookId,
          kind: a.kind,
          page: a.page,
          chapter: a.chapter,
          locator: a.locator,
          quotedText: a.quotedText,
          note: a.note,
          color: a.color,
          ink: a.ink,
          createdAt: a.createdAt,
          updatedAt: a.updatedAt,
        );
        await _sentUnlessEdited(db.annotations, a, (row) => row.id.equals(a.id),
            const AnnotationsCompanion(needsPush: Value(false)));
        pushed++;
      } catch (e) {
        // A book the server doesn't have (or won't share) is not an error worth
        // stopping for — the annotation stays dirty and rides the next sync,
        // once its book has been pushed.
        issues.add(_personalIssue('push', SyncNote.annotationPush, e));
      }
    }

    final sessions = scope.sessions
        ? await (db.select(
            db.readingSessions,
          )..where((s) => s.needsPush.equals(true))).get()
        : const <ReadingSession>[];
    // A server without migration 0044 would store a listening sitting as
    // reading time (it drops `kind`), so those wait, still dirty, until the
    // server says it knows them — as `book_status` does. Asked only when there
    // is one to send.
    final listenOk = sessions.any((s) => s.kind != 'read')
        ? await _supportsListeningSessions(client)
        : false;
    for (final s in sessions) {
      if (excluded.contains(s.bookId)) continue;
      if (s.kind != 'read' && !listenOk) continue;
      try {
        await client.pushSession(
          id: s.id,
          bookId: s.bookId,
          startedAt: s.startedAt,
          endedAt: s.endedAt,
          startPage: s.startPage,
          endPage: s.endPage,
          deviceId: s.deviceId,
          deviceLabel: s.deviceLabel,
          kind: s.kind,
          startSecond: s.startSecond,
          endSecond: s.endSecond,
        );
        await (db.update(db.readingSessions)
              ..where((row) => row.id.equals(s.id)))
            .write(const ReadingSessionsCompanion(needsPush: Value(false)));
        pushed++;
      } catch (e) {
        issues.add(_personalIssue('push', SyncNote.readingSessionPush, e));
      }
    }

    final notedBooks = scope.annotations
        ? await (db.select(
            db.books,
          )..where(
            (b) =>
                b.readerNotesNeedsPush.equals(true) &
                b.syncExcluded.equals(false),
          )).get()
        : const <Book>[];
    for (final b in notedBooks) {
      try {
        await client.pushBookNote(
          bookId: b.id,
          note: b.readerNotes ?? '',
          updatedAt: b.readerNotesUpdatedAt,
        );
        await (db.update(db.books)..where(
              (row) =>
                  row.id.equals(b.id) &
                  row.readerNotes.equalsNullable(b.readerNotes),
            ))
            .write(const BooksCompanion(readerNotesNeedsPush: Value(false)));
        pushed++;
      } catch (e) {
        issues.add(_personalIssue('push', SyncNote.readerNotePush, e));
      }
    }

    // Reading status: personal like the note above, and on the books scope
    // rather than the annotations one — "finished" is about the catalogue
    // entry, not about marginalia, and someone syncing books without
    // highlights still expects a book they finished to be finished elsewhere.
    //
    // Asked of the server rather than discovered from a 404: a book this
    // device keeps to itself, or has trashed, was never pushed, so its status
    // would PUT against an id the server has never heard of — and a 404 read
    // as "old server" would swallow the error *and* leave the flag set, one
    // doomed request per book on every sync from here on.
    //
    // And only for books the server already has (`needsPush` clear — the book
    // push above runs first): a status for a book whose own push failed this
    // time waits for it, rather than drawing a 404 for an id the server has
    // not met yet.
    final dirtyStatuses = scope.books
        ? await (db.select(db.books)..where(
                (b) =>
                    b.statusNeedsPush.equals(true) &
                    b.needsPush.equals(false) &
                    b.deletedAt.isNull() &
                    b.syncExcluded.equals(false),
              ))
              .get()
        : const <Book>[];
    // The handshake only when there is something to send: a push with nothing
    // to say must not cost a request to find that out (see the batch-push
    // handshake, which is skipped for the same reason).
    final statusBooks =
        dirtyStatuses.isNotEmpty && await _supportsBookStatus(client)
        ? dirtyStatuses
        : const <Book>[];
    for (final b in statusBooks) {
      try {
        final stored = await client.pushBookStatus(
          bookId: b.id,
          status: b.status,
          startedAt: b.startedAt,
          finishedAt: b.finishedAt,
          readCount: b.readCount,
          inferred: b.statusInferred,
          updatedAt: b.statusUpdatedAt,
          rating: b.rating,
          ratingUpdatedAt: b.ratingUpdatedAt,
        );
        final now = await (db.select(
          db.books,
        )..where((row) => row.id.equals(b.id))).getSingleOrNull();
        // Changed again while the request was out: that change is still to
        // go, so leave the flag and the row alone for the next pass.
        final untouched =
            now != null &&
            now.statusUpdatedAt == b.statusUpdatedAt &&
            now.ratingUpdatedAt == b.ratingUpdatedAt &&
            StatusState.ofBook(now).sameAs(StatusState.ofBook(b));
        if (untouched) {
          if (stored != null) {
            // The server answers with its merge, which is not always what was
            // sent — a guess that lost to a finish from elsewhere, a read count
            // it already had higher. Taking it now, rather than a pull later,
            // is what keeps the shelf from showing the guess in the meantime.
            await _adoptStatus(now, stored, pending: false);
          } else {
            await (db.update(db.books)..where((row) => row.id.equals(b.id)))
                .write(const BooksCompanion(statusNeedsPush: Value(false)));
          }
        }
        pushed++;
      } on ServerException catch (e) {
        if (e.statusCode == 404) {
          // The server has the feature (asked above) and the book was pushed,
          // so a 404 means the book is not one this account can see any more:
          // deleted elsewhere, or no longer shared. There is nowhere to send
          // the status, and retrying every sync would only report the same
          // failure forever. It stays on this device.
          await (db.update(db.books)..where((row) => row.id.equals(b.id)))
              .write(const BooksCompanion(statusNeedsPush: Value(false)));
        } else {
          issues.add(_personalIssue('push', SyncNote.readingStatusPush, e));
        }
      } catch (e) {
        issues.add(_personalIssue('push', SyncNote.readingStatusPush, e));
      }
    }

    if (scope.books) pushed += await _pushUpNext(client, issues);
    return pushed;
  }

  /// Sends the changed places in "Up next", under the same conditions as the
  /// reading status above and for the same reasons: only for books the server
  /// already has, and only once it says it knows the list.
  Future<int> _pushUpNext(
    VellumServerClient client,
    List<SyncIssue> issues,
  ) async {
    final db = _db;
    final rows = await (db.select(db.upNext).join([
      innerJoin(
        db.books,
        db.books.id.equalsExp(db.upNext.bookId),
        useColumns: false,
      ),
    ])..where(
            db.upNext.needsPush.equals(true) &
                db.books.needsPush.equals(false) &
                db.books.deletedAt.isNull() &
                db.books.syncExcluded.equals(false),
          ))
        .get();
    if (rows.isEmpty || !await _supportsUpNext(client)) return 0;
    var pushed = 0;
    for (final entry in [for (final r in rows) r.readTable(db.upNext)]) {
      Future<void> sent() => _sentUnlessEdited(
          db.upNext, entry, (row) => row.bookId.equals(entry.bookId),
          const UpNextCompanion(needsPush: Value(false)));
      try {
        final stored = await client.pushUpNext(
          bookId: entry.bookId,
          position: entry.position,
          removed: entry.removed,
          updatedAt: entry.updatedAt,
        );
        await sent();
        // Another device changed this book later than we did: take its answer
        // now rather than showing ours until the next pull.
        if (stored != null) await _adoptUpNext(stored);
        pushed++;
      } on ServerException catch (e) {
        if (e.statusCode == 404) {
          // The server has the list, so this is a book this account can't see
          // any more. See the reading status above.
          await sent();
        } else {
          issues.add(_personalIssue('push', SyncNote.upNextPush, e));
        }
      } catch (e) {
        issues.add(_personalIssue('push', SyncNote.upNextPush, e));
      }
    }
    return pushed;
  }

  /// Takes over the server's copy of one place in "Up next" unless this device
  /// changed it later. Returns whether anything was written.
  ///
  /// On a tie the server's copy wins, unless ours is still waiting to go: then
  /// it is about to be sent, and the server lets the last to arrive win a tie.
  /// Keeping ours in both cases would leave two devices that moved a book in
  /// the same second disagreeing for good.
  Future<bool> _adoptUpNext(RemoteUpNext remote) => _db.transaction(() async {
    final db = _db;
    final local = await (db.select(
      db.upNext,
    )..where((u) => u.bookId.equals(remote.bookId))).getSingleOrNull();
    final theirs = remote.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    if (local != null) {
      final same = local.position == remote.position &&
          local.removed == remote.removed &&
          local.updatedAt.isAtSameMomentAs(theirs);
      if (local.needsPush) {
        if (!local.updatedAt.isBefore(theirs)) return false;
      } else if (same) {
        return false;
      } else if (local.updatedAt.isAfter(theirs)) {
        // The server has lost what we sent, to a restored backup say.
        await (db.update(db.upNext)
              ..where((u) => u.bookId.equals(remote.bookId)))
            .write(const UpNextCompanion(needsPush: Value(true)));
        return false;
      }
    }
    await db
        .into(db.upNext)
        .insertOnConflictUpdate(
          UpNextCompanion.insert(
            bookId: remote.bookId,
            position: remote.position,
            removed: Value(remote.removed),
            updatedAt: Value(theirs),
            needsPush: const Value(false),
          ),
        );
    return true;
  });

  /// Pushes local shelf deletions, then dirty (`needsPush`) shelves with
  /// their full membership in order — the server replaces the list wholesale,
  /// same convention as the pull side.
  Future<({int pushed, int deletedRemotely})> _pushShelves(
    VellumServerClient client,
    List<SyncIssue> issues,
  ) async {
    final db = _db;

    var deletedRemotely = 0;
    for (final d in await (db.select(
      db.localDeletions,
    )..where((d) => d.kind.equals('shelf'))).get()) {
      try {
        await client.deleteShelf(d.bookId);
      } on ServerException catch (e) {
        // Already gone or not permitted: drop the tombstone. Anything that can
        // pass (an expired session, a server in trouble) keeps it for later.
        if (_worthRetrying(e)) continue;
      }
      await (db.delete(
        db.localDeletions,
      )..where((t) => t.bookId.equals(d.bookId))).go();
      deletedRemotely++;
    }

    final dirty = await (db.select(
      db.shelves,
    )..where((s) => s.needsPush.equals(true))).get();
    // An older server would take a smart shelf's name, drop its rules and hand
    // every other device an empty shelf. It stays here, still dirty, until the
    // server knows better.
    final sendSmart =
        dirty.any((s) => s.isSmart) && await _supportsSmartShelves(client);
    var pushed = 0;
    for (final s in dirty) {
      if (s.isSmart && !sendSmart) continue;
      try {
        final members =
            await (db.select(db.shelfBooks)
                  ..where((sb) => sb.shelfId.equals(s.id))
                  ..orderBy([(sb) => OrderingTerm.asc(sb.position)]))
                .get();
        await client.pushShelf(
          id: s.id,
          name: s.name,
          sortOrder: s.sortOrder,
          bookIds: [for (final m in members) m.bookId],
          updatedAt: s.updatedAt,
          personal: s.isPersonal,
          rules: s.rules,
        );
        await _sentUnlessEdited(db.shelves, s, (x) => x.id.equals(s.id),
            const ShelvesCompanion(needsPush: Value(false)));
        pushed++;
      } catch (e) {
        issues.add(
          SyncIssue(
            bookId: s.id,
            title: s.name,
            stage: 'push',
            message: e is ServerException ? e.message : '$e',
            error: e,
          ),
        );
      }
    }
    return (pushed: pushed, deletedRemotely: deletedRemotely);
  }

  /// Pushes local copy deletions, then dirty (`needsPush`) copies — always
  /// after books, so a copy's book already exists server-side by the time it
  /// pushes (see `_push`'s ordering note).
  Future<({int pushed, int deletedRemotely})> _pushCopies(
    VellumServerClient client,
    List<SyncIssue> issues,
  ) async {
    final db = _db;

    var deletedRemotely = 0;
    for (final d in await (db.select(
      db.localDeletions,
    )..where((d) => d.kind.equals('copy'))).get()) {
      try {
        await client.deleteCopy(d.bookId);
      } on ServerException catch (e) {
        // Already gone or not permitted: drop the tombstone. Anything that can
        // pass (an expired session, a server in trouble) keeps it for later.
        if (_worthRetrying(e)) continue;
      }
      await (db.delete(
        db.localDeletions,
      )..where((t) => t.bookId.equals(d.bookId))).go();
      deletedRemotely++;
    }

    final dirty = await (db.select(
      db.physicalCopies,
    )..where((c) => c.needsPush.equals(true))).get();
    final keptHere = dirty.isEmpty ? const <String>{} : await _copiesKeptHere();
    var pushed = 0;
    for (final c in dirty) {
      if (keptHere.contains(c.id)) continue;
      try {
        await client.pushCopy(
          id: c.id,
          bookId: c.bookId,
          location: c.location,
          condition: c.condition,
          notes: c.notes,
          updatedAt: c.updatedAt,
        );
        await _sentUnlessEdited(db.physicalCopies, c, (x) => x.id.equals(c.id),
            const PhysicalCopiesCompanion(needsPush: Value(false)));
        pushed++;
      } catch (e) {
        issues.add(
          SyncIssue(
            bookId: c.id,
            title: c.location ?? c.id,
            stage: 'push',
            message: e is ServerException ? e.message : '$e',
            error: e,
          ),
        );
      }
    }
    return (pushed: pushed, deletedRemotely: deletedRemotely);
  }

  /// Pushes local loan deletions (rare -- see `_pullLoans`'s doc comment),
  /// then dirty (`needsPush`) loans -- always after copies, so a loan's copy
  /// already exists server-side by the time it pushes.
  Future<({int pushed, int deletedRemotely})> _pushLoans(
    VellumServerClient client,
    List<SyncIssue> issues,
  ) async {
    final db = _db;

    var deletedRemotely = 0;
    for (final d in await (db.select(
      db.localDeletions,
    )..where((d) => d.kind.equals('loan'))).get()) {
      try {
        await client.deleteLoan(d.bookId);
      } on ServerException catch (e) {
        // Already gone or not permitted: drop the tombstone. Anything that can
        // pass (an expired session, a server in trouble) keeps it for later.
        if (_worthRetrying(e)) continue;
      }
      await (db.delete(
        db.localDeletions,
      )..where((t) => t.bookId.equals(d.bookId))).go();
      deletedRemotely++;
    }

    // Returns before lends. The server allows one open loan per copy, so
    // lend → return → lend to someone else pushes a conflict if the new loan
    // arrives before the old one is known to be closed. Sorting by
    // `returnedAt` puts every closure first, which is the order the events
    // actually happened in. (A refused push keeps `needsPush`, so this is
    // about not making noise rather than about correctness.)
    final dirty =
        await (db.select(db.loans)
              ..where((l) => l.needsPush.equals(true))
              ..orderBy([
                (l) => OrderingTerm(expression: l.returnedAt.isNull()),
              ]))
            .get();
    final keptHere = dirty.isEmpty ? const <String>{} : await _copiesKeptHere();
    var pushed = 0;
    for (final l in dirty) {
      if (keptHere.contains(l.copyId)) continue;
      try {
        await client.pushLoan(
          id: l.id,
          copyId: l.copyId,
          borrower: l.borrower,
          loanedAt: l.loanedAt,
          returnedAt: l.returnedAt,
          dueAt: l.dueAt,
          borrowerContact: l.borrowerContact,
          notes: l.notes,
          reminderSentAt: l.reminderSentAt,
          remind: l.remind,
          updatedAt: l.updatedAt,
        );
        await _sentUnlessEdited(db.loans, l, (x) => x.id.equals(l.id),
            const LoansCompanion(needsPush: Value(false)));
        pushed++;
      } catch (e) {
        issues.add(
          SyncIssue(
            bookId: l.id,
            title: l.borrower,
            stage: 'push',
            message: e is ServerException ? e.message : '$e',
            error: e,
          ),
        );
      }
    }
    return (pushed: pushed, deletedRemotely: deletedRemotely);
  }

  /// Two-way sync of the *optional* cross-device reading position (plan 5 #5).
  ///
  /// Deliberately its own pass, not part of [pull]/[push]: reading state is not
  /// part of the book upsert and must not become part of it by accident, and the
  /// whole channel only runs when the user has opted in — the caller checks the
  /// preference and simply doesn't call this otherwise. Call it *after*
  /// [sync]/[push] returns, never inside: the re-entrancy guard is shared.
  ///
  /// [deviceId] identifies this install; rows keyed by it are this device's own,
  /// so pushing can only ever overwrite our own row and pulling deliberately
  /// skips it. Returns how many positions were published and how many remote
  /// rows were cached.
  Future<({int published, int cached})> syncReadingProgress(
    VellumServerClient client, {
    required String deviceId,
    String? deviceLabel,
    String? cursor,
    void Function(String serverNow)? onCursor,
  }) async {
    if (_running) {
      throw StateError('a sync is already in progress');
    }
    _running = true;
    try {
      return await _syncReadingProgress(
        client,
        deviceId: deviceId,
        deviceLabel: deviceLabel,
        cursor: cursor,
        onCursor: onCursor,
      );
    } finally {
      _running = false;
    }
  }

  Future<({int published, int cached})> _syncReadingProgress(
    VellumServerClient client, {
    required String deviceId,
    String? deviceLabel,
    String? cursor,
    void Function(String serverNow)? onCursor,
  }) async {
    final db = _db;
    final positions = repository.readingPositions;
    final isFullPull = cursor == null || cursor.isEmpty;

    // Pull first, so a position this device is about to publish wins on screen.
    final listed = await client.listReadingPositions(cursor: cursor);
    // A full pull replaces the cache outright. A delta pull can't: the server
    // has no tombstones for this table (a device that un-publishes just stops
    // being listed), so dropping stale rows is what the periodic full pull —
    // after each login, like books — is for.
    if (isFullPull) {
      await db.delete(db.remoteReadingPositions).go();
    }
    await positions.cacheRemotePositions([
      for (final e in listed.entries)
        RemoteReadingPositionsCompanion.insert(
          bookId: e.bookId,
          deviceId: e.deviceId,
          deviceLabel: Value(e.deviceLabel),
          progress: Value(e.progress),
          page: Value(e.page),
          unit: Value(e.unit),
          scroll: Value(e.scroll),
          audioPosition: Value(e.audioPosition),
          audioDuration: Value(e.audioDuration),
          updatedAt: e.updatedAt ?? DateTime.now(),
        ),
    ], ownDeviceId: deviceId);
    final serverNow = listed.serverNow;
    if (serverNow != null && onCursor != null) onCursor(serverNow);

    // Push this device's dirty positions. Each book's unit comes from the file
    // it opens in, so a device reading the EPUB doesn't claim PDF pages.
    var published = 0;
    for (final book in await positions.booksNeedingProgressPush()) {
      final files = await (db.select(
        db.bookFiles,
      )..where((f) => f.bookId.equals(book.id))).get();
      final formats = [for (final f in files) f.format];
      // The listening position, with the audio's total as this device sums
      // it — the edition check another device's offer is made against.
      final audioMs = [
        for (final f in files)
          if (isAudioFormat(f.format)) f.durationMs ?? 0,
      ].fold<int>(0, (a, b) => a + b);
      final listened = book.listenPosition != null && audioMs > 0;
      final lastAt = [book.lastReadAt, book.lastListenedAt].nonNulls.fold<DateTime?>(
          null, (a, b) => a == null || b.isAfter(a) ? b : a);
      await client.pushReadingPosition(
        book.id,
        deviceId: deviceId,
        deviceLabel: deviceLabel,
        progress: book.readingProgress,
        page: book.lastReadPage,
        unit: readingUnitForFormats(formats),
        audioPosition: listened ? book.listenPosition : null,
        audioDuration: listened ? audioMs / 1000 : null,
        updatedAt: lastAt,
      );
      await positions.clearProgressDirty(book.id);
      published++;
    }
    return (published: published, cached: listed.entries.length);
  }

  /// Whether [client]'s server keeps a shelf's rules (server migration 0049).
  /// Memoized per base URL, like the other handshakes.
  Future<bool> _supportsSmartShelves(VellumServerClient client) async {
    if (_capsBaseUrl != client.baseUrl) {
      try {
        _caps = await client.capabilities();
        _capsBaseUrl = client.baseUrl;
      } on ServerException {
        _caps = null;
        _capsBaseUrl = client.baseUrl;
      } catch (_) {
        return false;
      }
    }
    return _caps?.hasFeature('smart_shelves') ?? false;
  }

  /// Whether [client]'s server takes audiobook parts (server migration
  /// 0043). Memoized per base URL, like the other handshakes.
  Future<bool> _supportsAudiobooks(VellumServerClient client) async {
    if (_capsBaseUrl != client.baseUrl) {
      try {
        _caps = await client.capabilities();
        _capsBaseUrl = client.baseUrl;
      } on ServerException {
        _caps = null;
        _capsBaseUrl = client.baseUrl;
      } catch (_) {
        return false;
      }
    }
    return _caps?.hasFeature('audiobooks') ?? false;
  }

  /// Whether [client]'s server stores listening sittings as such (server
  /// migration 0044). Memoized per base URL, like the other handshakes.
  Future<bool> _supportsListeningSessions(VellumServerClient client) async {
    if (_capsBaseUrl != client.baseUrl) {
      try {
        _caps = await client.capabilities();
        _capsBaseUrl = client.baseUrl;
      } on ServerException {
        _caps = null;
        _capsBaseUrl = client.baseUrl;
      } catch (_) {
        return false;
      }
    }
    return _caps?.hasFeature('listening_sessions') ?? false;
  }

  /// Whether [client]'s server can take writing on a page (server migration
  /// 0036). Memoized per base URL, like the other two handshakes.
  Future<bool> _supportsInk(VellumServerClient client) async {
    if (_capsBaseUrl != client.baseUrl) {
      try {
        _caps = await client.capabilities();
        _capsBaseUrl = client.baseUrl;
      } on ServerException {
        _caps = null;
        _capsBaseUrl = client.baseUrl;
      } catch (_) {
        return false;
      }
    }
    return _caps?.hasFeature('ink_annotations') ?? false;
  }

  /// Whether [client]'s server has the per-user reading-status channel
  /// (server migration 0034). Asked once per base URL, like [_supportsBatchPush]
  /// — and asked at all because the alternative is inferring it from a 404,
  /// which is also what a book the server does not have answers.
  Future<bool> _supportsBookStatus(VellumServerClient client) async {
    if (_capsBaseUrl != client.baseUrl) {
      try {
        _caps = await client.capabilities();
        _capsBaseUrl = client.baseUrl;
      } on ServerException {
        // The server answered, just not with capabilities — a real negative,
        // worth remembering.
        _caps = null;
        _capsBaseUrl = client.baseUrl;
      } catch (_) {
        // Offline, or an answer in a shape we don't understand. Not cached:
        // status simply waits for the next sync, with its flag still set.
        return false;
      }
    }
    return _caps?.hasFeature('book_status') ?? false;
  }

  /// Whether [client]'s server has the "Up next" list (server migration 0048).
  /// Asked for the reason [_supportsBookStatus] gives.
  Future<bool> _supportsUpNext(VellumServerClient client) async {
    // Fills the memo, or answers false when the server can't be asked.
    await _supportsBookStatus(client);
    return _capsBaseUrl == client.baseUrl &&
        (_caps?.hasFeature('up_next') ?? false);
  }

  /// Exchanges languages with a server that has them (migration 0050), once.
  ///
  /// An app from before languages dropped the ones it was sent, and a server
  /// from before them the ones it was given, and neither book changed since. So
  /// the first pull after both know them looks through the whole list. The
  /// books are not stamped where only this device learns something.
  ///
  /// [hadAll] is that list when the pull already fetched it. False when the
  /// server has no languages, or could not be asked: the next pull tries again.
  Future<bool> _meetLanguages(
    VellumServerClient client, {
    List<ServerBook>? hadAll,
  }) async {
    final List<ServerBook> all;
    try {
      if (hadAll == null) {
        // Fills the memo, or answers false when the server can't be asked.
        await _supportsBookStatus(client);
        if (_capsBaseUrl != client.baseUrl ||
            !(_caps?.hasFeature('book_language') ?? false)) {
          return false;
        }
      }
      all = hadAll ?? (await client.listBooks()).books;
    } catch (_) {
      return false;
    }
    if (!all.any((b) => b.knowsLanguages)) return false;

    final here = {
      for (final row in await (_db.select(_db.books)
            ..where((b) => b.syncExcluded.equals(false)))
          .get())
        row.id: row.language,
    };
    // The server reads an EPUB's language for itself, and sending it would only
    // fail for a book that is shared read-only.
    final withEpub = {
      for (final row in await (_db.select(_db.bookFiles)
            ..where((f) => f.format.equals('epub')))
          .get())
        row.bookId,
    };
    for (final b in all) {
      if (!here.containsKey(b.id)) continue;
      final mine = here[b.id];
      if (mine == null && b.language != null) {
        await (_db.update(_db.books)..where((x) => x.id.equals(b.id)))
            .write(BooksCompanion(language: Value(b.language)));
      } else if (mine != null &&
          b.language == null &&
          !withEpub.contains(b.id)) {
        await stampSyncClock(_db, SyncedRow.book, b.id);
      }
    }
    return true;
  }

  /// Whether [client]'s server advertises the batch push endpoint (plan 5 #7).
  /// Memoized per base URL, including the negative: a server old enough to
  /// predate the handshake answers 404, and re-paying that probe on every push
  /// is exactly the cost the memoization exists to avoid.
  ///
  /// A *transient* failure (offline mid-push) is deliberately not cached — it
  /// propagates, the caller falls back for this push only, and the next one
  /// probes again rather than staying downgraded for the session.
  Future<bool> _supportsBatchPush(VellumServerClient client) async {
    if (_capsBaseUrl != client.baseUrl) {
      try {
        _caps = await client.capabilities();
      } on ServerException {
        // The server answered, just not with capabilities — a real negative.
        _caps = null;
      }
      _capsBaseUrl = client.baseUrl;
    }
    return _caps?.hasFeature('batch_push') ?? false;
  }

  /// Pushes every book's *metadata* in chunks of [_batchPushChunk], returning
  /// the merged per-book outcome keyed by book id (plan 5 #7). Covers, files and
  /// the `needsPush` clear stay in the per-book loop in [_push] — only the
  /// round trip per book's metadata is what this removes.
  ///
  /// Throws if a chunk fails as a whole; the caller then falls back to per-book
  /// PUTs for *all* books, including any earlier chunk that did apply. That
  /// re-push is deliberate and cheap: the server's unchanged-data guard makes
  /// it a no-op, and the alternative (reporting the un-attempted books as
  /// failures) would leave them dirty over a single transient error.
  Future<Map<String, BatchPushResult>> _pushBooksMetadataBatch(
    VellumServerClient client,
    List<Book> books,
  ) async {
    final results = <String, BatchPushResult>{};
    for (var start = 0; start < books.length; start += _batchPushChunk) {
      final chunk = books.skip(start).take(_batchPushChunk);
      final items = <BookPushItem>[];
      for (final b in chunk) {
        final details = await repository.detailsFor(b.id);
        items.add(
          BookPushItem(
            id: b.id,
            title: b.title,
            series: await repository.seriesService.nameOf(b.id) ?? '',
            seriesIndex: b.seriesIndex,
            language: b.language,
            subtitle: b.subtitle,
            description: b.description,
            isbn: b.isbn,
            publisher: b.publisher,
            publishedYear: b.publishedYear,
            pageCount: b.pageCount,
            spineStyle: b.spineStyle,
            updatedAt: b.updatedAt,
            authors: details.authors,
            genres: details.genres,
          ),
        );
      }
      results.addAll(await client.pushBooksBatch(items));
    }
    return results;
  }

  /// Runs [action] over [items] with at most [_blobConcurrency] in flight at
  /// once, completing when all have finished. Each task owns its own error
  /// handling; a failure in one doesn't cancel the others.
  Future<void> _forEachBounded<T>(
    Iterable<T> items,
    Future<void> Function(T) action,
  ) async {
    final pool = Pool(_blobConcurrency);
    try {
      await Future.wait([
        for (final item in items) pool.withResource(() => action(item)),
      ]);
    } finally {
      await pool.close();
    }
  }
}

/// Every list a pull reads from the server, sent together (performance round
/// #6).
///
/// A pull asked for them one at a time — books, then each kind's deletions
/// and rows, then annotations, sittings, statuses, Up next, notes, the profile —
/// eighteen round trips back to back even when nothing had changed, which on a
/// phone's latency is seconds of waiting on nothing. None of them depends on
/// another's answer (they all take the previous cursor), so they now go out at
/// once, and the pull still *applies* them in foreign-key order: it awaits each
/// one where it used to send it. Read together, they are also one consistent
/// picture of the server rather than one smeared across a long blob download.
///
/// Each field is `late`: built — sent — the first time it is read, by
/// [sendAll] or by the code that uses it.
class _PullRequests {
  _PullRequests(this._client, this._cursor);

  final VellumServerClient _client;
  final String? _cursor;

  late final books = _sent(_client.listBooks(cursor: _cursor));
  late final bookDeletions = _deletions('book');
  late final shelves = _sent(_client.listShelves(cursor: _cursor));
  late final shelfDeletions = _deletions('shelf');
  late final copies = _sent(_client.listCopies(cursor: _cursor));
  late final copyDeletions = _deletions('copy');
  late final loans = _sent(_client.listLoans(cursor: _cursor));
  late final loanDeletions = _deletions('loan');
  late final copyPhotos = _sent(_client.listCopyPhotos(cursor: _cursor));
  late final copyPhotoDeletions = _deletions('copy_photo');
  late final annotations = _sent(_client.listAnnotations(cursor: _cursor));
  late final annotationDeletions = _sent(
    _client.listAnnotationDeletions(cursor: _cursor),
  );
  late final sessions = _sent(_client.listSessions(cursor: _cursor));
  late final statuses = _sent(_client.listBookStatuses(cursor: _cursor));
  late final upNext = _sent(_client.listUpNext(cursor: _cursor));
  late final notes = _sent(_client.listBookNotes(cursor: _cursor));
  late final profile = _sent(_client.fetchProfile());

  /// Sends every request a pull over [scope] will read — the same conditions
  /// `_pull` and its parts check before reading them, so nothing is fetched
  /// only to be thrown away.
  void sendAll(SyncScope scope, {required bool profile}) {
    final _ = <Future<Object?>>[
      books,
      if (scope.books) ...[
        bookDeletions,
        shelves,
        shelfDeletions,
        statuses,
        upNext,
      ],
      if (scope.copies) ...[copies, copyDeletions],
      if (scope.loans) ...[loans, loanDeletions],
      if (scope.copyPhotos) ...[copyPhotos, copyPhotoDeletions],
      if (scope.annotations) ...[annotations, annotationDeletions, notes],
      if (scope.sessions) sessions,
      if (profile) this.profile,
    ];
  }

  Future<List<String>> _deletions(String kind) =>
      _sent(_client.listDeletions(since: _cursor, kind: kind));

  /// A request whose failure is reported where it is awaited, not as an
  /// uncaught error the moment it fails — which, sent early, can be before
  /// anything is listening (or never, if an earlier step ends the pull).
  static Future<T> _sent<T>(Future<T> request) => request..ignore();
}
