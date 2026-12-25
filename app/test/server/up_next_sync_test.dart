// "Up next" between devices. The server here is a small copy of what the real
// one does (server/tests/personal.rs pins that side, test/e2e_sync_test.dart
// runs the two together): one list per account, last write wins per book, and
// a 404 from before it knew the list at all.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/server/server_client.dart';
import 'package:vellum/server/sync_scope.dart';
import 'package:vellum/server/sync_service.dart';

const _ids = ['a', 'b', 'c', 'd'];

class _Server {
  /// token -> book id -> row
  final lists = <String, Map<String, Map<String, dynamic>>>{};
  final requests = <String>[];

  /// Before migration 0048.
  bool knowsUpNext = true;

  /// Books this account can't see: deleted, or no longer shared.
  final gone = <String>{};

  /// Runs while a push is on its way.
  Future<void> Function()? onPush;

  VellumServerClient client(String token) => VellumServerClient(
        // One address each, so that a server upgraded in between is asked
        // again what it can do.
        baseUrl: 'http://test${knowsUpNext ? '' : '-old'}',
        token: token,
        httpClient: MockClient((r) => _answer(r, token)),
      );

  Future<http.Response> _answer(http.Request r, String token) async {
    final path = r.url.path;
    requests.add('${r.method} $path');
    http.Response json(Object body) => http.Response(jsonEncode(body), 200);
    if (path == '/api/capabilities') {
      return json({
        'features': ['book_status', if (knowsUpNext) 'up_next'],
      });
    }
    if (path.startsWith('/api/up-next')) {
      if (!knowsUpNext) return http.Response('', 404);
      final mine = lists.putIfAbsent(token, () => {});
      if (r.method == 'PUT') {
        await onPush?.call();
        final id = path.split('/').last;
        if (gone.contains(id)) {
          return http.Response('{"error":"no such book"}', 404);
        }
        final sent = jsonDecode(r.body) as Map<String, dynamic>;
        final stored = mine[id];
        if (stored == null ||
            (sent['updated_at'] as String)
                    .compareTo(stored['updated_at'] as String) >=
                0) {
          mine[id] = {'book_id': id, ...sent};
        }
        return json(mine[id]!);
      }
      return json({
        'server_now': '2030-01-01 00:00:00',
        'entries': [...mine.values],
      });
    }
    if (r.method != 'GET') return json({'ok': true});
    if (path == '/api/deletions') return http.Response('[]', 200);
    return json({
      'server_now': '2030-01-01 00:00:00',
      for (final k in ['books', 'shelves', 'copies', 'loans', 'photos', 'entries'])
        k: <Object>[],
    });
  }
}

class _Device {
  _Device(this.repo, this.client) : _sync = SyncService(repo);
  final LibraryRepository repo;
  VellumServerClient client;
  final SyncService _sync;

  VellumDatabase get db => repo.db;
  UpNextService get upNext => repo.upNext;

  Future<SyncReport> sync({SyncScope scope = SyncScope.everything}) async {
    final report = await _sync.sync(client, scope: scope);
    expect(report.issues.map((i) => i.message), isEmpty);
    return report;
  }

  Future<List<String>> list() async =>
      [for (final b in await upNext.books()) b.id];

  Future<UpNextEntry> row(String id) =>
      (db.select(db.upNext)..where((u) => u.bookId.equals(id))).getSingle();

  /// Dates this device's last change to a book, in days of December 2026.
  Future<void> dated(String id, int day) =>
      (db.update(db.upNext)..where((u) => u.bookId.equals(id)))
          .write(UpNextCompanion(updatedAt: Value(DateTime.utc(2026, 12, day))));
}

