// A book's language crosses between devices, and no older app or server on the
// way makes anybody forget it.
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
import 'package:vellum/server/sync_service.dart';

const _now = '2030-01-01 00:00:00';
const _met = '$_now+languages';

/// A server holding [books]. [knows] is whether it has languages; a list with a
/// cursor is then empty, as nothing has changed.
class _Server {
  _Server(this.books, {required this.knows, this.capsFail = false});

  final Map<String, String?> books;
  final bool knows;
  final bool capsFail;
  final List<String?> cursors = [];
  final Map<String, Map<String, Object?>> put = {};
  String at = '2026-01-01 00:00:00';

  VellumServerClient get client => VellumServerClient(
        baseUrl: 'http://test',
        token: 't',
        httpClient: MockClient((r) async {
          final path = r.url.path;
          if (path == '/api/capabilities') {
            return capsFail
                ? http.Response('', 500)
                : http.Response(
                    jsonEncode({
                      'features': [if (knows) 'book_language'],
                    }),
                    200);
          }
          if (r.method == 'PUT') {
            final id = path.split('/').last;
            final body = jsonDecode(r.body) as Map<String, Object?>;
            if (path.startsWith('/api/books/')) put[id] = body;
            return http.Response(
                jsonEncode({'id': id, 'title': 'T', 'updated_at': _now}), 200);
          }
          if (path == '/api/deletions') return http.Response('[]', 200);
          final sent = r.url.queryParameters['cursor'];
          final cursor = sent == '' ? null : sent;
          if (path == '/api/books') cursors.add(cursor);
          return http.Response(
            jsonEncode({
              'server_now': _now,
              for (final k in ['shelves', 'copies', 'loans', 'photos', 'entries'])
                k: const <Object>[],
              'books': [
                if (cursor == null)
                  for (final MapEntry(:key, :value) in books.entries)
                    {
                      'id': key,
                      'title': 'From the server',
                      'updated_at': at,
                      if (knows) 'language': value,
                    },
              ],
            }),
            200,
          );
        }),
      );
}

void main() {
  late Directory dir;
  late LibraryRepository repo;
  String? cursor;

  setUp(() async {
    cursor = null;
    dir = Directory.systemTemp.createTempSync('vellum_language_sync');
    repo = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dir);
  });
  tearDown(() async {
    await repo.db.close();
    dir.deleteSync(recursive: true);
  });

  Future<void> add(String id, String? language, {bool dirty = false}) =>
      repo.db.into(repo.db.books).insert(BooksCompanion.insert(
          id: id,
          title: 'Here',
          language: Value(language),
          updatedAt: Value(DateTime.utc(2026)),
          needsPush: Value(dirty)));
  Future<Book> book(String id) async => (await repo.watchBook(id).first)!;
  Future<void> pull(_Server server) => SyncService(repo)
      .pull(server.client, cursor: cursor, onCursor: (c) => cursor = c);

  test('arrives with a book, and goes out with one', () async {
    final server = _Server({'theirs': 'ro'}, knows: true);
    await add('mine', 'fr', dirty: true);
    await add('unsaid', null, dirty: true);
    await add('taken away', '', dirty: true);
    await SyncService(repo).sync(server.client);
    expect((await book('theirs')).language, 'ro');
    expect(server.put['mine'], containsPair('language', 'fr'));
    expect(server.put['taken%20away'] ?? server.put['taken away'],
        containsPair('language', ''));
    expect(server.put['unsaid'], isNot(contains('language')),
        reason: 'not knowing is not an answer to send');
  });

  test('a server that has none makes nobody forget one', () async {
    await add('b', 'ro');
    for (final knows in [false, true]) {
      cursor = null;
      final server = _Server({'b': null}, knows: knows)..at = '2029-01-01 00:00:00';
      await pull(server);
      expect((await book('b')).title, 'From the server');
      expect((await book('b')).language, 'ro');
    }
  });

  test('taking it away crosses too', () async {
    await add('b', 'ro');
    await pull(_Server({'b': ''}, knows: true)..at = '2029-01-01 00:00:00');
    expect((await book('b')).language, '');
  });

  // An app or a server from before languages has been here: nothing about the
  // books has changed since, so no delta would ever mention them.
  test('after both ends are updated the whole list is read, once', () async {
    await add('server knows', null);
    await add('app knows', 'ro');
    await add('has an EPUB', 'ro');
    await repo.db.into(repo.db.bookFiles).insert(BookFilesCompanion.insert(
        id: 'f',
        bookId: 'has an EPUB',
        format: 'epub',
        path: 'files/f.epub',
        sizeBytes: 1,
        sha256: 'f',
        present: const Value(false)));
    cursor = 'OLD';
    final old = _Server({}, knows: false);
    await pull(old);
    expect(old.cursors, ['OLD']);
    expect(cursor, _now);

    final server = _Server(
        {'server knows': 'en', 'app knows': null, 'has an EPUB': null},
        knows: true);
    await pull(server);
    expect(server.cursors, [_now, null]);
    expect(cursor, _met);
    expect((await book('server knows')).language, 'en');
    expect((await book('server knows')).needsPush, isFalse);
    expect((await book('server knows')).title, 'Here');
    expect((await book('app knows')).needsPush, isTrue,
        reason: 'the server never got it');
    expect((await book('has an EPUB')).needsPush, isFalse,
        reason: 'the server reads that for itself');

    server.cursors.clear();
    await pull(server);
    expect(server.cursors, [_now], reason: 'only what changed, and no mark');
    expect(cursor, _met);
  });

  test('a first sync reads the list once, not twice', () async {
    final server = _Server({'b': 'ro'}, knows: true);
    await pull(server);
    expect(server.cursors, [null]);
    expect(cursor, _met);
  });

  test('a server that could not be asked is asked again', () async {
    cursor = 'OLD';
    await pull(_Server({}, knows: true, capsFail: true));
    expect(cursor, _now);
  });

  // The other device's edit won; the language given here came with the losing
  // one, and the winner said nothing about it.
  test('a language in an edit that lost is still sent', () async {
    await add('b', 'ro', dirty: true);
    cursor = null;
    final server = _Server({'b': null}, knows: true)..at = '2027-01-01 00:00:00';
    await pull(server);
    expect((await book('b')).title, 'From the server');
    expect((await book('b')).language, 'ro');
    expect((await book('b')).needsPush, isTrue);
  });
}
