// Undo and redo in a room, below the editor: every row back as it was, copies
// with their loans and photos, and what a sync may have done in between.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/physical/bookcase_template.dart';
import 'package:vellum/physical/room_history.dart';
import 'package:vellum/physical/room_prop.dart';
import 'package:vellum/server/server_client.dart';
import 'package:vellum/server/sync_service.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late VellumDatabase db;
  late String env;
  late RoomHistory history;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('vellum_room_history');
    db = VellumDatabase(NativeDatabase.memory());
    repo = await LibraryRepository.forTesting(db, dir);
    for (var i = 0; i < 4; i++) {
      await db.into(db.books).insert(BooksCompanion.insert(
            id: 'b$i',
            title: 'Book $i',
            pageCount: const Value(400),
            needsPush: const Value(false),
          ));
    }
    env = await repo.layout.createEnvironment('Study');
    history = repo.layout.openHistory(env);
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  /// Every row a room's history answers for, as text.
  Future<String> room() async {
    final out = StringBuffer();
    for (final (table, but) in [
      ('physical_shelves', const <String>{}),
      ('room_props', const <String>{}),
      ('book_placements', const <String>{}),
      ('physical_copies', const {'needs_push'}),
      ('loans', const {'needs_push'}),
      ('copy_photos', const {'needs_push'}),
    ]) {
      for (final row in await db
          .customSelect('SELECT * FROM $table ORDER BY id')
          .get()) {
        out.writeln('$table ${{...row.data}..removeWhere((k, _) => but.contains(k))}');
      }
    }
    final look = await repo.layout.environment(env);
    out.writeln('${look!.wallColor} ${look.floorColor} ${look.roomSurfaces}');
    return '$out';
  }

  Future<BookPlacement> placementOf(String book) async =>
      (await repo.layout.watchPlacedBooks(env, withTrashed: true).first)
          .firstWhere((pb) => pb.book.id == book)
          .placement;

  /// As a sync does it, when the book was deleted on another device.
  Future<void> deleteBook(String id) async => repo.deleteBook(
      await (db.select(db.books)..where((b) => b.id.equals(id))).getSingle(),
      recordTombstone: false);

  Future<List<LocalDeletion>> tombstones() => db.select(db.localDeletions).get();

  Future<void> remove(String book) => repo.layout.recordStep(env, () async {
        await repo.layout.removePlacement(await placementOf(book));
        await repo.layout.settleRoom(env);
      });

  /// A shelf at 1 m with b0 lying on it, b1 lying on b0, and an ornament.
  Future<void> furnish() async {
    await repo.layout.addShelf(env, x1: 0, y1: 1, x2: 2, y2: 1);
    await repo.layout.placeBook(env, 'b0', x: 0.1, y: 1);
    await repo.layout.placeBook(env, 'b1', x: 0.1, y: 1.0222);
    for (final book in ['b0', 'b1']) {
      await repo.layout
          .updatePlacement((await placementOf(book)).id, rotation: 90);
    }
    await repo.layout.settleRoom(env);
    await repo.layout.addProp(env, kind: PropKind.vase, x: 1, y: 1);
  }

  test('every kind of change goes back, and forward again', () async {
    await furnish();
    final layout = repo.layout;
    final shelf = (await layout.watchShelves(env).first).single.id;
    final vase = (await layout.watchProps(env).first).single.id;
    late String group;
    final changes = <String, Future<void> Function()>{
      'move': () async => layout
          .updatePlacement((await placementOf('b1')).id, x: 0.7, y: 1.3),
      'resize': () async => layout.updatePlacement((await placementOf('b0')).id,
          widthOverride: const Value(0.05), format: const Value('a4')),
      'add books': () => layout.placeBooks(env, [
            (bookId: 'b2', x: 0.5, y: 1),
            (bookId: 'b3', x: 0.6, y: 1),
          ]),
      'remove a book': () async =>
          layout.removePlacement(await placementOf('b0')),
      'gravity': () => layout.settleRoom(env),
      'add a bookcase': () async => group = await layout.addBookcase(env,
          bookcaseSegments(style: BookcaseStyle.low, x: 3, y: 0.1)),
      'move a bookcase': () => layout.moveGroup(group, const Offset(0.5, 0)),
      'unlock': () => layout.setAnchored(env, [shelf], anchored: false),
      'ungroup': () => layout.ungroup(group),
      'group': () => layout.groupShelves(env, [shelf]),
      'edit a shelf': () =>
          layout.updateShelf(shelf, x2: 1.5, label: const Value('Poetry')),
      'move an ornament': () => layout.moveProp(vase, x: 0.9, y: 1),
      'ornament in front': () => layout.setPropInFront(vase, true),
      'remove an ornament': () => layout.deleteProp(vase),
      'add an ornament': () =>
          layout.addProp(env, kind: PropKind.clock, x: 0.3, y: 1),
      'wall colour': () =>
          layout.updateRoomLook(env, wallColor: const Value(0xFFBFC9BA)),
      'surfaces': () => layout.updateRoomLook(env, surfaces: false),
      'delete a shelf': () => layout.deleteShelf(shelf),
    };
    final states = [await room()];
    for (final change in changes.values) {
      await layout.recordStep(env, change);
      states.add(await room());
    }
    final names = changes.keys.toList();
    for (var i = names.length - 1; i >= 0; i--) {
      expect(await layout.undo(env), isTrue, reason: names[i]);
      expect(await room(), states[i], reason: 'undo ${names[i]}');
    }
    expect(history.canUndo, isFalse);
    expect(await layout.undo(env), isFalse);
    for (var i = 0; i < names.length; i++) {
      expect(await layout.redo(env), isTrue, reason: names[i]);
      expect(await room(), states[i + 1], reason: 'redo ${names[i]}');
    }
    expect(history.canRedo, isFalse);
  });

  test('a step is everything it did, steps within it included', () async {
    await furnish();
    final before = await room();
    await repo.layout.recordStep(env, () async {
      await repo.layout.recordStep(
          env, () => repo.layout.addShelf(env, x1: 0, y1: 2, x2: 1, y2: 2));
      await repo.layout.placeBook(env, 'b2', x: 0, y: 2);
      await repo.layout.updateRoomLook(env, floorColor: const Value(1));
    });
    await repo.layout.undo(env);
    expect(await room(), before);
    expect(history.canUndo, isFalse);
  });

  test('a step that throws leaves the room and the history alone', () async {
    await furnish();
    await repo.layout
        .recordStep(env, () => repo.layout.updateRoomLook(env, surfaces: false));
    await repo.layout.undo(env);
    final before = await room();
    await expectLater(
      repo.layout.recordStep(env, () async {
        await repo.layout.removePlacement(await placementOf('b0'));
        throw StateError('no');
      }),
      throwsStateError,
    );
    expect(await room(), before);
    expect((history.canUndo, history.canRedo), (false, true));
  });

  test('what changes nothing is no step, and keeps the way forward', () async {
    await furnish();
    await remove('b1');
    await repo.layout.undo(env);
    await repo.layout.recordStep(env, () => repo.layout.settleRoom(env));
    expect((history.canUndo, history.canRedo), (false, true));
    await remove('b0');
    expect((history.canUndo, history.canRedo), (true, false));
  });

  test('steps asked for at once each stay their own', () async {
    await furnish();
    final before = await room();
    await Future.wait([
      remove('b1'),
      repo.layout.recordStep(
          env, () => repo.layout.addShelf(env, x1: 0, y1: 2, x2: 1, y2: 2)),
      repo.layout.undo(env),
      repo.layout.undo(env),
    ]);
    expect(await room(), before);
    expect((history.canUndo, history.canRedo), (false, true));
  });

  test('closing the room ends its history', () async {
    await remove('b0').catchError((_) {});
    repo.layout.openHistory(env); // the same room, opened again on top
    repo.layout.closeHistory(env);
    await repo.layout.recordStep(
        env, () => repo.layout.addShelf(env, x1: 0, y1: 2, x2: 1, y2: 2));
    expect(history.canUndo, isTrue);
    repo.layout.closeHistory(env);
    expect(await repo.layout.undo(env), isFalse);
    // Without an open room a step still runs.
    await repo.layout.recordStep(
        env, () => repo.layout.addShelf(env, x1: 0, y1: 3, x2: 1, y2: 3));
    expect(await repo.layout.watchShelves(env).first, hasLength(2));
  });

  group('a removed copy', () {
    late String copyId;
    late File photo;

    setUp(() async {
      await furnish();
      copyId = (await placementOf('b0')).copyId;
      await repo.lendCopy(copyId, 'Ana', notes: 'until May');
      final source = File(p.join(dir.path, 'shot.jpg'))
        ..writeAsBytesSync([1, 2, 3]);
      await repo.copyPhotos.addPhoto(copyId, source.path, caption: 'a tear');
      photo = repo.copyPhotos
          .fileOf((await repo.copyPhotos.photosOf(copyId)).single);
    });

    test('comes back as the same copy, loans and photos with it', () async {
      final before = await room();
      await remove('b0');
      expect(await db.select(db.loans).get(), isEmpty);
      expect((await tombstones()).single.bookId, copyId);

      await repo.layout.undo(env);
      expect(await room(), before);
      expect(await tombstones(), isEmpty, reason: 'nothing left to delete');
      expect(photo.readAsBytesSync(), [1, 2, 3]);

      await repo.layout.redo(env);
      expect((await tombstones()).single.bookId, copyId);
      await repo.layout.undo(env);
      expect(await room(), before);
      expect(photo.existsSync(), isTrue);
    });

    test('takes its photo files along once nothing can bring it back',
        () async {
      await remove('b0');
      expect(photo.existsSync(), isTrue);
      repo.layout.closeHistory(env);
      for (var i = 0; i < 50 && photo.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(photo.existsSync(), isFalse);
    });

    test('outside a room its photo files go at once', () async {
      await repo.layout.removePlacement(await placementOf('b0'));
      expect(photo.existsSync(), isFalse);
    });

    test('keeps its photo files when the room closes after an undo', () async {
      await remove('b0');
      await repo.layout.undo(env);
      repo.layout.closeHistory(env);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(photo.existsSync(), isTrue);
    });

    test('comes back without a photo whose file was cleared away', () async {
      await remove('b0');
      photo.deleteSync();
      await repo.layout.undo(env);
      expect(await db.select(db.copyPhotos).get(), isEmpty);
      expect(await db.select(db.loans).get(), hasLength(1));
    });

    test('is not brought back when its book was deleted meanwhile', () async {
      await remove('b0');
      await deleteBook('b0');
      await repo.layout.undo(env);
      expect(await repo.layout.watchPlacedBooks(env).first, hasLength(1));
      expect(
          await (db.select(db.physicalCopies)
                ..where((c) => c.id.equals(copyId)))
              .get(),
          isEmpty);
      // b1 lay on it. It is not put back up in the air.
      expect((await placementOf('b1')).y, 1);
    });

    test('comes back hidden when its book is in the trash', () async {
      await remove('b0');
      await repo.trashBook('b0');
      await repo.layout.undo(env);
      expect(await repo.layout.watchPlacedBooks(env).first, hasLength(1));
      expect((await placementOf('b0')).copyId, copyId);
    });
  });

  test('a book deleted meanwhile is left out of undoing a move', () async {
    await furnish();
    await repo.layout.recordStep(env, () async {
      await repo.layout
          .updatePlacement((await placementOf('b0')).id, x: 0.8);
      await repo.layout
          .updatePlacement((await placementOf('b1')).id, x: 1.4, y: 1);
    });
    await deleteBook('b0');
    expect(await repo.layout.undo(env), isTrue);
    final left = await repo.layout.watchPlacedBooks(env).first;
    expect(left.single.book.id, 'b1');
    expect((left.single.placement.x, left.single.placement.y), (0.1, 1));
  });

  test('a step with nothing left to take back is passed over', () async {
    await furnish();
    await repo.layout.recordStep(
        env, () => repo.layout.addShelf(env, x1: 0, y1: 2, x2: 1, y2: 2));
    await repo.layout
        .recordStep(env, () => repo.layout.placeBook(env, 'b2', x: 0.6, y: 1));
    await repo.deletePhysicalCopy((await placementOf('b2')).copyId,
        recordTombstone: false);
    expect(await repo.layout.undo(env), isTrue);
    expect(await repo.layout.watchShelves(env).first, hasLength(1),
        reason: 'the added shelf, the step before');
    expect(history.canUndo, isFalse);
  });

  group('with a server', () {
    late _Server server;
    late VellumServerClient client;
    late SyncService sync;

    setUp(() async {
      await furnish();
      server = _Server();
      client = VellumServerClient(
          baseUrl: 'http://test', token: 't', httpClient: MockClient(server.call));
      sync = SyncService(repo);
    });

    Future<String> lentCopy() async {
      final copyId = (await placementOf('b0')).copyId;
      await repo.lendCopy(copyId, 'Ana');
      await sync.push(client);
      expect(server.rows['copies'], contains(copyId));
      return copyId;
    }

    test('a removal not sent yet is never sent once undone', () async {
      final copyId = await lentCopy();
      await remove('b0');
      await repo.layout.undo(env);
      await sync.push(client);
      expect(server.deleted, isEmpty);
      expect(server.rows['copies'], contains(copyId));
    });

    test('a removal the server has already heard of is taken back there too',
        () async {
      final copyId = await lentCopy();
      await remove('b0');
      await sync.push(client);
      expect(server.deleted, {copyId});
      expect(server.rows['loans'], isEmpty);

      await repo.layout.undo(env);
      // A pull first: the server's own tombstone must not take it away again.
      await sync.pull(client);
      expect((await placementOf('b0')).copyId, copyId);
      await sync.push(client);
      expect(server.rows['copies'], contains(copyId));
      expect(server.rows['loans']!.values.single['borrower'], 'Ana');
      expect(server.deleted, isEmpty);
      await sync.pull(client);
      expect((await placementOf('b0')).copyId, copyId);
      expect(await db.select(db.loans).get(), hasLength(1));
    });
  });

  test('writes that belong together are one step, however many', () async {
    final layout = repo.layout;
    final prop = await layout.addProp(env, kind: PropKind.plant, x: 0, y: 0);
    final start = await room();
    Future<void> slide(Object token, List<double> to) async {
      for (final x in to) {
        await layout.recordStep(
            env, () => layout.moveProp(prop, x: x, y: 0), joining: token);
      }
    }

    await slide(Object(), [0.1, 0.2, 0.3]);
    final first = await room();
    await slide(Object(), [0.4, 0.5]);
    final second = await room();
    // There and back again is nothing to undo.
    await slide(Object(), [0.9, 0.5]);

    await layout.undo(env);
    expect(await room(), first);
    await layout.undo(env);
    expect(await room(), start);
    expect(history.canUndo, isFalse);
    await layout.redo(env);
    await layout.redo(env);
    expect(await room(), second);
  });
}

