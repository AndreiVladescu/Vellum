// A smart shelf's rules travel with the shelf, and no older app or server on
// the way turns it into an empty shelf filled by hand.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/data/shelf_service.dart';
import 'package:vellum/data/smart_rules.dart';
import 'package:vellum/server/server_client.dart';
import 'package:vellum/server/sync_service.dart';

const _now = '2030-01-01 00:00:00';
const _json = '{"v":1,"match":"all","rules":[{"rule":"onLoan"},'
    '{"rule":"from-2031","x":1}],"sort":"title"}';

/// A server holding [shelves]. [smart] is whether it knows about rules.
class _Server {
  _Server({required this.smart, this.shelves = const []});

  final bool smart;
  final List<Map<String, Object?>> shelves;
  final Map<String, Map<String, Object?>> put = {};
  final List<String> deleted = [];
  Map<String, String>? asked;

  VellumServerClient get client => VellumServerClient(
        baseUrl: 'http://test',
        token: 't',
        httpClient: MockClient((r) async {
          final path = r.url.path;
          if (path.startsWith('/api/shelves/')) {
            final id = path.split('/').last;
            if (r.method == 'PUT') {
              put[id] = jsonDecode(r.body) as Map<String, Object?>;
            } else {
              deleted.add(id);
            }
            return http.Response('{}', 200);
          }
          if (path == '/api/shelves') asked = r.url.queryParameters;
          return http.Response(
            jsonEncode(switch (path) {
              '/api/capabilities' => {
                  'features': ['shelf_sync', if (smart) 'smart_shelves'],
                },
              '/api/deletions' => const <Object>[],
              _ => {
                  'server_now': _now,
                  for (final k in ['books', 'copies', 'loans', 'photos', 'entries'])
                    k: const <Object>[],
                  'shelves': shelves,
                },
            }),
            200,
          );
        }),
      );
}

Map<String, Object?> _shelf(String id, {String at = _now, Object? rules = _absent}) =>
    {
      'id': id,
      'name': 'From the server',
      'sort_order': 0,
      'book_ids': const <String>[],
      'updated_at': at,
      'personal': true,
      'owner_id': 'me',
      if (rules != _absent) 'rules': rules,
    };
const _absent = Object();

void main() {
  late Directory dir;
  late LibraryRepository repo;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('vellum_smart_sync');
    repo = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dir);
  });
  tearDown(() async {
    await repo.db.close();
    dir.deleteSync(recursive: true);
  });

  Future<Shelf> only() => repo.db.select(repo.db.shelves).getSingle();

  test('rules arrive as they are, even ones this version can\'t read',
      () async {
    final server = _Server(smart: true, shelves: [_shelf('s', rules: _json)]);
    await SyncService(repo).pull(server.client);
    final shelf = await only();
    expect(shelf.rules, _json);
    expect(shelf.isPersonal, isTrue);
    expect(shelf.needsPush, isFalse);
    expect(server.asked!['smart'], '1',
        reason: 'the server only lists them to an app that asks');

    // And go back the same after a rename here.
    await repo.renameShelf('s', 'Renamed');
    await SyncService(repo).push(server.client);
    expect(server.put['s']!['rules'], _json);
    expect(server.put['s']!['name'], 'Renamed');
    expect(server.put['s']!['personal'], isTrue);
    expect(server.put['s']!['book_ids'], isEmpty);
  });

  test('a shelf filled by hand says that it is', () async {
    final id = await repo.createShelf('Mine');
    final server = _Server(smart: true);
    await SyncService(repo).push(server.client);
    expect(server.put[id], containsPair('rules', null));
  });

  test('an older server is not given a smart shelf, and gets it once updated',
      () async {
    final smart = await repo.createShelf('Lent',
        rules: const SmartRules(rules: [SmartRule.flag(RuleKind.onLoan)]));
    final byHand = await repo.createShelf('Mine');

    final old = _Server(smart: false);
    final report = await SyncService(repo).sync(old.client);
    expect(old.put.keys, [byHand]);
    expect(report.issues, isEmpty);
    Future<Shelf> shelf() => (repo.db.select(repo.db.shelves)
          ..where((s) => s.id.equals(smart)))
        .getSingle();
    expect((await shelf()).needsPush, isTrue, reason: 'still waiting');
    expect((await shelf()).isSmart, isTrue);

    final updated = _Server(smart: true);
    await SyncService(repo).sync(updated.client);
    expect(updated.put.keys, [smart]);
    expect((await shelf()).needsPush, isFalse);
  });

  // A server put back from an old copy, or one a third device filled.
  test('a server that knows no rules can\'t empty a smart shelf', () async {
    final id = await repo.createShelf('Lent',
        rules: const SmartRules(rules: [SmartRule.flag(RuleKind.onLoan)]));
    await SyncService(repo)
        .pull(_Server(smart: false, shelves: [_shelf(id)]).client);
    final shelf = await only();
    expect(shelf.isSmart, isTrue);
    expect(shelf.name, 'Lent');
    expect(shelf.needsPush, isTrue);
  });

  test('an ordinary shelf from an older server is an ordinary shelf', () async {
    await SyncService(repo)
        .pull(_Server(smart: false, shelves: [_shelf('s')]).client);
    expect((await only()).isSmart, isFalse);
  });

  // The server lists every smart shelf each time, whatever the cursor.
  test('one that hasn\'t changed is not taken again', () async {
    await repo.db.into(repo.db.shelves).insert(ShelvesCompanion.insert(
          id: 's',
          name: 'Newer here',
          rules: const Value(_json),
          updatedAt: Value(DateTime.utc(2031)),
        ));
    final report = await SyncService(repo).pull(
        _Server(smart: true, shelves: [_shelf('s', rules: _json)]).client);
    expect(report.pulled, 0);
    expect((await only()).name, 'Newer here');
  });

  test('deleting one reaches the server', () async {
    final id = await repo.createShelf('Lent', rules: const SmartRules(limit: 5));
    await repo.deleteShelf(id);
    final server = _Server(smart: true);
    await SyncService(repo).push(server.client);
    expect(server.deleted, [id]);
    expect(server.put, isEmpty);
  });

  test('"Remove every book from this device" empties it and nothing else',
      () async {
    await repo.createCustomBook(title: 'Dune');
    await repo.createShelf('Newest', rules: const SmartRules(limit: 5));
    Future<int> count() async => (await repo.queries
            .watchLibrary(rules: (await only()).smartRules)
            .first)
        .entries
        .length;
    expect(await count(), 1);
    await repo.trash.clearLibrary();
    expect(await count(), 0);
    expect((await only()).isSmart, isTrue);
    await repo.trash.restoreCleared();
    expect(await count(), 1);
  });
}
