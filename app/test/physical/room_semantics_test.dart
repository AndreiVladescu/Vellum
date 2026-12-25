// The room's accessible summary (plan 5 #42). A drag-and-drop canvas has no
// traversal order, so this is the representation a screen reader actually gets
// — which makes "does it describe the room correctly" a correctness question,
// not a cosmetic one.
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/l10n/gen/app_localizations_en.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/physical/layout_repository.dart';
import 'package:vellum/physical/room_prop.dart';
import 'package:vellum/physical/room_semantics.dart';

PhysicalShelf shelf(
  String id, {
  required double y,
  double x1 = 0,
  double x2 = 2,
  String? label,
}) =>
    PhysicalShelf(
      id: id,
      environmentId: 'env',
      x1: x1,
      y1: y,
      x2: x2,
      y2: y,
      label: label,
      kind: 'shelf',
      anchored: true,
      createdAt: DateTime(2026),
    );

PlacedBook placed(String id, String title, {required double x, double y = 1.0}) =>
    (
      placement: BookPlacement(
        id: id,
        environmentId: 'env',
        copyId: 'c$id',
        x: x,
        y: y,
        rotation: 0,
        createdAt: DateTime(2026),
      ),
      book: Book(
        id: 'b$id',
        title: title,
        needsPush: true, syncExcluded: false,
        readerNotesNeedsPush: false,
      statusNeedsPush: false,
      statusInferred: false,
        needsProgressPush: false,
        status: 'unread',
        readCount: 0,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      ),
    );

RoomProp prop(PropKind kind, {required double x, double y = 1.0}) => RoomProp(
      id: '${kind.name}$x',
      environmentId: 'env',
      kind: kind.name,
      x: x,
      y: y,
      widthM: kind.width,
      heightM: kind.height,
      inFront: false,
      createdAt: DateTime(2026),
    );

