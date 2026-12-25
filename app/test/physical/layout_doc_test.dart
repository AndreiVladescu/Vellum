// The `layout_doc` v1 document (plan 5 #47).
//
// Two properties are worth more than the round trip itself: the document must
// carry **no book metadata** (that is what makes the console's room view safe
// by construction), and applying one must be **idempotent and subtractive** —
// a book someone else took off the shelf has to actually disappear here.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/physical/bookcase_template.dart';
import 'package:vellum/physical/layout_doc.dart';
import 'package:vellum/physical/publish_room.dart';
import 'package:vellum/physical/room_measure.dart';
import 'package:vellum/physical/room_prop.dart';
import 'package:vellum/server/connection_store.dart';
import 'package:vellum/server/server_client.dart';

class _Connection extends Fake implements ServerConnection {
  _Connection(this.client);

  @override
  final VellumServerClient client;
}

void main() {
  late Directory dir;
  late LibraryRepository repo;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('vellum_layout_doc');
    repo = await LibraryRepository.forTesting(
      VellumDatabase(NativeDatabase.memory()),
      dir,
    );
  });

  tearDown(() async {
    await repo.db.close();
    dir.deleteSync(recursive: true);
  });

  /// A room with one shelf and [books] placed on it. Returns the environment id.
  Future<String> seedRoom({int books = 2, String name = 'Living room'}) async {
    final envId = await repo.layout.createEnvironment(name);
    await repo.layout
        .addShelf(envId, x1: 0, y1: 1.0, x2: 2.0, y2: 1.0, label: 'Shelf 1');
    for (var i = 0; i < books; i++) {
      final bookId = await repo.createCustomBook(
        title: 'Book $i',
        author: 'Author $i',
      );
      await repo.layout.placeBook(envId, bookId, x: 0.1 * i, y: 1.0);
    }
    return envId;
  }

  Future<Map<String, dynamic>> docFor(String envId) async {
    final env = await repo.layout.environment(envId);
    return buildLayoutDoc(
      environment: env!,
      shelves: await repo.layout.watchShelves(envId).first,
      placed: await repo.layout.watchPlacedBooks(envId).first,
      props: await repo.layout.watchProps(envId).first,
    );
  }

  test('the document carries geometry and nothing else', () async {
    // The security property: a viewer who may not see a book learns nothing
    // about it from the room, because there is nothing in the document to
    // learn. Redaction is structural, not a filter someone has to remember.
    final envId = await seedRoom();
    final doc = await docFor(envId);
    final json = jsonEncode(doc);

    expect(json, isNot(contains('Book 0')));
    expect(json, isNot(contains('Author 0')));
    expect(json, isNot(contains('cover')));
    expect(json, isNot(contains('isbn')));
    // The room's own name is not a secret — it's what you chose to publish.
    expect(doc['environment']['name'], 'Living room');

    final placement = (doc['placements'] as List).first as Map;
    expect(placement.keys.toSet(), {
      'id',
      'copy_id',
      'book_id',
      'x',
      'y',
      'rotation',
      'width_m',
      'height_m',
    });
  });

  test('sizes are resolved at publish time, not left to the viewer', () async {
    // A viewer who can't read a book's page count still has to draw its spine
    // at the right thickness.
    final envId = await repo.layout.createEnvironment('Study');
    final bookId = await repo.createCustomBook(title: 'Thick');
    await repo.updateBookDetails(bookId, title: 'Thick', pageCount: 900);
    await repo.layout.placeBook(envId, bookId, x: 0, y: 0);

    final doc = await docFor(envId);
    final placement = (doc['placements'] as List).single as Map;
    expect(placement['width_m'], greaterThan(0.04),
        reason: '900 pages is a fat book');
    expect(placement['height_m'], greaterThan(0.1));
  });

  test('a document round-trips onto a blank device with identical geometry',
      () async {
    final envId = await seedRoom(books: 3);
    final doc = await docFor(envId);
    final originalShelves = await repo.layout.watchShelves(envId).first;
    final originalPlaced = await repo.layout.watchPlacedBooks(envId).first;

    // A second, empty library that already has the books (they sync
    // separately) but not the room.
    final otherDir = Directory.systemTemp.createTempSync('vellum_layout_other');
    final other = await LibraryRepository.forTesting(
      VellumDatabase(NativeDatabase.memory()),
      otherDir,
    );
    for (final pb in originalPlaced) {
      await other.db.into(other.db.books).insert(
            BooksCompanion.insert(id: pb.book.id, title: pb.book.title),
          );
    }

    final skipped = await applyLayoutDoc(
      other.db,
      parseLayoutDoc(doc),
      revision: 4,
    );
    expect(skipped, 0);

    final appliedShelves = await other.layout.watchShelves(envId).first;
    expect(appliedShelves.length, originalShelves.length);
    expect(appliedShelves.single.label, 'Shelf 1');
    expect(appliedShelves.single.y1, 1.0);

    final appliedPlaced = await other.layout.watchPlacedBooks(envId).first;
    expect(appliedPlaced.length, 3);
    expect(
      appliedPlaced.map((p) => p.placement.x).toList()..sort(),
      originalPlaced.map((p) => p.placement.x).toList()..sort(),
    );
    // And the room is recorded as level with the server, not dirty.
    final env = await other.layout.environment(envId);
    expect(env!.serverRevision, 4);
    expect(env.needsPublish, isFalse);

    await other.db.close();
    otherDir.deleteSync(recursive: true);
  });

  test('applying twice changes nothing the second time', () async {
    final envId = await seedRoom(books: 2);
    final doc = await docFor(envId);
    final parsed = parseLayoutDoc(doc);

    await applyLayoutDoc(repo.db, parsed, revision: 1);
    final after1 = await repo.layout.watchPlacedBooks(envId).first;
    await applyLayoutDoc(repo.db, parsed, revision: 1);
    final after2 = await repo.layout.watchPlacedBooks(envId).first;

    expect(after2.length, after1.length);
    expect(
      after2.map((p) => p.placement.id).toSet(),
      after1.map((p) => p.placement.id).toSet(),
    );
  });

  test('a trashed book is not published, and a fetch keeps its place',
      () async {
    final envId = await seedRoom(books: 2);
    final gone = (await repo.layout.watchPlacedBooks(envId).first).first;
    await repo.trashBook(gone.book.id);
    final doc = await docFor(envId);
    expect(jsonEncode(doc), isNot(contains(gone.book.id)));

    // Fetching that same room back must not cost the book its place.
    await applyLayoutDoc(repo.db, parseLayoutDoc(doc), revision: 1);
    expect(await repo.layout.watchPlacedBooks(envId).first, hasLength(1));
    await repo.restoreBook(gone.book.id);
    final back = await repo.layout.watchPlacedBooks(envId).first;
    expect({for (final pb in back) pb.placement.id},
        contains(gone.placement.id));
  });

  test('a book removed from the published room disappears locally', () async {
    // The subtractive half: without it, a fetch could only ever add, and a
    // shelf someone tidied would keep its ghosts forever.
    final envId = await seedRoom(books: 3);
    final full = parseLayoutDoc(await docFor(envId));

    final trimmed = ParsedLayout(
      environmentId: full.environmentId,
      name: full.name,
      shelves: full.shelves,
      placements: full.placements.take(1).toList(),
    );
    await applyLayoutDoc(repo.db, trimmed, revision: 2);

    expect((await repo.layout.watchPlacedBooks(envId).first).length, 1);
  });

  test('furniture survives a publish and fetch as furniture', () async {
    // Without the kind in the document, a side panel comes back as a shelf on
    // the other device — and books settle on it, which is exactly what
    // `holdsBooks` exists to prevent.
    final envId = await repo.layout.createEnvironment('Study');
    await repo.layout.addShelf(envId,
        x1: 0, y1: 0, x2: 0, y2: 2.0, label: 'Left side',
        kind: ShelfKind.panel);
    await repo.layout
        .addShelf(envId, x1: 0, y1: 1.0, x2: 0.9, y2: 1.0, kind: ShelfKind.shelf);

    // Applied on a *blank* device: on the publishing device the rows already
    // exist and the upsert leaves `kind` alone, which hides the bug entirely.
    final parsed = parseLayoutDoc(await docFor(envId));
    final otherDir = Directory.systemTemp.createTempSync('vellum_layout_kind');
    final other = await LibraryRepository.forTesting(
      VellumDatabase(NativeDatabase.memory()),
      otherDir,
    );
    addTearDown(() async {
      await other.db.close();
      otherDir.deleteSync(recursive: true);
    });
    await applyLayoutDoc(other.db, parsed, revision: 1);

    final shelves = await other.layout.watchShelves(envId).first;
    final kinds = {
      for (final s in shelves) s.label ?? 'unlabelled': ShelfKind.parse(s.kind),
    };
    expect(kinds['Left side'], ShelfKind.panel);
    expect(kinds['unlabelled'], ShelfKind.shelf);
  });

  test('a shelf removed from the published room goes too', () async {
    final envId = await seedRoom(books: 0);
    final full = parseLayoutDoc(await docFor(envId));
    await applyLayoutDoc(
      repo.db,
      ParsedLayout(
        environmentId: full.environmentId,
        name: full.name,
        shelves: const [],
        placements: const [],
      ),
      revision: 2,
    );
    expect(await repo.layout.watchShelves(envId).first, isEmpty);
  });

  test('a placement for a book this device does not have is reported, not lost',
      () async {
    // "3 books aren't here yet" is the difference between a bug report and a
    // sync — silently dropping them would look like data loss.
    final envId = await seedRoom(books: 1);
    final doc = await docFor(envId);
    final parsed = parseLayoutDoc(doc);
    final withGhost = ParsedLayout(
      environmentId: parsed.environmentId,
      name: parsed.name,
      shelves: parsed.shelves,
      placements: [
        ...parsed.placements,
        const ParsedPlacement(
          id: 'ghost',
          copyId: 'ghost-copy',
          bookId: 'a-book-that-never-synced',
          x: 1,
          y: 1,
          rotation: 0,
          widthM: 0.02,
          heightM: 0.2,
        ),
      ],
    );

    final skipped = await applyLayoutDoc(repo.db, withGhost, revision: 3);
    expect(skipped, 1);
    expect((await repo.layout.watchPlacedBooks(envId).first).length, 1);
  });

  test('a fetch does not clear a local copy\'s pending push', () async {
    // The silent-loss path: place a book (the copy is dirty and waiting to
    // sync), then fetch the room — e.g. after taking "theirs" on a 409. If the
    // fetch cleared needsPush, that copy would never reach the server, and the
    // published document would point at a copy_id nobody else can resolve.
    final envId = await seedRoom(books: 1);
    final placed = (await repo.layout.watchPlacedBooks(envId).first).single;
    final copyId = placed.placement.copyId;
    final before = await (repo.db.select(repo.db.physicalCopies)
          ..where((c) => c.id.equals(copyId)))
        .getSingle();
    expect(before.needsPush, isTrue, reason: 'a locally placed copy is dirty');

    await applyLayoutDoc(
      repo.db,
      parseLayoutDoc(await docFor(envId)),
      revision: 2,
    );

    final after = await (repo.db.select(repo.db.physicalCopies)
          ..where((c) => c.id.equals(copyId)))
        .getSingle();
    expect(after.needsPush, isTrue,
        reason: 'the fetch must not swallow a pending push');
  });

  test('a copy minted by a fetch is not marked for push', () async {
    // It came *from* the server; pushing it straight back is the trap #17's
    // series pull hit.
    final bookId = await repo.createCustomBook(title: 'Elsewhere');
    await applyLayoutDoc(
      repo.db,
      ParsedLayout(
        environmentId: 'env-1',
        name: 'Fetched',
        shelves: const [],
        placements: [
          ParsedPlacement(
            id: 'p1',
            copyId: 'copy-from-server',
            bookId: bookId,
            x: 0,
            y: 0,
            rotation: 0,
            widthM: 0.02,
            heightM: 0.2,
          ),
        ],
      ),
      revision: 1,
    );
    final copy = await (repo.db.select(repo.db.physicalCopies)
          ..where((c) => c.id.equals('copy-from-server')))
        .getSingle();
    expect(copy.needsPush, isFalse);
  });

  test('a bookcase arrives as one', () async {
    final envId = await seedRoom(books: 0);
    await repo.layout.addBookcase(
        envId, bookcaseSegments(style: BookcaseStyle.low, x: 3, y: 0));
    final groups = {
      for (final s in await repo.layout.watchShelves(envId).first)
        s.id: s.groupId,
    };
    expect(groups.values.nonNulls, hasLength(5));

    final other = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()), dir);
    addTearDown(other.db.close);
    // Through JSON, as it travels.
    final doc =
        jsonDecode(jsonEncode(await docFor(envId))) as Map<String, dynamic>;
    await applyLayoutDoc(other.db, parseLayoutDoc(doc), revision: 1);
    expect({
      for (final s in await other.layout.watchShelves(envId).first)
        s.id: s.groupId,
    }, groups);

    // A room published before that says nothing about it, which is no
    // reason to take this device's bookcase apart.
    for (final shelf in doc['shelves'] as List) {
      (shelf as Map).remove('group_id');
    }
    await applyLayoutDoc(repo.db, parseLayoutDoc(doc), revision: 1);
    expect({
      for (final s in await repo.layout.watchShelves(envId).first)
        s.id: s.groupId,
    }, groups);
  });

  test('a fetched book still follows its page count', () async {
    final envId = await seedRoom(books: 2);
    final placed = await repo.layout.watchPlacedBooks(envId).first;
    // One was measured by hand.
    await repo.layout.updatePlacement(placed.last.placement.id,
        widthOverride: const Value(0.05));
    await applyLayoutDoc(repo.db, parseLayoutDoc(await docFor(envId)),
        revision: 1);
    final after = {
      for (final pb in await repo.layout.watchPlacedBooks(envId).first)
        pb.placement.id: pb.placement,
    };
    expect(after[placed.first.placement.id]!.widthOverride, isNull);
    expect(after[placed.first.placement.id]!.heightOverride, isNull);
    expect(after[placed.last.placement.id]!.widthOverride, 0.05);
  });

  test('taking theirs brings back a copy removed here, for good', () async {
    final envId = await seedRoom(books: 1);
    final doc = await docFor(envId);
    final placed = (await repo.layout.watchPlacedBooks(envId).first).single;
    final copyId = placed.placement.copyId;
    await repo.layout.removePlacement(placed.placement);
    await applyLayoutDoc(repo.db, parseLayoutDoc(doc), revision: 2);

    expect(await repo.db.select(repo.db.localDeletions).get(), isEmpty,
        reason: 'the next sync would delete it on the server, and then here');
    final copy = await (repo.db.select(repo.db.physicalCopies)
          ..where((c) => c.id.equals(copyId)))
        .getSingle();
    expect(copy.needsPush, isTrue);
  });

  testWidgets('a change made while the room is being sent is not forgotten',
      (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Builder(builder: (c) {
        context = c;
        return const SizedBox();
      }),
    ));
    await tester.runAsync(() async {
      final envId = await seedRoom(books: 1);
      Future<void> Function() during = () async {};
      final publisher = RoomPublisher(
        repository: repo,
        connection: _Connection(VellumServerClient(
          baseUrl: 'http://server',
          httpClient: MockClient((request) async {
            await during();
            return http.Response(
                jsonEncode({'id': envId, 'name': 'Living room', 'revision': 4}),
                200,
                headers: {'content-type': 'application/json'});
          }),
        )),
      );
      Future<bool> dirtyAfterPublishing() async {
        // ignore: use_build_context_synchronously
        await publisher.publish(
            context, (await repo.layout.environment(envId))!);
        final env = (await repo.layout.environment(envId))!;
        expect(env.serverRevision, 4);
        return env.needsPublish;
      }

      expect(await dirtyAfterPublishing(), isFalse);
      final placed = await repo.layout.watchPlacedBooks(envId).first;
      during = () =>
          repo.layout.updatePlacement(placed.single.placement.id, x: 0.7);
      expect(await dirtyAfterPublishing(), isTrue);
    });
  });

  group('parsing', () {
    test('refuses a document from a newer app', () {
      expect(
        () => parseLayoutDoc({
          'doc': 'vellum.layout',
          'version': 99,
          'environment': {'id': 'x', 'name': 'y'},
        }),
        throwsA(isA<LayoutDocException>()),
      );
    });

    test('refuses something that is not a room document', () {
      expect(
        () => parseLayoutDoc({'doc': 'something.else', 'version': 1}),
        throwsA(isA<LayoutDocException>()),
      );
      expect(
        () => parseLayoutDoc({'doc': 'vellum.layout', 'version': 1}),
        throwsA(isA<LayoutDocException>()),
      );
    });

    test('tolerates a document with no shelves or placements', () {
      final parsed = parseLayoutDoc({
        'doc': 'vellum.layout',
        'version': 1,
        'environment': {'id': 'x', 'name': 'Empty room'},
      });
      expect(parsed.shelves, isEmpty);
      expect(parsed.placements, isEmpty);
      expect(parsed.name, 'Empty room');
    });
  });

  group('dirty tracking', () {
    test('editing a room marks it as needing a publish', () async {
      final envId = await seedRoom(books: 1);
      await repo.layout.markPublished(envId, 1);
      expect((await repo.layout.environment(envId))!.needsPublish, isFalse);

      final placed = await repo.layout.watchPlacedBooks(envId).first;
      await repo.layout.updatePlacement(placed.single.placement.id, x: 0.5);
      expect((await repo.layout.environment(envId))!.needsPublish, isTrue);
    });

    test('a shelf edit marks the room too', () async {
      final envId = await seedRoom(books: 0);
      await repo.layout.markPublished(envId, 1);
      final shelf = (await repo.layout.watchShelves(envId).first).single;
      await repo.layout.updateShelf(shelf.id, y1: 1.4, y2: 1.4);
      expect((await repo.layout.environment(envId))!.needsPublish, isTrue);
    });

    test('and the list of rooms hears of it', () async {
      final envId = await seedRoom(books: 1);
      final prop = await repo.layout
          .addProp(envId, kind: PropKind.plant, x: 1, y: 1);
      final book = (await repo.layout.watchPlacedBooks(envId).first).single;
      final shelf = (await repo.layout.watchShelves(envId).first).single;
      final heard = <bool>[];
      final sub = repo.layout
          .watchEnvironments()
          .listen((all) => heard.add(all.single.needsPublish));
      addTearDown(sub.cancel);
      Future<void> settle() =>
          Future<void>.delayed(const Duration(milliseconds: 30));
      for (final (name, change) in [
        ('book', () => repo.layout.updatePlacement(book.placement.id, x: 0.5)),
        ('shelf', () => repo.layout.updateShelf(shelf.id, x2: 1.9)),
        ('ornament', () => repo.layout.moveProp(prop, x: 1.2, y: 1)),
      ]) {
        await repo.layout.markPublished(envId, 1);
        await settle();
        expect(heard.last, isFalse);
        await change();
        await settle();
        expect(heard.last, isTrue, reason: name);
      }
    });

    test('a never-published room does not start life dirty', () async {
      // Publishing is a deliberate act; a badge on a room nobody ever meant to
      // publish is noise.
      final envId = await repo.layout.createEnvironment('Fresh');
      final env = await repo.layout.environment(envId);
      expect(env!.needsPublish, isFalse);
      expect(env.serverRevision, isNull);
    });
  });
  test('a room shares its ornaments, not just its shelves', () async {
    // Props were app-local, so a shared room arrived with shelves and books but
    // nothing standing between them — which reads as a bug, because the
    // publishing device shows them.
    final envId = await seedRoom();
    await repo.layout.addProp(envId, kind: PropKind.plant, x: 0.5, y: 1.0);
    final doc = await docFor(envId);

    final props = doc['props'] as List;
    expect(props, hasLength(1));
    expect((props.single as Map)['kind'], 'plant');

    // Onto a blank device.
    final other = Directory.systemTemp.createTempSync('vellum_layout_doc_b');
    final otherRepo = await LibraryRepository.forTesting(
      VellumDatabase(NativeDatabase.memory()),
      other,
    );
    await applyLayoutDoc(
      otherRepo.db,
      parseLayoutDoc(jsonDecode(jsonEncode(doc)) as Map<String, dynamic>),
      revision: 1,
    );
    final landed = await otherRepo.layout.watchProps(envId).first;
    expect(landed, hasLength(1));
    expect(landed.single.kind, 'plant');
    await otherRepo.db.close();
    other.deleteSync(recursive: true);
  });

  test('a prop taken away disappears on the next fetch', () async {
    final envId = await seedRoom();
    final propId = await repo.layout.addProp(envId, kind: PropKind.vase, x: 0.5, y: 1.0);
    await applyLayoutDoc(repo.db, parseLayoutDoc(await docFor(envId)),
        revision: 1);
    expect(await repo.layout.watchProps(envId).first, hasLength(1));

    await repo.layout.deleteProp(propId);
    // Subtractive, like shelves and placements: an ornament moved away on the
    // publishing device must not linger here.
    await applyLayoutDoc(repo.db, parseLayoutDoc(await docFor(envId)),
        revision: 2);
    expect(await repo.layout.watchProps(envId).first, isEmpty);
  });

  test('a document written before props still parses', () async {
    final envId = await seedRoom();
    final doc = await docFor(envId);
    doc.remove('props');
    // An older room simply has no ornaments, which is exactly what it had.
    final parsed = parseLayoutDoc(doc);
    expect(parsed.props, isEmpty);
    expect(parsed.shelves, isNotEmpty);
  });

  group('decorations on the wall and the floor', () {
    Future<String> furnished() async {
      final envId = await seedRoom();
      await repo.layout.addProp(envId,
          kind: PropKind.globe, x: 0.5, y: 1, color: Value(PropColor.sea.argb));
      final chair = await repo.layout.addProp(envId,
          kind: PropKind.armchair, x: 3, y: 0, color: const Value(null));
      await repo.layout.setPropInFront(chair, true);
      await repo.layout.addProp(envId,
          kind: PropKind.framedPicture,
          x: 1,
          y: 1.8,
          color: Value(PropColor.walnut.argb));
      return envId;
    }

    /// What is in the room, by kind: colour and whether it is in front.
    Future<Map<String, (int?, bool)>> props(
            LibraryRepository repo, String envId) async =>
        {
          for (final p in await repo.layout.watchProps(envId).first)
            p.kind: (p.color, p.inFront),
        };

    Map<String, dynamic> wire(Map<String, dynamic> doc) =>
        jsonDecode(jsonEncode(doc)) as Map<String, dynamic>;

    test('are listed where an older app does not look', () async {
      // It would draw a kind it doesn't know as boxes that books go round.
      final doc = await docFor(await furnished());
      List<Object?> kinds(String key) =>
          [for (final p in doc[key] as List) (p as Map)['kind']];
      expect(kinds('props'), ['globe']);
      expect(kinds('decor'), ['framedPicture', 'armchair']);
      expect(((doc['props'] as List).single as Map)['color'], '#3e8386');
    });

    test('arrive with their colours and depth', () async {
      final envId = await furnished();
      final doc = wire(await docFor(envId));
      final dir = Directory.systemTemp.createTempSync('vellum_layout_decor');
      final other = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      await applyLayoutDoc(other.db, parseLayoutDoc(doc), revision: 1);
      expect(await props(other, envId), {
        'globe': (PropColor.sea.argb, false),
        'framedPicture': (PropColor.walnut.argb, false),
        'armchair': (null, true),
      });
      await other.db.close();
      dir.deleteSync(recursive: true);
    });

    test('and go on from there as they came, bookcase included', () async {
      final envId = await furnished();
      await repo.layout.addBookcase(
          envId, bookcaseSegments(style: BookcaseStyle.low, x: 5, y: 0));
      final doc = wire(await docFor(envId));
      final dir = Directory.systemTemp.createTempSync('vellum_layout_again');
      final other = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      await applyLayoutDoc(other.db, parseLayoutDoc(doc), revision: 1);
      final again = wire(buildLayoutDoc(
        environment: (await other.layout.environment(envId))!,
        shelves: await other.layout.watchShelves(envId).first,
        placed: const [],
        props: await other.layout.watchProps(envId).first,
      ));
      for (final key in ['shelves', 'props', 'decor']) {
        expect(again[key], unorderedEquals(doc[key] as List), reason: key);
      }
      expect([for (final s in again['shelves'] as List) (s as Map)['group_id']]
          .nonNulls, hasLength(5));
      await other.db.close();
      dir.deleteSync(recursive: true);
    });

    test('and a colour taken off again is taken off', () async {
      final envId = await furnished();
      final doc = wire(await docFor(envId));
      ((doc['props'] as List).single as Map)['color'] = null;
      await applyLayoutDoc(repo.db, parseLayoutDoc(doc), revision: 2);
      expect((await props(repo, envId))['globe'], (null, false));
    });

    test('survive a room published by an app that has none', () async {
      final envId = await furnished();
      final doc = wire(await docFor(envId))..remove('decor');
      for (final p in doc['props'] as List) {
        (p as Map)
          ..remove('color')
          ..remove('in_front');
      }
      await applyLayoutDoc(repo.db, parseLayoutDoc(doc), revision: 2);
      expect(await props(repo, envId), {
        'globe': (PropColor.sea.argb, false),
        'framedPicture': (PropColor.walnut.argb, false),
        'armchair': (null, true),
      });
      // But what stood on a shelf and is gone there is gone here.
      doc['props'] = <Object>[];
      await applyLayoutDoc(repo.db, parseLayoutDoc(doc), revision: 3);
      expect((await props(repo, envId)).keys, ['framedPicture', 'armchair']);
    });

    test('one published without a colour matches the room', () async {
      final envId = await furnished();
      final doc = wire(await docFor(envId));
      ((doc['props'] as List).single as Map).remove('color');
      await repo.layout.deleteEnvironment(envId);
      await applyLayoutDoc(repo.db, parseLayoutDoc(doc), revision: 1);
      expect((await props(repo, envId))['globe'], (null, false));
    });

    test('one removed elsewhere is removed here', () async {
      final envId = await furnished();
      final doc = wire(await docFor(envId))..['decor'] = <Object>[];
      await applyLayoutDoc(repo.db, parseLayoutDoc(doc), revision: 2);
      expect((await props(repo, envId)).keys, ['globe']);
    });

    test('a kind from a newer app is left out, unless it is on a shelf',
        () async {
      final doc = wire(await docFor(await furnished()));
      for (final (key, kind) in [('decor', 'chandelier'), ('props', 'abacus')]) {
        ((doc[key] as List).first as Map)['kind'] = kind;
      }
      expect([for (final p in parseLayoutDoc(doc).props) p.kind],
          ['abacus', 'armchair']);
    });

    test('nonsense in a colour is no colour', () async {
      final doc = wire(await docFor(await furnished()));
      for (final bad in ['red', '#12', 7, '#12345g']) {
        ((doc['props'] as List).single as Map)['color'] = bad;
        expect(parseLayoutDoc(doc).props.first.color.value, isNull);
      }
    });
  });
}