void main() {
  late Directory dir;
  late _Server server;
  final open = <VellumDatabase>[];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_up_next_sync');
    server = _Server();
  });
  tearDown(() async {
    for (final db in open) {
      await db.close();
    }
    open.clear();
    dir.deleteSync(recursive: true);
  });

  /// A device holding the four books, all known to the server.
  Future<_Device> device([String token = 'ana']) async {
    final db = VellumDatabase(NativeDatabase.memory());
    open.add(db);
    final repo = await LibraryRepository.forTesting(db, dir);
    for (final id in _ids) {
      await db.into(db.books).insert(BooksCompanion.insert(
          id: id, title: id.toUpperCase(), needsPush: const Value(false)));
    }
    return _Device(repo, server.client(token));
  }

  /// Two devices of one person with a, b, c, d on both, from 1 December.
  Future<(_Device, _Device)> pair() async {
    final phone = await device();
    final laptop = await device();
    await phone.upNext.add(_ids);
    for (final id in _ids) {
      await phone.dated(id, 1);
    }
    await phone.sync();
    await laptop.sync();
    expect(await laptop.list(), _ids);
    return (phone, laptop);
  }

  Future<void> settle(_Device a, _Device b) async {
    await a.sync();
    await b.sync();
    await a.sync();
  }

  test('both devices reorder, and both orders hold', () async {
    final (phone, laptop) = await pair();
    await phone.upNext.move('d', after: null);
    await laptop.upNext.move('a', after: 'c');
    await settle(phone, laptop);
    expect(await phone.list(), ['d', 'b', 'c', 'a']);
    expect(await laptop.list(), ['d', 'b', 'c', 'a']);
  });

  test('both move the same book: the later move stands', () async {
    final (phone, laptop) = await pair();
    await phone.upNext.move('b', after: null);
    await phone.dated('b', 5);
    await laptop.upNext.move('b', after: 'd');
    await laptop.dated('b', 4);
    // Whoever syncs last.
    await phone.sync();
    await laptop.sync();
    await phone.sync();
    expect(await phone.list(), ['b', 'a', 'c', 'd']);
    expect(await laptop.list(), ['b', 'a', 'c', 'd']);
  });

  test('both put a different book in the same place', () async {
    final (phone, laptop) = await pair();
    await phone.upNext.move('c', after: 'a');
    await laptop.upNext.move('d', after: 'a');
    await settle(phone, laptop);
    expect(await phone.list(), ['a', 'c', 'd', 'b'],
        reason: 'the same key on both, so the ids decide');
    expect(await laptop.list(), await phone.list());
    // And something still fits in between.
    await laptop.upNext.move('b', after: 'c');
    await settle(laptop, phone);
    expect(await phone.list(), ['a', 'c', 'b', 'd']);
    expect(await laptop.list(), ['a', 'c', 'b', 'd']);
  });

  test('both add a book: both are there, in one order', () async {
    final phone = await device();
    final laptop = await device();
    await phone.upNext.add(['b']);
    await laptop.upNext.add(['a', 'c']);
    await settle(phone, laptop);
    expect(await phone.list(), unorderedEquals(['a', 'b', 'c']));
    expect(await laptop.list(), await phone.list());
  });

  group('one removes a book while the other moves it', () {
    test('and the removal is later', () async {
      final (phone, laptop) = await pair();
      await laptop.upNext.move('b', after: null);
      await laptop.dated('b', 3);
      await phone.upNext.remove(['b']);
      await phone.dated('b', 4);
      await settle(phone, laptop);
      expect(await phone.list(), ['a', 'c', 'd']);
      expect(await laptop.list(), ['a', 'c', 'd']);
    });

    test('and the move is later', () async {
      final (phone, laptop) = await pair();
      await phone.upNext.remove(['b']);
      await phone.dated('b', 3);
      await laptop.upNext.move('b', after: null);
      await laptop.dated('b', 4);
      await settle(phone, laptop);
      expect(await phone.list(), ['b', 'a', 'c', 'd']);
      expect(await laptop.list(), ['b', 'a', 'c', 'd']);
    });

    test('and moving other books does not bring it back', () async {
      final (phone, laptop) = await pair();
      await phone.upNext.remove(['b']);
      await phone.dated('b', 3);
      await laptop.upNext.move('d', after: 'a');
      await laptop.upNext.move('c', after: null);
      await settle(phone, laptop);
      expect(await phone.list(), ['c', 'a', 'd']);
      expect(await laptop.list(), ['c', 'a', 'd']);
    });
  });

  test('days offline: old changes neither undo newer ones nor get lost',
      () async {
    final (phone, laptop) = await pair();
    // The laptop is put away on the 2nd, after a bit of tidying.
    await laptop.upNext.remove(['c']);
    await laptop.dated('c', 2);
    await laptop.upNext.move('a', after: 'd');
    await laptop.dated('a', 2);
    // The phone goes on, and syncs every day.
    await phone.upNext.move('a', after: 'b');
    await phone.dated('a', 6);
    await phone.sync();
    await phone.repo.readingStatus.setStatus('b', ReadingStatus.finished);
    await phone.dated('b', 9);
    await phone.sync();

    await laptop.sync();
    expect(await laptop.list(), ['a', 'd']);
    await phone.sync();
    expect(await phone.list(), ['a', 'd']);
    expect((await laptop.row('a')).needsPush, isFalse);
  });

  test('two moves in the same second still end in one order', () async {
    final (phone, laptop) = await pair();
    await phone.upNext.move('d', after: null);
    await phone.dated('d', 3);
    await laptop.upNext.move('d', after: 'a');
    await laptop.dated('d', 3);
    await settle(phone, laptop);
    expect(await phone.list(), await laptop.list());
  });

  test('two people sharing a library each have their own list', () async {
    final ana = await device('ana');
    final ion = await device('ion');
    await ana.upNext.add(['a', 'b']);
    await ion.upNext.add(['b', 'c', 'a']);
    await ana.sync();
    await ion.sync();
    await ion.upNext.remove(['a']);
    await ion.sync();
    await ana.sync();
    expect(await ana.list(), ['a', 'b']);
    expect(await ion.list(), ['b', 'c']);
  });

  test('nothing is sent twice, or sent back', () async {
    final (phone, laptop) = await pair();
    server.requests.clear();
    await phone.sync();
    await laptop.sync();
    expect(server.requests.where((r) => r.startsWith('PUT')), isEmpty);
  });

  test('a change made while the last one is being sent goes next time',
      () async {
    final phone = await device();
    await phone.upNext.add(['a', 'b']);
    await phone.sync();
    await phone.upNext.move('b', after: null);
    server.onPush = () => phone.upNext.remove(['b']);
    await phone.sync();
    server.onPush = null;
    expect(await phone.list(), ['a']);
    expect((await phone.row('b')).needsPush, isTrue);
    await phone.sync();
    expect(server.lists['ana']!['b']!['removed'], isTrue);
  });

  test('a server restored from an older backup is told again', () async {
    final phone = await device();
    await phone.upNext.add(['a']);
    await phone.dated('a', 5);
    await phone.sync();
    server.lists['ana']!['a']!
      ..['removed'] = true
      ..['updated_at'] = '2026-12-02 00:00:00';
    await phone.sync();
    expect(await phone.list(), ['a']);
    expect(server.lists['ana']!['a']!['removed'], isFalse);
  });

  group('a server from before the list', () {
    test('is not an error, and gets everything once it is upgraded', () async {
      server.knowsUpNext = false;
      final phone = await device();
      await phone.upNext.add(['b', 'a']);
      await phone.sync();
      expect(server.requests.where((r) => r.startsWith('PUT')), isEmpty);
      expect((await phone.row('a')).needsPush, isTrue);

      server.knowsUpNext = true;
      phone.client = server.client('ana');
      await phone.sync();
      final laptop = await device();
      await laptop.sync();
      expect(await laptop.list(), ['b', 'a']);
    });
  });

  test('a book the account can no longer see is not tried for ever', () async {
    server.gone.add('a');
    final phone = await device();
    await phone.upNext.add(['a', 'b']);
    await phone.sync();
    server.requests.clear();
    await phone.sync();
    expect(server.requests.where((r) => r.startsWith('PUT')), isEmpty);
    expect(await phone.list(), ['a', 'b'], reason: 'it stays on this device');
  });

  test('waits for a book the server does not have, and for the trash',
      () async {
    final phone = await device();
    Future<void> set(String id, BooksCompanion with_) =>
        (phone.db.update(phone.db.books)..where((b) => b.id.equals(id)))
            .write(with_);
    await phone.upNext.add(_ids);
    await set('a', const BooksCompanion(syncExcluded: Value(true)));
    await phone.repo.trashBook('b');
    await phone.sync();
    expect(server.lists['ana']!.keys, unorderedEquals(['c', 'd']));
    await set('a', const BooksCompanion(syncExcluded: Value(false)));
    await phone.repo.trash.restore('b');
    await phone.sync();
    expect(server.lists['ana']!.keys, unorderedEquals(_ids));
  });

  test('goes with "Books" in What syncs, in both directions', () async {
    final phone = await device();
    await phone.upNext.add(['a']);
    await phone.sync(scope: const SyncScope(books: false));
    expect(server.requests.where((r) => r.contains('up-next')), isEmpty);
    await phone.sync();
    final laptop = await device();
    await laptop.sync(scope: const SyncScope(books: false));
    expect(await laptop.list(), isEmpty);
  });

  test('a cleared device gets its list back with its library', () async {
    final phone = await device();
    await phone.upNext.add(['c', 'a']);
    await phone.sync();
    await phone.repo.trash.clearLibrary();
    for (final id in _ids) {
      await phone.repo.trash
          .deleteNow((await phone.repo.watchBook(id).first)!);
    }
    await phone.sync();
    expect(server.lists['ana']!.values.map((r) => r['removed']), [false, false],
        reason: 'clearing a device is not clearing the list');
    for (final id in _ids) {
      await phone.db.into(phone.db.books).insert(BooksCompanion.insert(
          id: id, title: id, needsPush: const Value(false)));
    }
    await phone.sync();
    expect(await phone.list(), ['c', 'a']);
  });
}