void main() {
  test('books are grouped onto the shelf they stand on, left to right', () {
    final shelves = [shelf('s1', y: 1.0, label: 'Top')];
    final books = [
      placed('p3', 'Solaris', x: 1.5),
      placed('p1', 'Dune', x: 0.2),
      placed('p2', 'Neuromancer', x: 0.9),
    ];

    final summary = summarizeRoom(L10nEn(), shelves: shelves, placed: books);
    expect(summary, hasLength(1));
    expect(summary.single.name, 'Top');
    expect(summary.single.titles, ['Dune', 'Neuromancer', 'Solaris']);
    expect(summary.single.spokenOf(L10nEn()),
        'Top: 3 books — Dune, Neuromancer, Solaris');
  });

  test('shelves read top to bottom, and unlabelled ones are numbered that way',
      () {
    // Created bottom-first on purpose: the numbering must follow the room, not
    // the insertion order.
    final shelves = [
      shelf('low', y: 0.5),
      shelf('high', y: 2.0),
    ];
    final summary = summarizeRoom(L10nEn(), shelves: shelves, placed: const []);
    expect([for (final s in summary) s.name], ['Shelf 1', 'Shelf 2']);
    expect(summary.first.spokenOf(L10nEn()), 'Shelf 1: empty');
  });

  test('a label wins over the positional name', () {
    final summary = summarizeRoom(
        L10nEn(),
      shelves: [shelf('a', y: 2.0, label: 'Cookbooks'), shelf('b', y: 1.0)],
      placed: const [],
    );
    expect([for (final s in summary) s.name], ['Cookbooks', 'Shelf 2']);
  });

  test('panels, dividers and labels are not read out as shelves', () {
    PhysicalShelf part(String id, String kind) => PhysicalShelf(
          id: id, environmentId: 'env', x1: 0, y1: 0.4, x2: 0, y2: 2.4,
          kind: kind, anchored: true, createdAt: DateTime(2026),
        );
    final summary = summarizeRoom(
      L10nEn(),
      shelves: [
        part('p', 'panel'),
        part('d', 'divider'),
        part('l', 'label'),
        shelf('s', y: 0.5),
      ],
      placed: const [],
    );
    expect([for (final s in summary) s.name], ['Shelf 1']);
  });

  test('a book on no shelf is reported, not dropped', () {
    // Floating well above the only shelf — the canvas draws it, so the summary
    // has to mention it or the two disagree.
    final summary = summarizeRoom(
        L10nEn(),
      shelves: [shelf('s1', y: 0.5)],
      placed: [placed('p1', 'Adrift', x: 0.5, y: 3.0)],
    );
    expect(summary, hasLength(2));
    expect(summary.last.name, 'Not on a shelf');
    expect(summary.last.titles, ['Adrift']);
  });

  test('a book that overlaps no shelf horizontally is loose, not guessed onto '
      'the nearest one', () {
    final summary = summarizeRoom(
        L10nEn(),
      shelves: [shelf('s1', y: 1.0, x1: 0, x2: 1)],
      placed: [placed('p1', 'Off to one side', x: 5.0)],
    );
    expect(summary.last.name, 'Not on a shelf');
  });

  test('the summary and the canvas agree on what "standing on" means', () {
    // Same rule, one implementation: the summary must not re-derive it.
    final shelves = [shelf('s1', y: 1.0, label: 'Top')];
    final book = placed('p1', 'Dune', x: 0.5);
    expect(
      LayoutRepository.nearestShelf(
        placement: book.placement,
        shelves: shelves,
      )?.id,
      's1',
    );
    expect(
      summarizeRoom(L10nEn(), shelves: shelves, placed: [book]).single.titles,
      ['Dune'],
    );
  });

  test('decorations are named with their shelf, or as wall and floor', () {
    final summary = summarizeRoom(
      L10nEn(),
      shelves: [
        shelf('s1', y: 2.0, label: 'Top'),
        shelf('s2', y: 1.0, label: 'Low'),
      ],
      placed: [placed('p1', 'Dune', x: 0.5)],
      props: [
        prop(PropKind.globe, x: 1.2),
        prop(PropKind.vase, x: 0.1),
        // On top of a book that lies on the lower shelf.
        prop(PropKind.mug, x: 1.6, y: 1.04),
        prop(PropKind.sleepingCat, x: 0.3, y: 2.0),
        prop(PropKind.framedPicture, x: 1, y: 1.5),
        prop(PropKind.armchair, x: 3, y: 0),
        // Fallen past the end of a shelf.
        prop(PropKind.candle, x: 2.6, y: 0),
      ],
    );
    expect([for (final s in summary) s.spokenOf(L10nEn())], [
      'Top: Sleeping cat',
      'Low: 1 book — Dune. Decorations: Vase, Globe, Mug',
      'On the wall: Framed picture',
      'On the floor: Candle, Armchair',
    ]);
    expect([for (final s in summary) s.besidesBooks(L10nEn())], [
      'Decorations: Sleeping cat',
      'Decorations: Vase, Globe, Mug',
      'Decorations: Framed picture',
      'Decorations: Candle, Armchair',
    ]);
  });

  test('a room with nothing but a picture is not empty', () {
    final summary = summarizeRoom(L10nEn(),
        shelves: const [],
        placed: const [],
        props: [prop(PropKind.framedPicture, x: 0)]);
    expect(roomSemanticLabel(L10nEn(), summary), 'On the wall: Framed picture');
  });

  group('roomSemanticLabel', () {
    test('an empty room says what to do rather than nothing', () {
      expect(roomSemanticLabel(L10nEn(), const []),
          'Empty room. Add a shelf, then place books.');
    });

    test('joins the shelves into one utterance', () {
      final summary = summarizeRoom(
        L10nEn(),
        shelves: [shelf('s1', y: 2.0, label: 'Top'), shelf('s2', y: 1.0)],
        placed: [placed('p1', 'Dune', x: 0.5, y: 2.0)],
      );
      expect(
        roomSemanticLabel(L10nEn(), summary),
        'Top: 1 book — Dune. Shelf 2: empty',
      );
    });
  });
}
