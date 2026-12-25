@Tags(['e2e'])
library;

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/data/shelf_service.dart';
import 'package:vellum/data/smart_rules.dart';
import 'package:vellum/data/sync_clock.dart';
import 'package:vellum/server/server_client.dart';
import 'package:vellum/server/sync_service.dart';

/// End-to-end sync against a *real* running server, exercising the actual wire
/// format both sides speak — the one thing the fake-client unit tests can't
/// catch (mirrored bugs on both sides pass a fake-only suite). Skipped unless
/// `VELLUM_E2E_URL` points at a fresh Vellum server; `scripts/e2e_sync.sh`
/// launches one and sets it (see the `e2e` CI job).
void main() {
  final url = Platform.environment['VELLUM_E2E_URL'];
  final skip = url == null
      ? 'set VELLUM_E2E_URL to a running Vellum server (see scripts/e2e_sync.sh)'
      : false;

  // A fresh server accepts only the *first* registration (it becomes master),
  // so register once and share the authenticated client across cases. Guarded
  // so it's a no-op when the suite is skipped.
  late final VellumServerClient client;
  late final String token;
  setUpAll(() async {
    if (url == null) return;
    final email = 'e2e+${DateTime.now().microsecondsSinceEpoch}@lib.test';
    final auth = await VellumServerClient(baseUrl: url)
        .register(email: email, displayName: 'E2E', password: 'password1');
    token = auth.token;
    client = VellumServerClient(baseUrl: url, token: token);
  });

  test('push on one device, pull on another: metadata, author, file, delete', () async {
    final dirA = Directory.systemTemp.createTempSync('vellum_e2e_a');
    final dirB = Directory.systemTemp.createTempSync('vellum_e2e_b');
    addTearDown(() {
      dirA.deleteSync(recursive: true);
      dirB.deleteSync(recursive: true);
    });

    // Device A: a book with an author and an attached file.
    final repoA =
        await LibraryRepository.forTesting(VellumDatabase(NativeDatabase.memory()), dirA);
    final bookId =
        await repoA.createCustomBook(title: 'Dune', author: 'Frank Herbert');
    // A minimal EPUB (ZIP magic bytes) passes the server's magic-byte check
    // without needing a renderable PDF (which would trigger cover rendering).
    final epub = File('${dirA.path}/dune.epub')
      ..writeAsBytesSync([0x50, 0x4B, 0x03, 0x04, ...List.filled(64, 0)]);
    await repoA.attachFile(bookId, epub.path);
    final fileA = await (repoA.db.select(repoA.db.bookFiles)
          ..where((f) => f.bookId.equals(bookId)))
        .getSingle();

    final pushReport = await SyncService(repoA).push(client);
    expect(pushReport.issues, isEmpty, reason: 'push should not error');
    expect(pushReport.pushed, 1);

    // Device B: pull from the same server into a separate store.
    final repoB =
        await LibraryRepository.forTesting(VellumDatabase(NativeDatabase.memory()), dirB);
    final pullReport = await SyncService(repoB).pull(client);
    expect(pullReport.issues, isEmpty, reason: 'pull should not error');

    final bookB = await repoB.watchBook(bookId).first;
    expect(bookB?.title, 'Dune');
    final detailsB = await repoB.detailsFor(bookId);
    expect(detailsB.authors, contains('Frank Herbert'),
        reason: 'authors must cross the wire');
    final fileB = await (repoB.db.select(repoB.db.bookFiles)
          ..where((f) => f.bookId.equals(bookId)))
        .getSingle();
    expect(fileB.sha256, fileA.sha256, reason: 'file content round-trips by hash');
    expect(File('${dirB.path}/${fileB.path}').existsSync(), true,
        reason: 'the blob was actually downloaded');

    // Delete on A, propagate, and confirm B removes it (tombstone round-trip).
    final bookA = await repoA.watchBook(bookId).first as Book;
    await repoA.deleteBook(bookA);
    await SyncService(repoA).push(client);
    await SyncService(repoB).pull(client);
    expect(await repoB.watchBook(bookId).first, isNull,
        reason: 'a delete on A must reach B');
  }, skip: skip);

  // The one-tap sync() (pull-then-push) is what users and the launch hook run;
  // exercise the full loop through the real wire format, both directions.
  test('one-tap sync carries a book each way between two devices', () async {
    final dirA = Directory.systemTemp.createTempSync('vellum_e2e_sync_a');
    final dirB = Directory.systemTemp.createTempSync('vellum_e2e_sync_b');
    addTearDown(() {
      dirA.deleteSync(recursive: true);
      dirB.deleteSync(recursive: true);
    });

    final repoA = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirA);
    final repoB = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirB);

    // A creates a book and pushes it up via the combined sync.
    final idA =
        await repoA.createCustomBook(title: 'Foundation', author: 'Isaac Asimov');
    await SyncService(repoA).sync(client);

    // B syncs and sees A's book (the pull half of B's sync).
    await SyncService(repoB).sync(client);
    expect((await repoB.watchBook(idA).first)?.title, 'Foundation',
        reason: "B's sync pulls A's pushed book");

    // B creates its own book and syncs it up (the push half of B's sync).
    final idB = await repoB.createCustomBook(
        title: 'Snow Crash', author: 'Neal Stephenson');
    await SyncService(repoB).sync(client);

    // A syncs again and sees B's book — the full loop is closed.
    await SyncService(repoA).sync(client);
    expect((await repoA.watchBook(idB).first)?.title, 'Snow Crash',
        reason: "A's next sync pulls B's pushed book");
  }, skip: skip);

  // Status and rating on the per-user channel (server migrations 0034, 0038),
  // over the real wire — including the server's merge, which the fakes can
  // only imitate.
  test('status and rating follow the reader; a stale guess does not unfinish',
      () async {
    final dirA = Directory.systemTemp.createTempSync('vellum_e2e_status_a');
    final dirB = Directory.systemTemp.createTempSync('vellum_e2e_status_b');
    addTearDown(() {
      dirA.deleteSync(recursive: true);
      dirB.deleteSync(recursive: true);
    });
    final repoA = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirA);
    final repoB = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirB);

    final id = await repoA.createCustomBook(title: 'Middlemarch');
    await SyncService(repoA).sync(client);
    await SyncService(repoB).sync(client);
    expect((await repoB.watchBook(id).first)?.status, 'unread');

    // A finishes and rates it; B, offline since, still thinks it is unread.
    await repoA.readingStatus.setStatus(id, ReadingStatus.finished);
    await repoA.readingStatus.setRating(id, 4);
    final pushA = await SyncService(repoA).push(client);
    expect(pushA.issues, isEmpty);
    final bookA = await repoA.watchBook(id).first;
    expect(bookA?.needsPush, isFalse,
        reason: 'neither the status nor the rating touched the book row');

    // B opens it — the automatic "reading", with a newer clock — and pushes
    // before it has pulled. The server's merge answers with the finish.
    await Future<void>.delayed(const Duration(seconds: 1));
    await repoB.readingStatus.noteOpened(id);
    final pushB = await SyncService(repoB).push(client);
    expect(pushB.issues, isEmpty);
    var bookB = await repoB.watchBook(id).first;
    expect(bookB?.status, 'finished', reason: 'a guess yields to a choice');
    expect(bookB?.rating, 4);
    expect(bookB?.readCount, 1);
    expect(bookB?.statusNeedsPush, isFalse);

    // And A, pulling, still has it finished.
    await SyncService(repoA).pull(client);
    expect((await repoA.watchBook(id).first)?.status, 'finished');

    // B rates it differently later; A follows.
    await Future<void>.delayed(const Duration(seconds: 1));
    await repoB.readingStatus.setRating(id, 2);
    await SyncService(repoB).sync(client);
    await SyncService(repoA).sync(client);
    expect((await repoA.watchBook(id).first)?.rating, 2);
    bookB = await repoB.watchBook(id).first;
    expect(bookB?.rating, 2);

    // A third device, stale since before any of this, rates it: the rating
    // lands, and its stale "unread" does not.
    final dirC = Directory.systemTemp.createTempSync('vellum_e2e_status_c');
    addTearDown(() => dirC.deleteSync(recursive: true));
    final repoC = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirC);
    await SyncService(repoC).pull(client);
    await (repoC.db.update(repoC.db.books)..where((b) => b.id.equals(id)))
        .write(const BooksCompanion(
      status: Value('unread'),
      statusUpdatedAt: Value(null),
      rating: Value(null),
      ratingUpdatedAt: Value(null),
      readCount: Value(0),
    ));
    await Future<void>.delayed(const Duration(seconds: 1));
    await repoC.readingStatus.setRating(id, 5);
    expect((await SyncService(repoC).push(client)).issues, isEmpty);
    await SyncService(repoA).pull(client);
    final finalA = await repoA.watchBook(id).first;
    expect(finalA?.rating, 5);
    expect(finalA?.status, 'finished',
        reason: 'rating a book on a stale device does not unfinish it');
  }, skip: skip);

  test('Up next: two devices reorder, one removes a book',
      () async {
    final dirs = [
      for (final n in ['a', 'b'])
        Directory.systemTemp.createTempSync('vellum_e2e_up_next_$n'),
    ];
    addTearDown(() {
      for (final d in dirs) {
        d.deleteSync(recursive: true);
      }
    });
    final repoA = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirs[0]);
    final repoB = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirs[1]);
    Future<void> sync(LibraryRepository repo) async =>
        expect((await SyncService(repo).sync(client)).issues, isEmpty);
    Future<List<String>> titles(LibraryRepository repo) async =>
        [for (final b in await repo.upNext.books()) b.title];

    final ids = {
      for (final t in ['One', 'Two', 'Three', 'Four'])
        t: await repoA.createCustomBook(title: t),
    };
    await repoA.upNext.add(ids.values);
    await sync(repoA);
    await sync(repoB);
    expect(await titles(repoB), ['One', 'Two', 'Three', 'Four']);

    // Offline on both sides, on different books.
    await repoA.upNext.move(ids['Four']!, after: null);
    await repoB.upNext.move(ids['One']!, after: ids['Two']);
    await repoB.upNext.remove([ids['Three']!]);
    await sync(repoA);
    await sync(repoB);
    await sync(repoA);
    expect(await titles(repoA), ['Four', 'Two', 'One']);
    expect(await titles(repoB), ['Four', 'Two', 'One']);
  }, skip: skip);

  // Plan 5 #4: shelves sync too now, over the real wire, with their explicit
  // order preserved — the failure mode a set-replace could hide (books
  // present but scrambled) looks fine until compared against the sender's
  // intended order.
  test('shelf sync carries explicit book order between two devices', () async {
    final dirA = Directory.systemTemp.createTempSync('vellum_e2e_shelf_a');
    final dirB = Directory.systemTemp.createTempSync('vellum_e2e_shelf_b');
    addTearDown(() {
      dirA.deleteSync(recursive: true);
      dirB.deleteSync(recursive: true);
    });

    final repoA = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirA);
    final repoB = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirB);

    // A creates three books and a shelf in a deliberate (non-alphabetical,
    // non-insertion) order, then syncs.
    final c = await repoA.createCustomBook(title: 'Charlie');
    final aId = await repoA.createCustomBook(title: 'Alpha');
    final b = await repoA.createCustomBook(title: 'Bravo');
    final shelfId = await repoA.createShelf('Reading order');
    await repoA.addToShelf(c, shelfId);
    await repoA.addToShelf(aId, shelfId);
    await repoA.addToShelf(b, shelfId);
    await SyncService(repoA).sync(client);

    // B syncs and sees the shelf with the same order, once it has the books
    // to hold (both halves of one sync round — see SyncService._pullShelves).
    await SyncService(repoB).sync(client);
    final onShelfB = await repoB.watchBooksOnShelf(shelfId).first;
    expect([for (final book in onShelfB) book.id], [c, aId, b]);

    // B reorders and pushes; A pulls the new order back. The server's
    // updated_at is second-resolution and LWW treats a tie as "local wins"
    // (same convention as books), so without this gap B's reorder could land
    // in the same second as A's original push and get skipped as "not
    // strictly newer" — a real e2e timing edge, not a design flaw.
    //
    // Two seconds rather than one: an edit is stamped at *most* a second past
    // the wall clock (`sync_clock.dart` — the row has to end up newer than the
    // one it edits even when both happen inside one second), so A's shelf can
    // be a second ahead of real time when B starts. The residual window is the
    // known cost of the app and the server keeping separate clocks; the fix
    // for it is for a push to adopt the stamp the server assigns.
    await Future<void>.delayed(const Duration(seconds: 2));
    await repoB.removeFromShelf(c, shelfId);
    await repoB.addToShelf(c, shelfId);
    await SyncService(repoB).sync(client);
    await SyncService(repoA).sync(client);
    final onShelfA = await repoA.watchBooksOnShelf(shelfId).first;
    expect([for (final book in onShelfA) book.id], [aId, b, c],
        reason: "A's pull adopts B's reordered shelf");
  }, skip: skip);

  test('a language crosses, and an app without them does not erase it',
      () async {
    final dirA = Directory.systemTemp.createTempSync('vellum_e2e_lang_a');
    final dirB = Directory.systemTemp.createTempSync('vellum_e2e_lang_b');
    addTearDown(() {
      dirA.deleteSync(recursive: true);
      dirB.deleteSync(recursive: true);
    });
    final repoA = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirA);
    final repoB = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirB);
    final id = await repoA.createCustomBook(title: 'Maitreyi', language: 'ro');
    expect((await SyncService(repoA).sync(client)).issues, isEmpty);
    expect((await SyncService(repoB).sync(client)).issues, isEmpty);
    Future<Book> on(LibraryRepository repo) async =>
        (await repo.watchBook(id).first)!;
    expect((await on(repoB)).language, 'ro');

    // What an app from before languages sends for an edit.
    await Future<void>.delayed(const Duration(seconds: 2));
    final now = DateTime.now().toUtc().toIso8601String();
    final res = await http.put(
      Uri.parse('$url/api/books/$id'),
      headers: {
        'authorization': 'Bearer $token',
        'content-type': 'application/json',
      },
      body: '{"title":"Maitreyi 2","updated_at":'
          '"${now.substring(0, 10)} ${now.substring(11, 19)}"}',
    );
    expect(res.statusCode, 200);
    await SyncService(repoB).sync(client);
    expect((await on(repoB)).title, 'Maitreyi 2');
    expect((await on(repoB)).language, 'ro');

    // Taken away on purpose.
    await Future<void>.delayed(const Duration(seconds: 2));
    await repoB.updateBookDetails(id,
        title: 'Maitreyi 2', language: const Value(''));
    await SyncService(repoB).sync(client);
    await SyncService(repoA).sync(client);
    expect((await on(repoA)).language, '');
  }, skip: skip);

  test('a smart shelf fills itself on the other device', () async {
    final dirA = Directory.systemTemp.createTempSync('vellum_e2e_smart_a');
    final dirB = Directory.systemTemp.createTempSync('vellum_e2e_smart_b');
    addTearDown(() {
      dirA.deleteSync(recursive: true);
      dirB.deleteSync(recursive: true);
    });
    final repoA = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirA);
    final repoB = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirB);

    await repoA.createCustomBook(title: 'Smart one');
    await repoA.createCustomBook(title: 'Another');
    const rules = SmartRules(rules: [
      SmartRule.text(RuleKind.title, 'smart'),
    ]);
    final id = await repoA.createShelf('Smart', rules: rules);
    expect((await SyncService(repoA).sync(client)).issues, isEmpty);

    expect((await SyncService(repoB).sync(client)).issues, isEmpty);
    Future<Shelf> on(LibraryRepository repo) =>
        (repo.db.select(repo.db.shelves)..where((s) => s.id.equals(id)))
            .getSingle();
    final there = await on(repoB);
    expect(there.rules, rules.encode());
    expect(there.isPersonal, isTrue);
    final view =
        await repoB.queries.watchLibrary(rules: there.smartRules).first;
    expect([for (final e in view.entries) e.book.title], ['Smart one']);

    // An app that has never heard of rules renames the shelf and shares it with
    // a book on it. The rules survive, and the shelf stays its owner's.
    await Future<void>.delayed(const Duration(seconds: 2));
    final res = await http.put(
      Uri.parse('$url/api/shelves/$id'),
      headers: {
        'authorization': 'Bearer $token',
        'content-type': 'application/json',
      },
      body: '{"name":"Renamed","book_ids":["${view.entries.single.book.id}"]}',
    );
    expect(res.statusCode, 200);
    await SyncService(repoB).sync(client);
    expect((await on(repoB)).name, 'Renamed');
    expect((await on(repoB)).rules, rules.encode());
    expect((await on(repoB)).isPersonal, isTrue);
    expect(await repoB.watchBooksOnShelf(id).first, isEmpty);
  }, skip: skip);

  // Plan 5 #4, second of three: physical copies sync too now, over the real
  // wire, with no owner of their own (access derives from the book).
  test('physical copy sync carries a copy between two devices', () async {
    final dirA = Directory.systemTemp.createTempSync('vellum_e2e_copy_a');
    final dirB = Directory.systemTemp.createTempSync('vellum_e2e_copy_b');
    addTearDown(() {
      dirA.deleteSync(recursive: true);
      dirB.deleteSync(recursive: true);
    });

    final repoA = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirA);
    final repoB = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirB);

    final bookId = await repoA.createCustomBook(title: 'Dune');
    final copyId =
        await repoA.addPhysicalCopy(bookId, location: 'Living room');
    await SyncService(repoA).sync(client);

    // B syncs and sees the copy, once it has the book to hold (both halves
    // of one sync round — see SyncService._pullCopies).
    await SyncService(repoB).sync(client);
    final copyB = await repoB.watchCopiesOf(bookId).first;
    expect(copyB, hasLength(1));
    expect(copyB.single.location, 'Living room');

    // Deleting on A propagates to B, including its (empty) loan history and
    // any dependent rows PhysicalService.deletePhysicalCopy must clear.
    await repoA.deletePhysicalCopy(copyId);
    await SyncService(repoA).sync(client);
    await SyncService(repoB).sync(client);
    expect(await repoB.watchCopiesOf(bookId).first, isEmpty,
        reason: 'a delete on A must reach B');
  }, skip: skip);

  // Plan 5 #4, third and last of the trio: loan history syncs too now, over
  // the real wire, with no owner of its own (access derives from the copy's
  // book, same as the copy itself).
  test('loan sync carries a lend then a return between two devices', () async {
    final dirA = Directory.systemTemp.createTempSync('vellum_e2e_loan_a');
    final dirB = Directory.systemTemp.createTempSync('vellum_e2e_loan_b');
    addTearDown(() {
      dirA.deleteSync(recursive: true);
      dirB.deleteSync(recursive: true);
    });

    final repoA = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirA);
    final repoB = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirB);

    final bookId = await repoA.createCustomBook(title: 'Dune');
    final copyId = await repoA.addPhysicalCopy(bookId);
    await repoA.lendCopy(copyId, 'Alice');
    await SyncService(repoA).sync(client);

    // B syncs and sees the loan, once it has the copy to hold (both halves
    // of one sync round — see SyncService._pullLoans).
    await SyncService(repoB).sync(client);
    final loansB = await repoB.watchLoansOf(copyId).first;
    expect(loansB, hasLength(1));
    expect(loansB.single.borrower, 'Alice');
    expect(loansB.single.returnedAt, isNull);

    // A returns it; B's next sync sees the return (returnLoan must dirty the
    // row for this to reach the server at all — see PhysicalService). The
    // gap avoids the same second-resolution LWW tie the shelf-reorder e2e
    // test hits: without it, A's return can land in the same wall-clock
    // second as A's original lend-push and get skipped as "not strictly
    // newer" — a real e2e timing edge, not a design flaw.
    await Future<void>.delayed(const Duration(seconds: 1));
    await repoA.returnLoan(loansB.single.id);
    await SyncService(repoA).sync(client);
    await SyncService(repoB).sync(client);
    final returnedB = await repoB.watchLoansOf(copyId).first;
    expect(returnedB.single.returnedAt, isNotNull,
        reason: "A's return must reach B");
  }, skip: skip);

  // Performance round #4, over the real wire: a cover crosses once, and an
  // edit to the book alone moves no cover bytes in either direction.
  test('a cover crosses once; a title edit sends no cover either way',
      () async {
    final dirA = Directory.systemTemp.createTempSync('vellum_e2e_cover_a');
    final dirB = Directory.systemTemp.createTempSync('vellum_e2e_cover_b');
    addTearDown(() {
      dirA.deleteSync(recursive: true);
      dirB.deleteSync(recursive: true);
    });
    final repoA = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirA);
    final repoB = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dirB);
    final wireA = _CoverTraffic();
    final wireB = _CoverTraffic();
    final clientA = VellumServerClient(baseUrl: url!, token: token, httpClient: wireA);
    final clientB = VellumServerClient(baseUrl: url, token: token, httpClient: wireB);

    final id = await repoA.createCustomBook(title: 'Dune', author: 'Frank Herbert');
    await repoA.setCoverBytes(id, img.encodePng(
        img.Image(width: 20, height: 30)..clear(img.ColorRgb8(200, 100, 0))));
    await SyncService(repoA).sync(clientA);
    expect(wireA.uploads, 1, reason: 'the server had no cover');

    await SyncService(repoB).sync(clientB);
    expect(wireB.downloads, 1, reason: 'B had no cover');

    // B fixes the title. The cover it pushes along with it is the server's own.
    // Two seconds on: the sync clock counts whole seconds, and an edit inside
    // the same second as A's would lose last-write-wins to it.
    await Future<void>.delayed(const Duration(seconds: 2));
    await (repoB.db.update(repoB.db.books)..where((b) => b.id.equals(id)))
        .write(const BooksCompanion(title: Value('Dune (1965)')));
    await stampSyncClock(repoB.db, SyncedRow.book, id); // what an edit does
    await SyncService(repoB).sync(clientB);
    expect(wireB.uploads, 0, reason: 'B holds exactly the bytes the server has');

    await SyncService(repoA).sync(clientA);
    expect((await repoA.watchBook(id).first)?.title, 'Dune (1965)');
    expect(wireA.downloads, 0,
        reason: "A revalidates its own upload (304) rather than fetching it");
    expect(wireA.notModified, greaterThan(0));
  }, skip: skip);
}

/// Counts what crosses the wire for covers: uploads, full downloads, and 304
/// revalidations.
class _CoverTraffic extends http.BaseClient {
  final _inner = http.Client();
  var uploads = 0;
  var downloads = 0;
  var notModified = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _inner.send(request);
    if (request.url.path.endsWith('/cover')) {
      if (request.method == 'PUT') uploads++;
      if (request.method == 'GET' && response.statusCode == 200) downloads++;
      if (request.method == 'GET' && response.statusCode == 304) notModified++;
    }
    return response;
  }
}
