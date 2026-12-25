import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/server/auto_pusher.dart';
import 'package:vellum/server/server_client.dart';
import 'package:vellum/server/sync_scope.dart';
import 'package:vellum/server/sync_service.dart';

Future<LibraryRepository> _repo(Directory dir) async =>
    LibraryRepository.forTesting(VellumDatabase(NativeDatabase.memory()), dir);

/// Counts push runs at the source. These tests used to count `GET /api/books`
/// as a stand-in — one per push — until a push stopped needing it
/// (performance round #5).
class _CountingSync extends SyncService {
  _CountingSync(super.repository);

  var pushRuns = 0;

  @override
  Future<SyncReport> push(
    VellumServerClient client, {
    SyncProgress? onProgress,
    SyncScope scope = SyncScope.everything,
  }) {
    pushRuns++;
    return super.push(client, onProgress: onProgress, scope: scope);
  }
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('vellum_autopush_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('coalesces a burst of edits into a single push run', () async {
    final repo = await _repo(dir);
    final sync = _CountingSync(repo);
    final pushedIds = <String>[];
    final client = VellumServerClient(
      baseUrl: 'http://test',
      token: 't',
      httpClient: MockClient((req) async {
        final path = req.url.path;
        if (req.method == 'GET' && path == '/api/books') {
          return http.Response(
            jsonEncode({'server_now': '2024-06-01 00:00:00', 'books': []}),
            200,
          );
        }
        if (req.method == 'PUT' &&
            path.startsWith('/api/books/') &&
            !path.endsWith('/cover')) {
          pushedIds.add(path.split('/').last);
          return http.Response('{}', 200);
        }
        return http.Response('[]', 200);
      }),
    );

    final pusher = AutoPusher(
      repository: repo,
      sync: sync,
      client: () => client,
      enabled: () => true,
      debounce: const Duration(milliseconds: 100),
    );
    pusher.start();

    // Three edits in quick succession (each inserted book is dirty by default).
    final db = repo.db;
    for (final id in ['a', 'b', 'c']) {
      await db.into(db.books).insert(BooksCompanion.insert(id: id, title: id));
    }

    // Wait past the debounce for the coalesced push to fire and finish.
    await Future.delayed(const Duration(milliseconds: 400));

    expect(sync.pushRuns, 1, reason: 'three edits coalesce into one push run');
    expect(pushedIds..sort(), ['a', 'b', 'c']);
    for (final id in ['a', 'b', 'c']) {
      expect((await repo.watchBook(id).first)?.needsPush, false);
    }
    pusher.dispose();
  });

  test('does not push while the preference is off', () async {
    final repo = await _repo(dir);
    final sync = _CountingSync(repo);
    final client = VellumServerClient(
      baseUrl: 'http://test',
      token: 't',
      httpClient: MockClient((req) async {
        return http.Response(
          jsonEncode({'server_now': 'x', 'books': []}),
          200,
        );
      }),
    );

    final pusher = AutoPusher(
      repository: repo,
      sync: sync,
      client: () => client,
      enabled: () => false, // preference off
      debounce: const Duration(milliseconds: 50),
    );
    pusher.start();

    final db = repo.db;
    await db.into(db.books).insert(BooksCompanion.insert(id: 'a', title: 'a'));
    await Future.delayed(const Duration(milliseconds: 200));

    expect(sync.pushRuns, 0, reason: 'disabled: nothing is pushed');
    expect((await repo.watchBook('a').first)?.needsPush, true);
    pusher.dispose();
  });

  test('does not push when there is no connected client', () async {
    final repo = await _repo(dir);
    final sync = SyncService(repo);
    final pusher = AutoPusher(
      repository: repo,
      sync: sync,
      client: () => null, // not connected
      enabled: () => true,
      debounce: const Duration(milliseconds: 50),
    );
    pusher.start();

    final db = repo.db;
    await db.into(db.books).insert(BooksCompanion.insert(id: 'a', title: 'a'));
    await Future.delayed(const Duration(milliseconds: 200));

    // Nothing to assert on the wire; the dirty flag simply stays set.
    expect((await repo.watchBook('a').first)?.needsPush, true);
    pusher.dispose();
  });

  /// A server that takes everything, and knows [features].
  VellumServerClient server({List<String> features = const []}) =>
      VellumServerClient(
        baseUrl: 'http://test',
        token: 't',
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('/capabilities')) {
            return http.Response(jsonEncode({'features': features}), 200);
          }
          if (req.url.path == '/api/books') {
            return http.Response(
              jsonEncode({'server_now': 'x', 'books': []}),
              200,
            );
          }
          return http.Response('{}', 200);
        }),
      );

  Future<void> quiet() => Future.delayed(const Duration(milliseconds: 250));

  /// A library with one book the server has, and a pusher watching it.
  Future<(LibraryRepository, _CountingSync, AutoPusher)> watching({
    List<String> features = const ['book_status', 'up_next'],
    SyncScope scope = SyncScope.everything,
  }) async {
    final repo = await _repo(dir);
    await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
        id: 'a', title: 'a', needsPush: const Value(false)));
    final sync = _CountingSync(repo);
    final client = server(features: features);
    final pusher = AutoPusher(
      repository: repo,
      sync: sync,
      client: () => client,
      enabled: () => true,
      scope: () => scope,
      debounce: const Duration(milliseconds: 50),
    )..start();
    addTearDown(pusher.dispose);
    await quiet();
    expect(sync.pushRuns, 0, reason: 'nothing is waiting');
    return (repo, sync, pusher);
  }

  Future<void> bookChange(LibraryRepository repo, BooksCompanion change) =>
      (repo.db.update(repo.db.books)..where((b) => b.id.equals('a')))
          .write(change);

  final changes = <String, Future<void> Function(LibraryRepository)>{
    'a reading status': (repo) => bookChange(
        repo,
        BooksCompanion(
            status: const Value('finished'),
            statusUpdatedAt: Value(DateTime(2026, 2)),
            statusNeedsPush: const Value(true))),
    'a rating': (repo) => bookChange(
        repo,
        BooksCompanion(
            rating: const Value(8),
            ratingUpdatedAt: Value(DateTime(2026, 2)),
            statusNeedsPush: const Value(true))),
    'a private note': (repo) => bookChange(
        repo,
        BooksCompanion(
            readerNotes: const Value('mine'),
            readerNotesUpdatedAt: Value(DateTime(2026, 2)),
            readerNotesNeedsPush: const Value(true))),
    'the Up next list': (repo) => repo.db
        .into(repo.db.upNext)
        .insert(UpNextCompanion.insert(bookId: 'a', position: 'm')),
    'a highlight': (repo) => repo.annotations
        .add(bookId: 'a', kind: AnnotationKind.highlight, chapter: 0),
    'a reading sitting': (repo) => repo.db.into(repo.db.readingSessions).insert(
        ReadingSessionsCompanion.insert(
            id: 's',
            bookId: 'a',
            startedAt: DateTime(2026),
            endedAt: DateTime(2026, 1, 1, 1),
            deviceId: const Value('d'))),
    'a shelf': (repo) => repo.db
        .into(repo.db.shelves)
        .insert(ShelvesCompanion.insert(id: 'h', name: 'h')),
    'a copy': (repo) => repo.db
        .into(repo.db.physicalCopies)
        .insert(PhysicalCopiesCompanion.insert(id: 'c', bookId: 'a')),
  };

  for (final MapEntry(:key, :value) in changes.entries) {
    test('$key is sent', () async {
      final (repo, sync, _) = await watching();
      await value(repo);
      await quiet();
      expect(sync.pushRuns, 1);
      await quiet();
      expect(sync.pushRuns, 1, reason: 'and only once');
    });
  }

  test('what a switch holds back starts nothing', () async {
    final (repo, sync, _) = await watching(
      scope: const SyncScope(annotations: false, sessions: false),
    );
    await changes['a highlight']!(repo);
    await changes['a private note']!(repo);
    await changes['a reading sitting']!(repo);
    await quiet();
    expect(sync.pushRuns, 0);
  });

  test('a book kept on this device starts nothing', () async {
    final (repo, sync, _) = await watching();
    await bookChange(
        repo,
        const BooksCompanion(
            syncExcluded: Value(true), needsPush: Value(true)));
    await changes['a reading status']!(repo);
    await changes['a highlight']!(repo);
    await changes['the Up next list']!(repo);
    await quiet();
    expect(sync.pushRuns, 0);
  });

  test('what an old server cannot take is tried once, not again and again',
      () async {
    final (repo, sync, _) = await watching(features: const []);
    await changes['a reading status']!(repo);
    await changes['the Up next list']!(repo);
    await quiet();
    expect(sync.pushRuns, 1);
    // Still waiting; other writes to the same tables are no reason to retry.
    await bookChange(repo, const BooksCompanion(title: Value('b')));
    await quiet();
    expect(sync.pushRuns, 1);
    // A new change is.
    await changes['a highlight']!(repo);
    await quiet();
    expect(sync.pushRuns, 2);
  });
}
