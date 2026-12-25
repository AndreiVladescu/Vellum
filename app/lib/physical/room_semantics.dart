import '../data/database.dart';
import '../l10n/gen/app_localizations.dart';
import '../l10n/labels.dart';
import 'layout_repository.dart';
import 'physical_metrics.dart';
import 'room_measure.dart' show ShelfKind;
import 'room_prop.dart';

/// The room, as a screen reader hears it (plan 5 #42).
///
/// The physical editor is a drag-and-drop `CustomPaint`. A canvas like that can
/// never be directly navigable — there is no meaningful tab order through a
/// spatial arrangement, and "book at 1.4 m, 0.9 m" is not an answer to any
/// question a person asks. So the canvas gets a *parallel* representation
/// instead: the same room read out the way you would describe it aloud, shelf
/// by shelf, left to right.
///
/// Pure logic, no Flutter and no database types beyond drift's row classes (the
/// same rule `locate.dart` follows), so the part worth arguing about — which
/// shelf a book belongs to and in what order the titles come out — is testable
/// without a widget. Shelf assignment reuses [LayoutRepository.nearestShelf]
/// rather than restating the "standing on" rule, because two copies of that
/// rule would eventually disagree and the summary would describe a room the
/// canvas isn't drawing.

/// One shelf, or the wall or the floor, and what is there in reading order.
class ShelfSummary {
  const ShelfSummary({
    required this.name,
    this.titles = const [],
    this.ornaments = const [],
  });

  /// The shelf's own label, or a positional name like "Shelf 2" when it has
  /// none. Never empty: an unnamed shelf still has to be referred to somehow.
  final String name;

  /// Titles left to right along the shelf.
  final List<String> titles;

  /// The decorations here, left to right. After the books, because the books
  /// are what a room is searched for.
  final List<String> ornaments;

  int get count => titles.length;

  /// "Shelf 2: 3 books — Dune, Neuromancer, Solaris".
  ///
  /// The count leads because it is the fact a listener can hold on to; the
  /// titles follow for as long as they last. An empty shelf says so rather
  /// than trailing off after the colon.
  String spokenOf(L10n l10n) {
    final others = ornaments.join(', ');
    if (titles.isEmpty) {
      return ornaments.isEmpty
          ? l10n.roomSpokenEmpty(name)
          : l10n.roomSpokenOrnaments(name, others);
    }
    final books = l10n.roomSpokenBooks(name, count, titles.join(', '));
    return ornaments.isEmpty
        ? books
        : '$books. ${l10n.roomOrnamentsHere(others)}';
  }

  /// The same, for the line under [name] in the room's contents.
  String contentsOf(L10n l10n) => titles.isEmpty && ornaments.isEmpty
      ? l10n.roomShelfEmpty
      : [
          if (titles.isNotEmpty) titles.join(', '),
          if (ornaments.isNotEmpty) l10n.roomOrnamentsHere(ornaments.join(', ')),
        ].join('\n');
}