/// The part of the server this needs: copies and loans kept by id, a tombstone
/// per deleted copy, and a push of a deleted id bringing it back.
class _Server {
  final rows = {
    'copies': <String, Map<String, Object?>>{},
    'loans': <String, Map<String, Object?>>{},
  };
  final deleted = <String>{};

  Future<http.Response> call(http.Request request) async {
    final parts = request.url.pathSegments; // api, copies, <id>
    http.Response json(Object? body) => http.Response(jsonEncode(body), 200);
    const now = '2024-06-01 00:00:00';
    if (request.method == 'GET') {
      return switch (parts.last) {
        'deletions' => json([
            if ({null, 'copy'}.contains(request.url.queryParameters['kind']))
              for (final id in deleted)
                {'book_id': id, 'deleted_at': now, 'kind': 'copy'},
          ]),
        'books' || 'shelves' => json({'server_now': now, parts.last: []}),
        'copies' || 'loans' => json({
            'server_now': now,
            parts.last: rows[parts.last]!.values.toList(),
          }),
        _ => http.Response('{}', 404),
      };
    }
    final table = rows[parts[1]];
    if (table == null) return http.Response('{}', 404);
    final id = parts[2];
    if (request.method == 'DELETE') {
      if (table.remove(id) == null) return http.Response('{}', 404);
      rows['loans']!.removeWhere((_, loan) => loan['copy_id'] == id);
      deleted.add(id);
      return json({});
    }
    deleted.remove(id);
    table[id] = {
      ...jsonDecode(request.body) as Map<String, Object?>,
      'id': id,
      'updated_at': now,
    };
    return json(table[id]);
  }
}
