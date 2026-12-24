import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/server/forget_on_server.dart';
import 'package:vellum/server/server_client.dart';
import 'package:vellum/server/sync_scope.dart';
import 'package:vellum/server/sync_service.dart';

const _now = '2030-01-01 00:00:00';

/// A server that answers every list with [lists] and every write with "ok",
/// and writes what it was asked into [log]. [on] may answer first.
VellumServerClient _fake(
  List<String> log, {
  Future<http.Response?> Function(http.Request)? on,
  Map<String, List<Object>> lists = const {},
  Map<String, List<String>> deletions = const {},
}) =>
    VellumServerClient(
      baseUrl: 'http://test',
      token: 't',
      httpClient: MockClient((r) async {
        final path = r.url.path;
        log.add('${r.method} $path');
        final custom = await on?.call(r);
        if (custom != null) return custom;
        if (r.method != 'GET') return http.Response('{"ok":true}', 200);
        if (path == '/api/capabilities') {
          return http.Response(
              jsonEncode({
                'version': 'x',
                'features': ['book_status'],
              }),
              200);
        }
        if (path == '/api/deletions') {
          return http.Response(
              jsonEncode([
                for (final id in deletions[r.url.queryParameters['kind']] ?? [])
                  {'book_id': id, 'deleted_at': _now},
              ]),
              200);
        }
        if (path == '/api/annotations/deletions') {
          return http.Response(
              jsonEncode({
                'server_now': _now,
                'entries': [
                  for (final id in deletions['annotation'] ?? [])
                    {'id': id, 'deleted_at': _now},
                ],
              }),
              200);
        }
        if (path.endsWith('/files')) return http.Response('[]', 200);
        final entries = lists[path] ?? const [];
        return http.Response(
            jsonEncode({
              'server_now': _now,
              for (final k in [
                'books',
                'shelves',
                'copies',
                'loans',
                'photos',
                'entries',
              ])
                k: entries,
            }),
            200);
      }),
    );