/// Groups a room's placed books by the shelf they stand on.
///
/// Shelves come out top to bottom (that is how you read a bookcase), then left
/// to right for two at the same height. Books on no shelf — floating after an
/// edit, or not overlapping any plank — are collected last under "Not on a
/// shelf" rather than being dropped, because a book the canvas shows and the
/// summary omits is worse than an awkward heading.
///
/// [props] are the decorations: the ones on a shelf come out with that shelf,
/// the others under "On the wall" and "On the floor".
List<ShelfSummary> summarizeRoom(
  L10n l10n, {
  required List<PhysicalShelf> shelves,
  required List<PlacedBook> placed,
  List<RoomProp> props = const [],
}) {
  final ordered = [
    // Panels, dividers and labels hold nothing, so there is nothing to read.
    for (final s in shelves)
      if (ShelfKind.parse(s.kind).holdsBooks) s,
  ]..sort((a, b) {
      final byHeight = _top(b).compareTo(_top(a)); // higher first
      if (byHeight != 0) return byHeight;
      return _left(a).compareTo(_left(b));
    });

  // Positional names are assigned over the *ordered* list, so "Shelf 2" is the
  // second shelf you would reach reading downwards, not the second one created.
  final names = <String, String>{};
  for (var i = 0; i < ordered.length; i++) {
    final label = ordered[i].label?.trim();
    names[ordered[i].id] =
        (label == null || label.isEmpty) ? l10n.roomShelfPositional(i + 1) : label;
  }

  final byShelf = <String, List<PlacedBook>>{};
  final loose = <PlacedBook>[];
  for (final book in placed) {
    final shelf = LayoutRepository.nearestShelf(
      placement: book.placement,
      width: footprintOf(book.placement, book.book).w,
      shelves: shelves,
    );
    if (shelf == null) {
      loose.add(book);
    } else {
      (byShelf[shelf.id] ??= []).add(book);
    }
  }

  List<String> titlesOf(List<PlacedBook> books) => [
        for (final b in [...books]
          ..sort((a, b) => a.placement.x.compareTo(b.placement.x)))
          b.book.title,
      ];

  final ornamentsOn = <String, List<RoomProp>>{};
  final onWall = <RoomProp>[], onFloor = <RoomProp>[];
  for (final prop in props) {
    switch (PropKind.parse(prop.kind).place) {
      case PropPlace.wall:
        onWall.add(prop);
      case PropPlace.floor:
        onFloor.add(prop);
      case PropPlace.shelf:
        final shelf = _shelfUnder(prop, shelves);
        // Fallen off the end of a shelf, it is on the floor.
        shelf == null
            ? onFloor.add(prop)
            : (ornamentsOn[shelf.id] ??= []).add(prop);
    }
  }
  List<String> namesOf(List<RoomProp>? props) => [
        for (final p in [...?props]..sort((a, b) => a.x.compareTo(b.x)))
          PropKind.parse(p.kind).labelOf(l10n),
      ];

  return [
    for (final shelf in ordered)
      ShelfSummary(
        name: names[shelf.id]!,
        titles: titlesOf(byShelf[shelf.id] ?? const []),
        ornaments: namesOf(ornamentsOn[shelf.id]),
      ),
    if (loose.isNotEmpty)
      ShelfSummary(name: l10n.roomNotOnShelf, titles: titlesOf(loose)),
    if (onWall.isNotEmpty)
      ShelfSummary(name: l10n.roomPlaceWall, ornaments: namesOf(onWall)),
    if (onFloor.isNotEmpty)
      ShelfSummary(name: l10n.roomPlaceFloor, ornaments: namesOf(onFloor)),
  ];
}

/// The whole room in one string, for the canvas's `Semantics.label`.
String roomSemanticLabel(L10n l10n, List<ShelfSummary> summaries) {
  if (summaries.isEmpty) return l10n.roomSemanticEmpty;
  return summaries.map((s) => s.spokenOf(l10n)).join('. ');
}

/// The highest shelf below [prop], so an ornament on top of a pile of books
/// belongs to the shelf the pile is on.
PhysicalShelf? _shelfUnder(RoomProp prop, List<PhysicalShelf> shelves) {
  PhysicalShelf? best;
  for (final s in shelves) {
    if (!ShelfKind.parse(s.kind).holdsBooks) continue;
    final right = s.x1 < s.x2 ? s.x2 : s.x1;
    if (prop.x + prop.widthM <= _left(s) || prop.x >= right) continue;
    if (_top(s) > prop.y + 0.02) continue;
    if (best == null || _top(s) > _top(best)) best = s;
  }
  return best;
}

double _top(PhysicalShelf s) => s.y1 > s.y2 ? s.y1 : s.y2;
double _left(PhysicalShelf s) => s.x1 < s.x2 ? s.x1 : s.x2;
