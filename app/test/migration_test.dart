import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart' as verify;
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages — transitive via drift, test-only fixture
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:vellum/data/database.dart';
import 'package:vellum/data/search_index.dart';
import 'package:vellum/stats/session_recorder.dart';

import 'generated/drift_schema_versions/schema.dart' as versions;

/// An on-disk database that never waits for the disk.
///
/// These tests need a real file (they close and reopen it to re-run a
/// migration), but not a durable one. With SQLite's default every statement of
/// a migration is an fsync, and when the machine is busy with other suites each
/// one can take seconds: the three heaviest tests here measured 30-40 s, over
/// the 30 s limit, only under load. The directory is deleted at the end of each
/// test, so nothing is lost by not syncing.
VellumDatabase _open(File file) => VellumDatabase(NativeDatabase(
      file,
      setup: (raw) => raw
        ..execute('PRAGMA synchronous = OFF')
        ..execute('PRAGMA journal_mode = MEMORY'),
    ));

/// Recreates the corrupted state seen in the wild: a database whose
/// `user_version` is stuck at 3 while the v4/v5 objects (the physical tables,
/// and `book_placements.format`) already exist — the result of a previously
/// aborted migration. Opening it must NOT throw and must finish the upgrade.
void main() {
  test('upgrade recovers a database stuck at v3 with v4/v5 objects present', () async {
    final dir = Directory.systemTemp.createTempSync('vellum_migration_test');
    final file = File('${dir.path}/vellum.sqlite');

    // Build the stuck-at-3 schema by hand with a raw sqlite connection.
    final db = raw.sqlite3.open(file.path)..execute('PRAGMA synchronous = OFF');
    db.execute('''
      CREATE TABLE books (
        id TEXT NOT NULL PRIMARY KEY, title TEXT NOT NULL, subtitle TEXT,
        description TEXT, isbn TEXT, publisher TEXT, published_year INTEGER,
        page_count INTEGER, cover_path TEXT, spine_style TEXT,
        reading_progress REAL, last_read_page INTEGER, last_read_at INTEGER,
        reader_notes TEXT, source_metadata TEXT,
        created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
      CREATE TABLE physical_environments (
        id TEXT NOT NULL PRIMARY KEY, name TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL);
      CREATE TABLE physical_shelves (
        id TEXT NOT NULL PRIMARY KEY, environment_id TEXT NOT NULL,
        x1 REAL NOT NULL, y1 REAL NOT NULL, x2 REAL NOT NULL, y2 REAL NOT NULL,
        label TEXT, created_at INTEGER NOT NULL);
      CREATE TABLE book_placements (
        id TEXT NOT NULL PRIMARY KEY, environment_id TEXT NOT NULL,
        copy_id TEXT NOT NULL, x REAL NOT NULL, y REAL NOT NULL,
        rotation INTEGER NOT NULL DEFAULT 0, width_override REAL,
        height_override REAL, format TEXT, created_at INTEGER NOT NULL);
    ''');
    // A real book that must survive the upgrade.
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    db.execute(
      "INSERT INTO books (id, title, created_at, updated_at) VALUES ('b1', 'Dune', $now, $now)",
    );
    db.execute('PRAGMA user_version = 3');
    db.close();

    // Open through drift — this triggers onUpgrade(3 -> 7).
    final vellum = _open(file);
    // Forcing a query runs the migration; it must not throw "already exists".
    final books = await vellum.select(vellum.books).get();
    expect(books.map((b) => b.title), ['Dune'], reason: 'existing data preserved');

    // The v6 table now exists and is usable...
    await vellum
        .into(vellum.localDeletions)
        .insert(LocalDeletionsCompanion.insert(bookId: 'b1'));
    expect((await vellum.select(vellum.localDeletions).get()).length, 1);

    await vellum.close();
    dir.deleteSync(recursive: true);
  });

  test('v8 merges genres that differ only by case into one canonical row',
      () async {
    final dir = Directory.systemTemp.createTempSync('vellum_genre_merge_test');
    final file = File('${dir.path}/vellum.sqlite');

    // Seed two genres that differ only by case, both tagging the same book —
    // raw inserts bypass the write-path canonicalization so we recreate the
    // pre-v8 state exactly.
    final setup = _open(file);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await setup.customStatement(
      "INSERT INTO books (id, title, created_at, updated_at) "
      "VALUES ('b1', 'Dune', $now, $now)",
    );
    await setup.customStatement(
      "INSERT INTO genres (id, name) VALUES ('g1', 'computer security')",
    );
    await setup.customStatement(
      "INSERT INTO genres (id, name) VALUES ('g2', 'Computer Security')",
    );
    await setup.customStatement(
      "INSERT INTO book_genres (book_id, genre_id) VALUES ('b1', 'g1')",
    );
    await setup.customStatement(
      "INSERT INTO book_genres (book_id, genre_id) VALUES ('b1', 'g2')",
    );
    // Rewind user_version so opening again re-runs the v8 data migration.
    await setup.customStatement('PRAGMA user_version = 7');
    await setup.close();

    final vellum = _open(file);
    final genres =
        await vellum.customSelect('SELECT name FROM genres').get();
    expect(
      genres.map((r) => r.read<String>('name')),
      ['Computer Security'],
      reason: 'the two case variants collapse into one canonical genre',
    );
    final links = await vellum.customSelect(
      'SELECT genre_id FROM book_genres WHERE book_id = ?',
      variables: [Variable.withString('b1')],
    ).get();
    expect(links.length, 1, reason: 'the book keeps the genre exactly once');

    await vellum.close();
    dir.deleteSync(recursive: true);
  });

  test('v9 creates book_search and backfills existing books', () async {
    final dir = Directory.systemTemp.createTempSync('vellum_fts_migration_test');
    final file = File('${dir.path}/vellum.sqlite');

    // A book with an author and a genre, written the normal way (so
    // book_search is populated by the triggers as a side effect) — then
    // simulate "this database predates the search index" by dropping it and
    // rewinding user_version, so the next open must recreate it from scratch
    // via the backfill, not the triggers.
    final setup = _open(file);
    await setup.into(setup.books).insert(
        BooksCompanion.insert(id: 'b1', title: 'Dune', subtitle: const Value('A Novel')));
    await setup
        .into(setup.authors)
        .insert(AuthorsCompanion.insert(id: 'a1', name: 'Frank Herbert'));
    await setup.into(setup.bookAuthors).insert(
        BookAuthorsCompanion.insert(bookId: 'b1', authorId: 'a1'));
    await setup
        .into(setup.genres)
        .insert(GenresCompanion.insert(id: 'g1', name: 'Science Fiction'));
    await setup.into(setup.bookGenres).insert(
        BookGenresCompanion.insert(bookId: 'b1', genreId: 'g1'));

    await setup.customStatement('DROP TABLE book_search');
    for (final name in bookSearchTriggers.keys) {
      await setup.customStatement('DROP TRIGGER $name');
    }
    await setup.customStatement('PRAGMA user_version = 8');
    await setup.close();

    final vellum = _open(file);
    final byTitle = await vellum
        .customSelect(
          'SELECT book_id FROM book_search WHERE book_search MATCH ?',
          variables: [Variable.withString('"dune"*')],
        )
        .get();
    expect(byTitle.map((r) => r.read<String>('book_id')), ['b1']);

    final byAuthor = await vellum
        .customSelect(
          'SELECT book_id FROM book_search WHERE book_search MATCH ?',
          variables: [Variable.withString('"herbert"*')],
        )
        .get();
    expect(byAuthor.map((r) => r.read<String>('book_id')), ['b1'],
        reason: 'backfill computed the authors column, not just title');

    final byGenre = await vellum
        .customSelect(
          'SELECT book_id FROM book_search WHERE book_search MATCH ?',
          variables: [Variable.withString('genres:"science"*')],
        )
        .get();
    expect(byGenre.map((r) => r.read<String>('book_id')), ['b1'],
        reason: 'backfill computed the genres column too');

    await vellum.close();
    dir.deleteSync(recursive: true);
  });

  // Snapshots in test/drift_schemas/ (one per schemaVersion ever shipped,
  // dumped with `dart run drift_dev schema dump` from the historical commit
  // that introduced each version) plus the generated verifier in
  // test/generated/drift_schema_versions/ (`dart run drift_dev schema
  // generate`) let every one of them be replayed here, not just the ones a
  // handwritten fixture happens to cover. This is what an early user who
  // hasn't opened the app since v1 actually does on upgrade: the case above
  // (v3-stuck-with-v4-objects) is a *recovery* from a corrupted intermediate
  // state that no clean schemaAt(N) snapshot can reproduce, so it stays as
  // its own test rather than folding into this group.
  //
  // To add a version: bump schemaVersion, write the migration, then run
  //   dart run drift_dev schema dump lib/data/database.dart test/drift_schemas
  //   dart run drift_dev schema generate test/drift_schemas \
  //     test/generated/drift_schema_versions
  //
  // Do NOT pass --data-classes / --companions. The verifier only ever asks a
  // snapshot to *create* its tables and then diffs `sqlite_schema`; it never
  // calls `map()`, so those flags add a data class and a companion per table
  // per version — 84k lines of dead code across 20 snapshots — and regenerate
  // every existing file in the process, burying the one real change. This
  // comment said otherwise until 2026-07-27, and the churn duly happened.
  // A schema replay proves the DDL applies. It says nothing about a *backfill*,
  // because every snapshot database starts empty — and the v34 backfill is the
  // whole point of that step: it is what carries an existing reader's finished
  // and wishlisted books to their other device the first time they sync.
  test('upgrading a library that already has statuses queues them to publish',
      () async {
    final verifier = verify.SchemaVerifier(versions.GeneratedHelper());
    final schema = await verifier.schemaAt(33);
    addTearDown(schema.close);
    // Written straight into the v33 database: it has no `status_needs_push`
    // column yet, which is the situation being tested.
    final finishedAt = DateTime.utc(2026, 8, 1, 12).millisecondsSinceEpoch ~/ 1000;
    schema.rawDatabase.execute(
      "INSERT INTO books (id, title, status, finished_at, created_at, "
      "updated_at, needs_push, reader_notes_needs_push, needs_progress_push) "
      "VALUES ('read', 'Dune', 'finished', $finishedAt, 0, 0, 0, 0, 0)",
    );
    schema.rawDatabase.execute(
      "INSERT INTO books (id, title, status, created_at, updated_at, "
      "needs_push, reader_notes_needs_push, needs_progress_push) "
      "VALUES ('untouched', 'Piranesi', 'unread', 0, 0, 0, 0, 0)",
    );

    final db = VellumDatabase(schema.newConnection());
    addTearDown(db.close);
    // Forcing a query runs the real onUpgrade, 33 -> 34.
    final read = await (db.select(db.books)..where((b) => b.id.equals('read')))
        .getSingle();

    expect(read.status, 'finished', reason: 'the row itself survives');
    expect(read.statusNeedsPush, isTrue,
        reason: 'a book already finished has something to tell the other '
            'device, and nothing else will ever mark it');
    expect(read.statusUpdatedAt, isNotNull);
    expect(read.statusUpdatedAt!.year, 2026,
        reason: 'dated from what the row already knew, not from the epoch');

    final untouched = await (db.select(db.books)
          ..where((b) => b.id.equals('untouched')))
        .getSingle();
    expect(untouched.statusNeedsPush, isFalse,
        reason: 'a library of unread books has nothing to announce, and one '
            'request per book to say so is not nothing');
    expect(untouched.statusUpdatedAt, isNull);
  });

  // The v39 backfill, for the same reason as the v34 one above: a rating never
  // set a flag before, so nothing but this step would ever publish the ratings
  // an existing reader already has.
  test('upgrading a library with ratings queues them to publish', () async {
    final verifier = verify.SchemaVerifier(versions.GeneratedHelper());
    final schema = await verifier.schemaAt(38);
    addTearDown(schema.close);
    final sentAt =
        DateTime.utc(2026, 8, 1, 12).millisecondsSinceEpoch ~/ 1000;
    // Rated, and its status already published: the flag is clear.
    schema.rawDatabase.execute(
      "INSERT INTO books (id, title, status, rating, status_updated_at, "
      "status_needs_push, created_at, updated_at, needs_push, "
      "reader_notes_needs_push, needs_progress_push) "
      "VALUES ('rated', 'Dune', 'finished', 4, $sentAt, 0, 0, 0, 0, 0, 0)",
    );
    // Rated, never touched otherwise: no status clock at all.
    schema.rawDatabase.execute(
      "INSERT INTO books (id, title, status, rating, created_at, updated_at, "
      "needs_push, reader_notes_needs_push, needs_progress_push) "
      "VALUES ('rated-unread', 'Piranesi', 'unread', 5, 0, 0, 0, 0, 0)",
    );
    schema.rawDatabase.execute(
      "INSERT INTO books (id, title, status, created_at, updated_at, "
      "needs_push, reader_notes_needs_push, needs_progress_push) "
      "VALUES ('unrated', 'Emma', 'unread', 0, 0, 0, 0, 0)",
    );

    final db = VellumDatabase(schema.newConnection());
    addTearDown(db.close);
    Future<Book> book(String id) =>
        (db.select(db.books)..where((b) => b.id.equals(id))).getSingle();

    final rated = await book('rated');
    expect(rated.statusNeedsPush, isTrue);
    expect(rated.rating, 4);
    expect(rated.statusInferred, isFalse);
    expect(rated.statusUpdatedAt!.toUtc(), DateTime.utc(2026, 8, 1, 12),
        reason: 'the status clock is untouched, so this is not mistaken for '
            'a newer status than one made elsewhere since');
    expect(rated.ratingUpdatedAt!.toUtc(), DateTime.utc(2026, 8, 1, 12),
        reason: 'the rating is dated from what the row already knew');

    final unread = await book('rated-unread');
    expect(unread.statusNeedsPush, isTrue);
    expect(unread.ratingUpdatedAt, isNotNull);
    expect(unread.statusUpdatedAt, isNull,
        reason: 'its status was never changed, and still says so');

    final unrated = await book('unrated');
    expect(unrated.statusNeedsPush, isFalse,
        reason: 'nothing to say, so nothing is sent');
    expect(unrated.ratingUpdatedAt, isNull);
  });

  test('upgrading leaves the language of every book unsaid', () async {
    final verifier = verify.SchemaVerifier(versions.GeneratedHelper());
    final schema = await verifier.schemaAt(46);
    addTearDown(schema.close);
    schema.rawDatabase.execute(
      "INSERT INTO books (id, title, created_at, updated_at, needs_push, "
      "reader_notes_needs_push, needs_progress_push) "
      "VALUES ('b', 'Maitreyi', 0, 0, 0, 0, 0)",
    );
    final db = VellumDatabase(schema.newConnection());
    addTearDown(db.close);
    final book = await db.select(db.books).getSingle();
    expect(book.title, 'Maitreyi');
    expect(book.language, isNull,
        reason: 'null, not empty: it may still be filled in');
    expect(book.needsPush, isFalse);
  });

  test('upgrading keeps every shelf one filled by hand', () async {
    final verifier = verify.SchemaVerifier(versions.GeneratedHelper());
    final schema = await verifier.schemaAt(43);
    addTearDown(schema.close);
    schema.rawDatabase.execute(
        "INSERT INTO shelves (id, name) VALUES ('s', 'Favourites')");
    final db = VellumDatabase(schema.newConnection());
    addTearDown(db.close);
    final shelf = await db.select(db.shelves).getSingle();
    expect(shelf.name, 'Favourites');
    expect(shelf.rules, isNull);
    expect(shelf.isPersonal, isFalse);
  });

  // v40 adds audio columns to a table that already has rows: an existing PDF
  // must come out as an ordinary present file with no audio fields.
  test('upgrading a library with files keeps them present and text', () async {
    final verifier = verify.SchemaVerifier(versions.GeneratedHelper());
    final schema = await verifier.schemaAt(39);
    addTearDown(schema.close);
    schema.rawDatabase.execute(
      "INSERT INTO books (id, title, status, created_at, updated_at, "
      "needs_push, reader_notes_needs_push, needs_progress_push) "
      "VALUES ('b', 'Dune', 'unread', 0, 0, 0, 0, 0)",
    );
    schema.rawDatabase.execute(
      "INSERT INTO book_files (id, book_id, format, path, size_bytes, sha256, "
      "added_at) VALUES ('f', 'b', 'pdf', 'files/f.pdf', 10, 'abc', 0)",
    );

    final db = VellumDatabase(schema.newConnection());
    addTearDown(db.close);
    final file = await db.select(db.bookFiles).getSingle();
    expect(file.present, isTrue);
    expect(file.durationMs, isNull);
    expect(file.track, isNull);
    final book = await db.select(db.books).getSingle();
    expect(book.listenPosition, isNull);
    expect(await db.select(db.audioChapters).get(), isEmpty);
  });

  // v41 adds `kind` to a table full of reading sittings: every one of them has
  // to come out as 'read', or its minutes would drop out of every figure.
  test('upgrading keeps existing sittings as reading', () async {
    final verifier = verify.SchemaVerifier(versions.GeneratedHelper());
    final schema = await verifier.schemaAt(40);
    addTearDown(schema.close);
    schema.rawDatabase.execute(
      "INSERT INTO books (id, title, status, created_at, updated_at, "
      "needs_push, reader_notes_needs_push, needs_progress_push) "
      "VALUES ('b', 'Dune', 'unread', 0, 0, 0, 0, 0)",
    );
    schema.rawDatabase.execute(
      "INSERT INTO reading_sessions (id, book_id, started_at, ended_at, "
      "start_page, end_page) VALUES ('s', 'b', 0, 600, 3, 9)",
    );

    final db = VellumDatabase(schema.newConnection());
    addTearDown(db.close);
    final row = await db.select(db.readingSessions).getSingle();
    expect(row.kind, 'read');
    expect(row.startSecond, isNull);
    expect(row.endSecond, isNull);
    expect(row.endPage, 9);
  });

  // v42 adds the app-local `open` flag to a table of existing sittings: none of
  // them can be open (a pre-42 app never wrote the flag), so the startup sweep
  // must leave them all alone.
  test('upgrading leaves existing sittings closed, and the sweep skips them',
      () async {
    final verifier = verify.SchemaVerifier(versions.GeneratedHelper());
    final schema = await verifier.schemaAt(41);
    addTearDown(schema.close);
    schema.rawDatabase.execute(
      "INSERT INTO books (id, title, status, created_at, updated_at, "
      "needs_push, reader_notes_needs_push, needs_progress_push) "
      "VALUES ('b', 'Dune', 'unread', 0, 0, 0, 0, 0)",
    );
    schema.rawDatabase.execute(
      "INSERT INTO reading_sessions (id, book_id, started_at, ended_at, "
      "start_page, end_page, needs_push) VALUES ('s', 'b', 0, 600, 3, 9, 0)",
    );

    final db = VellumDatabase(schema.newConnection());
    addTearDown(db.close);
    final row = await db.select(db.readingSessions).getSingle();
    expect(row.open, isFalse);
    expect(await SessionRecorder.closeAbandoned(db), 0);
    expect((await db.select(db.readingSessions).getSingle()).needsPush, isFalse);
  });

  // v45 adds a colour to the decorations people already have: they go on
  // matching the room.
  test('upgrading keeps existing decorations as they were', () async {
    final verifier = verify.SchemaVerifier(versions.GeneratedHelper());
    final schema = await verifier.schemaAt(43);
    addTearDown(schema.close);
    schema.rawDatabase.execute(
        "INSERT INTO physical_environments (id, name) VALUES ('e', 'Study')");
    schema.rawDatabase.execute(
      "INSERT INTO room_props (id, environment_id, kind, x, y, width_m, "
      "height_m, in_front) VALUES ('p', 'e', 'vase', 0.5, 1, 0.11, 0.22, 1)",
    );

    final db = VellumDatabase(schema.newConnection());
    addTearDown(db.close);
    final prop = await db.select(db.roomProps).getSingle();
    expect(prop.color, isNull);
    expect((prop.kind, prop.x, prop.inFront), ('vase', 0.5, true));
  });

  group('every historical schema version migrates cleanly to the latest', () {
    final verifier = verify.SchemaVerifier(versions.GeneratedHelper());
    final latest = versions.GeneratedHelper.versions.last;

    for (final version in versions.GeneratedHelper.versions) {
      test('v$version -> v$latest', () async {
        final connection = await verifier.startAt(version);
        final db = VellumDatabase(connection);
        addTearDown(db.close);
        // Runs the real VellumDatabase.migration strategy (the same
        // onUpgrade/beforeOpen a real app launch would run) and compares the
        // resulting sqlite_schema against what v$latest's tables declare.
        await verifier.migrateAndValidate(db, latest);
      });
    }
  });
}