/// A sync must never cost anyone something they wrote. Each test here is a way
/// it once did.
void main() {
  late Directory dir;
  late LibraryRepository repo;
  late VellumDatabase db;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('vellum_no_loss');
    db = VellumDatabase(NativeDatabase.memory());
    repo = await LibraryRepository.forTesting(db, dir);
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<void> book(String id, {bool dirty = false, bool excluded = false}) =>
      db.into(db.books).insert(BooksCompanion.insert(
          id: id,
          title: 'Dune',
          updatedAt: Value(DateTime.utc(2026)),
          syncExcluded: Value(excluded),
          needsPush: Value(dirty)));

  group('"Remove every book from this device"', () {
    final server = {
      '/api/books': [
        {'id': 'b1', 'title': 'Dune', 'updated_at': '2026-01-01 00:00:00'},
        {'id': 'b2', 'title': 'Emma', 'updated_at': '2026-01-01 00:00:00'},
      ],
      '/api/shelves': [
        {
          'id': 's1',
          'name': 'Favourites',
          'sort_order': 0,
          'book_ids': ['b1'],
          'updated_at': '2026-01-01 00:00:00',
        },
      ],
    };

    setUp(() async {
      await book('b1');
      await book('b2');
      await db.into(db.shelves).insert(ShelvesCompanion.insert(
          id: 's1',
          name: 'Favourites',
          updatedAt: Value(DateTime.utc(2026)),
          needsPush: const Value(false)));
      await db.into(db.shelfBooks).insert(
          ShelfBooksCompanion.insert(shelfId: 's1', bookId: 'b1'));
      await repo.trash.clearLibrary();
      await repo.trash.deleteNow((await repo.watchBook('b1').first)!);
    });

    test('deletes nothing on the server', () async {
      final log = <String>[];
      await SyncService(repo).sync(_fake(log, lists: server));
      expect(log.where((l) => l.startsWith('DELETE')), isEmpty);
    });

    test('an automatic sync leaves the device cleared', () async {
      await SyncService(repo).sync(_fake([]), cursor: _now);
      expect(await repo.watchAllBooks().first, isEmpty);
    });

    test('a sync you ask for brings the library back, shelves filled',
        () async {
      String? asked;
      await SyncService(repo).sync(
        _fake([], lists: server, on: (r) async {
          if (r.method == 'GET' && r.url.path == '/api/books') {
            asked = r.url.queryParameters['cursor'];
          }
          return null;
        }),
        cursor: _now,
        bringBack: true,
      );
      expect(asked, anyOf(isNull, isEmpty), reason: 'everything, not a delta');
      expect([for (final b in await repo.watchAllBooks().first) b.id],
          unorderedEquals(['b1', 'b2']));
      expect([for (final s in await db.select(db.shelfBooks).get()) s.bookId],
          ['b1']);
    });

    test('a sync that cannot reach the server changes nothing', () async {
      await expectLater(
        SyncService(repo).sync(
          _fake([], on: (_) async => throw const SocketException('offline')),
          bringBack: true,
        ),
        throwsA(anything),
      );
      expect(await repo.watchAllBooks().first, isEmpty);
    });
  });

  group('private notes', () {
    test('one written offline beats the older one on the server', () async {
      await book('b1');
      await repo.setReaderNotes('b1', 'written offline');
      String? sent;
      await SyncService(repo).sync(_fake([], on: (r) async {
        if (r.method == 'PUT' && r.url.path == '/api/notes/b1') {
          sent = (jsonDecode(r.body) as Map)['note'] as String?;
        }
        return null;
      }, lists: {
        '/api/notes': [
          {'book_id': 'b1', 'note': 'old', 'updated_at': '2026-01-01 00:00:00'},
        ],
      }));
      expect((await repo.watchBook('b1').first)!.readerNotes, 'written offline');
      expect(sent, 'written offline');
    });

    test('a newer one from another device still arrives', () async {
      await book('b1');
      await repo.setReaderNotes('b1', 'mine');
      await SyncService(repo).pull(_fake([], lists: {
        '/api/notes': [
          {'book_id': 'b1', 'note': 'theirs', 'updated_at': '2099-01-01 00:00:00'},
        ],
      }));
      final b = (await repo.watchBook('b1').first)!;
      expect((b.readerNotes, b.readerNotesNeedsPush), ('theirs', false));
    });

    test('typing on while the note is being sent stays queued', () async {
      await book('b1');
      await repo.setReaderNotes('b1', 'first');
      await SyncService(repo).push(_fake([], on: (r) async {
        if (r.url.path == '/api/notes/b1') {
          await repo.setReaderNotes('b1', 'first and more');
        }
        return null;
      }));
      expect((await repo.watchBook('b1').first)!.readerNotesNeedsPush, isTrue);
    });
  });

  group('an edit made while a sync is running', () {
    test('is still sent when its book was uploading', () async {
      await book('b1', dirty: true);
      final sync = SyncService(repo);
      final titles = <String>[];
      Future<http.Response?> on(http.Request r) async {
        if (r.method != 'PUT' || r.url.path != '/api/books/b1') return null;
        titles.add((jsonDecode(r.body) as Map)['title'] as String);
        if (titles.length == 1) {
          await repo.updateBookDetails('b1', title: 'Dune Messiah');
        }
        return null;
      }

      await sync.push(_fake([], on: on));
      await sync.push(_fake([], on: on));
      expect(titles, ['Dune', 'Dune Messiah']);
      expect((await repo.watchBook('b1').first)!.needsPush, isFalse);
    });

    test('is still sent when its cover was downloading', () async {
      await SyncService(repo).pull(_fake([], lists: {
        '/api/books': [
          {
            'id': 'b1',
            'title': 'Dune',
            'cover_path': 'covers/b1.jpg',
            'updated_at': '2026-01-01 00:00:00',
          },
        ],
      }, on: (r) async {
        if (r.url.path != '/api/books/b1/cover') return null;
        await repo.updateBookDetails('b1', title: 'Dune Messiah');
        return http.Response('', 404);
      }));
      final b = (await repo.watchBook('b1').first)!;
      expect((b.title, b.needsPush), ('Dune Messiah', true));
    });

    test('a copy, a loan and a highlight wait their turn too', () async {
      await book('b1');
      await db.into(db.physicalCopies).insert(PhysicalCopiesCompanion.insert(
          id: 'c1', bookId: 'b1', needsPush: const Value(true)));
      await db.into(db.loans).insert(LoansCompanion.insert(
          id: 'l1', copyId: 'c1', borrower: 'Ana', needsPush: const Value(true)));
      await db.into(db.annotations).insert(AnnotationsCompanion.insert(
          id: 'a1', bookId: 'b1', kind: 'note', needsPush: const Value(true)));
      await SyncService(repo).push(_fake([], on: (r) async {
        switch (r.url.path) {
          case '/api/copies/c1':
            await db.update(db.physicalCopies)
                .write(const PhysicalCopiesCompanion(notes: Value('signed')));
          case '/api/loans/l1':
            await db.update(db.loans)
                .write(const LoansCompanion(notes: Value('by Friday')));
          case '/api/annotations/a1':
            await db.update(db.annotations)
                .write(const AnnotationsCompanion(note: Value('longer')));
        }
        return null;
      }));
      expect((await db.select(db.physicalCopies).getSingle()).needsPush, isTrue);
      expect((await db.select(db.loans).getSingle()).needsPush, isTrue);
      expect((await db.select(db.annotations).getSingle()).needsPush, isTrue);
    });
  });

  group('a resource switched off in What syncs', () {
    Future<void> seed() async {
      await book('b1');
      await db.into(db.physicalCopies).insert(PhysicalCopiesCompanion.insert(
          id: 'c1', bookId: 'b1', needsPush: const Value(false)));
      await db.into(db.loans).insert(LoansCompanion.insert(
          id: 'l1', copyId: 'c1', borrower: 'Ana', needsPush: const Value(false)));
      await db.into(db.annotations).insert(AnnotationsCompanion.insert(
          id: 'a1', bookId: 'b1', kind: 'note', needsPush: const Value(false)));
    }

    test('stays off for a pull or a push on its own', () async {
      await seed();
      await db.update(db.annotations)
          .write(const AnnotationsCompanion(needsPush: Value(true)));
      final log = <String>[];
      const off = SyncScope(annotations: false, loans: false);
      await SyncService(repo).pull(_fake(log), scope: off);
      await SyncService(repo).push(_fake(log), scope: off);
      expect(log.where((l) => l.contains('annotations') || l.contains('loans')),
          isEmpty);
    });

    test('books off sends no book, and takes none', () async {
      await book('b1', dirty: true);
      final log = <String>[];
      await SyncService(repo).sync(
        _fake(log, lists: {
          '/api/books': [
            {'id': 'b2', 'title': 'Emma', 'updated_at': '2026-01-01 00:00:00'},
          ],
        }, deletions: {
          'book': ['b1'],
        }),
        scope: const SyncScope(books: false),
      );
      expect(log.where((l) => l.startsWith('PUT')), isEmpty);
      expect([for (final b in await repo.watchAllBooks().first) b.id], ['b1']);
    });

    test('removed from the server, it stays on this device and can go back',
        () async {
      await seed();
      final gone = {
        'loan': ['l1', 'someone-elses'],
        'annotation': ['a1'],
      };
      final client = _fake([],
          deletions: gone,
          on: (r) async => r.url.path.startsWith('/api/mine/')
              ? http.Response('{"deleted":1}', 200)
              : null);
      await forgetOnServer(repo, client, 'loans');
      await forgetOnServer(repo, client, 'annotations');

      final log = <String>[];
      await SyncService(repo).sync(_fake(log, deletions: gone));
      expect(await db.select(db.loans).get(), hasLength(1));
      expect(await db.select(db.annotations).get(), hasLength(1));
      expect(log, containsAll(['PUT /api/loans/l1', 'PUT /api/annotations/a1']),
          reason: 'switched on again, it is sent again');
    });

    test('a loan deleted elsewhere still goes from here', () async {
      await seed();
      await SyncService(repo).pull(_fake([], deletions: {
        'loan': ['l1'],
      }));
      expect(await db.select(db.loans).get(), isEmpty);
    });
  });

  group('something that failed for the moment', () {
    /// One book with one file; honours the cursor as the real server does.
    Future<http.Response?> Function(http.Request) server(
      Future<http.Response> Function() file,
    ) => (r) async {
          if (r.url.path == '/api/books' && r.method == 'GET') {
            final delta = (r.url.queryParameters['cursor'] ?? '').isNotEmpty;
            return http.Response(
                jsonEncode({
                  'server_now': _now,
                  'books': [
                    if (!delta)
                      {
                        'id': 'b1',
                        'title': 'Dune',
                        'updated_at': '2026-01-01 00:00:00',
                        'files': [
                          {
                            'id': 'f1',
                            'book_id': 'b1',
                            'format': 'epub',
                            'size_bytes': 3,
                            'sha256': 'abc',
                          },
                        ],
                      },
                  ],
                }),
                200);
          }
          return r.url.path == '/api/files/f1' ? file() : null;
        };

    test('a file is fetched by the next sync', () async {
      String? cursor;
      void keep(String c) => cursor = c;
      final sync = SyncService(repo);
      final first = await sync.sync(
          _fake([], on: server(() async => throw const SocketException('gone'))),
          onCursor: keep);
      expect(first.issues, hasLength(1));
      expect(cursor, isNull);

      await sync.sync(
          _fake([], on: server(() async => http.Response('abc', 200))),
          cursor: cursor,
          onCursor: keep);
      expect(await db.select(db.bookFiles).get(), hasLength(1));
      expect(cursor, _now);
    });

    test('a file the server does not have is not asked for for ever', () async {
      String? cursor;
      await SyncService(repo).sync(
          _fake([], on: server(() async => http.Response('', 404))),
          onCursor: (c) => cursor = c);
      expect(cursor, _now);
    });

    test('highlights that did not load are asked for again', () async {
      String? cursor;
      await SyncService(repo).sync(
          _fake([], on: (r) async => r.url.path == '/api/annotations'
              ? http.Response('{"error":"busy"}', 503)
              : null),
          onCursor: (c) => cursor = c);
      expect(cursor, isNull);
    });

    test('a delete refused by an expired session is tried again', () async {
      await book('b1');
      await repo.deleteBook((await repo.watchBook('b1').first)!);
      final sync = SyncService(repo);
      final r = await sync.push(_fake([], on: (r) async => r.method == 'DELETE'
          ? http.Response('{"error":"session expired"}', 401)
          : null));
      expect(r.deletedRemotely, 0);
      final log = <String>[];
      await sync.push(_fake(log));
      expect(log, contains('DELETE /api/books/b1'));
      expect(await db.select(db.localDeletions).get(), isEmpty);
    });
  });

  test('copies and loans of a book kept on this device stay here', () async {
    await book('b1', excluded: true, dirty: true);
    await db.into(db.physicalCopies).insert(PhysicalCopiesCompanion.insert(
        id: 'c1', bookId: 'b1', needsPush: const Value(true)));
    await db.into(db.loans).insert(LoansCompanion.insert(
        id: 'l1', copyId: 'c1', borrower: 'Ana', needsPush: const Value(true)));
    await db.into(db.copyPhotos).insert(CopyPhotosCompanion.insert(
        id: 'p1', copyId: 'c1', path: 'photos/p1.jpg'));
    final log = <String>[];
    await SyncService(repo).sync(_fake(log));
    expect(log.where((l) => l.startsWith('PUT')), isEmpty);
  });
}
