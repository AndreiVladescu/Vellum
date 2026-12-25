/// The `layout_doc` v1 document (plan 5 #47) — serialising a room for publish
/// and applying a fetched one.
///
/// The format itself is specified in `docs/LAYOUT_DOC.md`; this is the app's
/// half of that contract. Two properties matter and are enforced here:
///
/// - **Geometry only.** No titles, authors or covers go into the document, so a
///   viewer who may not see a book cannot learn anything about it from the room
///   — redaction is structural rather than a filter someone must remember.
/// - **Sizes are baked in.** `width_m`/`height_m` are resolved at publish time,
///   because a viewer who cannot read a book's page count still has to draw its
///   spine at the right thickness.
library;

import 'package:drift/drift.dart';

import '../data/database.dart';
import '../l10n/gen/app_localizations.dart';
import 'layout_repository.dart' show PlacedBook;
import 'physical_metrics.dart';
import 'room_prop.dart';

/// The version this app writes, and the highest it will read. A reader that
/// meets a higher one refuses: a partially understood room is a wrong room.
const int layoutDocVersion = 1;

const String layoutDocKind = 'vellum.layout';

/// Raised when a document can't be used — wrong kind, or a version from a newer
/// app. Carries a sentence fit to show a person.
class LayoutDocException implements Exception {
  const LayoutDocException(this.message, {this.localized});

  /// A plain-English sentence for logs and tests. What the reader sees is
  /// [messageOf].
  final String message;
  final String Function(L10n l10n)? localized;

  String messageOf(L10n l10n) => localized?.call(l10n) ?? message;

  @override
  String toString() => message;
}

/// Builds the document for one environment.
///
/// [placed] and [shelves] are exactly what the editor draws, so what is
/// published is what you were looking at.
Map<String, dynamic> buildLayoutDoc({
  required PhysicalEnvironment environment,
  required List<PhysicalShelf> shelves,
  required List<PlacedBook> placed,
  List<RoomProp> props = const [],
}) =>
    {
      'doc': layoutDocKind,
      'version': layoutDocVersion,
      'environment': {
        'id': environment.id,
        'name': environment.name,
      },
      'shelves': [
        for (final s in shelves)
          {
            'id': s.id,
            'x1': s.x1,
            'y1': s.y1,
            'x2': s.x2,
            'y2': s.y2,
            if (s.label != null && s.label!.trim().isNotEmpty) 'label': s.label,
            // What the segment *is* (plan 5 #29). Written even for a plain
            // shelf: a viewer that drew a side panel as a shelf would let books
            // rest on it, and the omission is invisible on the publishing
            // device — where the row already exists — so only the *other*
            // device would ever see it go wrong.
            'kind': s.kind,
            // Which bookcase it is part of. Null for none, and written even so:
            // a document without the key is one from before it.
            'group_id': s.groupId,
          },
      ],
      'placements': [
        for (final pb in placed)
          {
            'id': pb.placement.id,
            'copy_id': pb.placement.copyId,
            'book_id': pb.book.id,
            'x': pb.placement.x,
            'y': pb.placement.y,
            'rotation': pb.placement.rotation,
            // Resolved here, not left to the viewer — see the library comment.
            'width_m': _thicknessOf(pb),
            'height_m': _heightOf(pb),
            if (pb.placement.format != null) 'format': pb.placement.format,
          },
      ],
      // Ornaments (next features #10). Until this they were app-local, so a
      // room you shared arrived with its shelves and books but none of the
      // things standing between them — which reads as a bug rather than as a
      // deliberate omission, because the publishing device shows them.
      //
      // Defaulted to empty above and read as empty below, so a document from
      // before this still parses: an older room simply has no props, which is
      // exactly what it had.
      'props': [
        for (final prop in props)
          if (PropKind.parse(prop.kind).blocksBooks) _propJson(prop),
      ],
      // What hangs on the wall or stands on the floor, apart from the rest.
      // An app from before these existed reads a prop it doesn't know as a
      // stack of boxes that books have to go round; a list it has never heard
      // of it leaves alone. So does the console.
      'decor': [
        for (final prop in props)
          if (!PropKind.parse(prop.kind).blocksBooks) _propJson(prop),
      ],
    };

Map<String, dynamic> _propJson(RoomProp prop) => {
      'id': prop.id,
      'kind': prop.kind,
      'x': prop.x,
      'y': prop.y,
      'width_m': prop.widthM,
      'height_m': prop.heightM,
      'in_front': prop.inFront,
      // Written even when there is none: "matches the room" and "published by
      // an app that has no colours" have to be told apart.
      'color': prop.color == null
          ? null
          : '#${(prop.color! & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
    };

double _thicknessOf(PlacedBook pb) => PhysicalMetrics.thickness(
      pb.book,
      format: BookFormat.byKey(pb.placement.format),
      override: pb.placement.widthOverride,
    );

double _heightOf(PlacedBook pb) => PhysicalMetrics.height(
      pb.book,
      format: BookFormat.byKey(pb.placement.format),
      override: pb.placement.heightOverride,
    );

/// A document parsed into the pieces `applyLayoutDoc` needs.
class ParsedLayout {
  const ParsedLayout({
    required this.environmentId,
    required this.name,
    required this.shelves,
    required this.placements,
    this.props = const [],
    this.hasDecor = false,
  });

  final String environmentId;
  final String name;
  final List<ParsedShelf> shelves;
  final List<ParsedPlacement> placements;

  /// Everything decorative, on shelves, wall and floor alike. Empty for a
  /// document published before props were part of one.
  final List<ParsedProp> props;

  /// Whether the publisher knew about the wall and the floor. One that didn't
  /// says nothing about what is there, so nothing there may be removed.
  final bool hasDecor;
}

class ParsedProp {
  const ParsedProp({
    required this.id,
    required this.kind,
    required this.x,
    required this.y,
    required this.widthM,
    required this.heightM,
    this.inFront = const Value.absent(),
    this.color = const Value.absent(),
  });

  final String id;

  /// A [PropKind] name. Kept as text so an unknown kind from a newer publisher
  /// still occupies its space rather than vanishing — `PropKind.parse` decides
  /// what to draw.
  final String kind;
  final double x, y, widthM, heightM;

  /// Absent when the document doesn't say, which leaves a known prop as it is.
  final Value<bool> inFront;
  final Value<int?> color;
}

class ParsedShelf {
  const ParsedShelf({
    required this.id,
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    this.label,
    this.kind = 'shelf',
    this.groupId,
    this.saysGroup = false,
  });

  final String id;
  final double x1, y1, x2, y2;
  final String? label;

  /// Absent in documents written before plan 5 #29, which read as a plain
  /// shelf — the behaviour those documents were published with.
  final String kind;

  /// The bookcase it belongs to, and whether the document says so at all: one
  /// written before groups travelled leaves this device's as they are.
  final String? groupId;
  final bool saysGroup;
}

class ParsedPlacement {
  const ParsedPlacement({
    required this.id,
    required this.copyId,
    required this.bookId,
    required this.x,
    required this.y,
    required this.rotation,
    required this.widthM,
    required this.heightM,
    this.format,
  });

  final String id;
  final String copyId;
  final String bookId;
  final double x, y;
  final int rotation;
  final double widthM, heightM;
  final String? format;
}

/// Reads a document, refusing anything it doesn't fully understand.
ParsedLayout parseLayoutDoc(Map<String, dynamic> doc) {
  if (doc['doc'] != layoutDocKind) {
    throw LayoutDocException(
      'That is not a Vellum room document.',
      localized: (l10n) => l10n.roomDocNotARoom,
    );
  }
  final version = (doc['version'] as num?)?.toInt() ?? 0;
  if (version > layoutDocVersion) {
    throw LayoutDocException(
      'This room was published by a newer version of Vellum (format v$version). '
      'Update the app to open it.',
      localized: (l10n) => l10n.roomDocNewer(version),
    );
  }
  final environment = doc['environment'];
  if (environment is! Map) {
    throw LayoutDocException(
      'That room document is missing its room.',
      localized: (l10n) => l10n.roomDocNoRoom,
    );
  }
  final id = environment['id']?.toString();
  if (id == null || id.isEmpty) {
    throw LayoutDocException(
      'That room document has no id.',
      localized: (l10n) => l10n.roomDocNoId,
    );
  }

  return ParsedLayout(
    environmentId: id,
    name: (environment['name'] ?? 'Room').toString(),
    shelves: [
      for (final raw in (doc['shelves'] as List? ?? const []))
        if (raw is Map)
          ParsedShelf(
            id: raw['id'].toString(),
            x1: _num(raw['x1']),
            y1: _num(raw['y1']),
            x2: _num(raw['x2']),
            y2: _num(raw['y2']),
            label: raw['label']?.toString(),
            kind: raw['kind']?.toString() ?? 'shelf',
            groupId: raw['group_id']?.toString(),
            saysGroup: raw.containsKey('group_id'),
          ),
    ],
    placements: [
      for (final raw in (doc['placements'] as List? ?? const []))
        if (raw is Map && raw['copy_id'] != null && raw['book_id'] != null)
          ParsedPlacement(
            id: raw['id'].toString(),
            copyId: raw['copy_id'].toString(),
            bookId: raw['book_id'].toString(),
            x: _num(raw['x']),
            y: _num(raw['y']),
            rotation: (raw['rotation'] as num?)?.toInt() ?? 0,
            widthM: _num(raw['width_m']),
            heightM: _num(raw['height_m']),
            format: raw['format']?.toString(),
          ),
    ],
    hasDecor: doc['decor'] is List,
    props: [
      for (final raw in (doc['props'] as List? ?? const []))
        if (raw is Map && raw['id'] != null) _parseProp(raw),
      // A kind this version doesn't have is left out rather than drawn as
      // boxes: it is not in any book's way, so nothing goes wrong without it.
      if (doc['decor'] case final List decor)
        for (final raw in decor)
          if (raw is Map &&
              raw['id'] != null &&
              PropKind.tryParse(raw['kind']?.toString()) != null)
            _parseProp(raw),
    ],
  );
}

ParsedProp _parseProp(Map<dynamic, dynamic> raw) => ParsedProp(
      id: raw['id'].toString(),
      kind: raw['kind']?.toString() ?? 'boxes',
      x: _num(raw['x']),
      y: _num(raw['y']),
      widthM: _num(raw['width_m']),
      heightM: _num(raw['height_m']),
      inFront: switch (raw['in_front']) {
        final bool inFront => Value(inFront),
        _ => const Value.absent(),
      },
      color: raw.containsKey('color')
          ? Value(_colorOf(raw['color']))
          : const Value.absent(),
    );

/// `#rrggbb` as an opaque ARGB value; null for null and for anything else.
int? _colorOf(Object? raw) {
  if (raw is! String || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(raw)) return null;
  return 0xFF000000 | int.parse(raw.substring(1), radix: 16);
}

double? _unless(double size, double computed) =>
    (size - computed).abs() < 1e-6 ? null : size;

double _num(Object? value) => (value as num?)?.toDouble() ?? 0;

/// Applies a fetched document over the local database, in one transaction.
///
/// The shape of it: **upsert by id, then delete what the document doesn't
/// mention**. That is what makes a fetch idempotent and what makes a book
/// someone else removed actually disappear here.
///
/// Two things it deliberately does *not* do:
///
/// - It never invents book rows. A placement whose `book_id` hasn't arrived
///   through the ordinary sync is skipped — the room is a *reference* to books,
///   not an inventory of them, the same semantics the editor already has.
/// - It never touches a copy's own fields. A copy minted here for a `copy_id`
///   the pull hasn't delivered yet is a placeholder that the next sync fills in.
///
/// Returns how many placements were skipped for want of a book, so the caller
/// can say "3 books aren't on this device yet" instead of quietly losing them.
Future<int> applyLayoutDoc(
  VellumDatabase db,
  ParsedLayout layout, {
  required int revision,
}) async {
  var skipped = 0;
  await db.transaction(() async {
    await db.into(db.physicalEnvironments).insertOnConflictUpdate(
          PhysicalEnvironmentsCompanion.insert(
            id: layout.environmentId,
            name: layout.name,
            serverRevision: Value(revision),
            needsPublish: const Value(false),
          ),
        );

    // Shelves: upsert, then remove the ones the document dropped.
    for (final shelf in layout.shelves) {
      await db.into(db.physicalShelves).insertOnConflictUpdate(
            PhysicalShelvesCompanion.insert(
              id: shelf.id,
              environmentId: layout.environmentId,
              x1: shelf.x1,
              y1: shelf.y1,
              x2: shelf.x2,
              y2: shelf.y2,
              label: Value(shelf.label),
              kind: Value(shelf.kind),
              groupId:
                  shelf.saysGroup ? Value(shelf.groupId) : const Value.absent(),
            ),
          );
    }
    final keepShelves = {for (final s in layout.shelves) s.id};
    await (db.delete(db.physicalShelves)
          ..where((s) =>
              s.environmentId.equals(layout.environmentId) &
              s.id.isNotIn(keepShelves)))
        .go();

    // Props: upsert, then drop the ones the document no longer lists — the
    // same shape as shelves above, and for the same reason. An ornament moved
    // away on the publishing device must not linger here.
    for (final prop in layout.props) {
      await db.into(db.roomProps).insertOnConflictUpdate(
            RoomPropsCompanion.insert(
              id: prop.id,
              environmentId: layout.environmentId,
              kind: prop.kind,
              x: prop.x,
              y: prop.y,
              widthM: prop.widthM,
              heightM: prop.heightM,
              inFront: prop.inFront,
              color: prop.color,
            ),
          );
    }
    final keepProps = {for (final p in layout.props) p.id};
    final notOnShelves = [
      for (final kind in PropKind.values)
        if (!kind.blocksBooks) kind.name,
    ];
    await (db.delete(db.roomProps)
          ..where((p) =>
              p.environmentId.equals(layout.environmentId) &
              p.id.isNotIn(keepProps) &
              (layout.hasDecor
                  ? const Constant(true)
                  : p.kind.isNotIn(notOnShelves))))
        .go();

    final knownBooks = {
      for (final row in await db.select(db.books).get()) row.id: row,
    };

    final applied = <String>{};
    for (final placement in layout.placements) {
      final book = knownBooks[placement.bookId];
      if (book == null) {
        skipped++;
        continue;
      }
      // The copy may not have arrived through sync yet; mint a placeholder so
      // the room renders, and let the pull fill in its fields later.
      //
      // `DoNothing` on conflict, not an update: a copy that is already here is
      // the sync channel's business, not this document's. An upsert would clear
      // the `needsPush` of a copy placed locally and not yet pushed, so that
      // copy would never reach the server — and the published room would point
      // at a `copy_id` no other device can resolve.
      //
      // The insert itself sets `needsPush: false` because a *new* placeholder
      // did come from the server; pushing it straight back is the trap #17's
      // series pull hit.
      //
      // Unless it was deleted here and that has not been sent yet: taking the
      // room back takes that back too, or the next sync would delete the copy
      // everywhere, and with it the book just put on this shelf.
      final undeleted = await (db.delete(db.localDeletions)
            ..where((d) =>
                d.bookId.equals(placement.copyId) & d.kind.equals('copy')))
          .go();
      final format = BookFormat.byKey(placement.format);
      await db.into(db.physicalCopies).insert(
            PhysicalCopiesCompanion.insert(
              id: placement.copyId,
              bookId: placement.bookId,
              needsPush: Value(undeleted > 0),
            ),
            onConflict: DoNothing(),
          );
      await db.into(db.bookPlacements).insertOnConflictUpdate(
            BookPlacementsCompanion.insert(
              id: placement.id,
              environmentId: layout.environmentId,
              copyId: placement.copyId,
              x: placement.x,
              y: placement.y,
              rotation: Value(placement.rotation),
              // The document gives every size. One this device works out the
              // same is not an override, and goes on following the book.
              widthOverride: Value(_unless(
                placement.widthM,
                PhysicalMetrics.thickness(book, format: format),
              )),
              heightOverride: Value(_unless(
                placement.heightM,
                PhysicalMetrics.height(book, format: format),
              )),
              format: Value(placement.format),
            ),
          );
      applied.add(placement.id);
    }
    // A book in this device's trash was left out when the room was published
    // from here, so its absence says nothing. Its place is kept for a restore.
    final trashed = await (db.select(db.bookPlacements).join([
      innerJoin(db.physicalCopies,
          db.physicalCopies.id.equalsExp(db.bookPlacements.copyId)),
      innerJoin(db.books, db.books.id.equalsExp(db.physicalCopies.bookId)),
    ])
          ..where(db.bookPlacements.environmentId.equals(layout.environmentId) &
              db.books.deletedAt.isNotNull()))
        .map((row) => row.readTable(db.bookPlacements).id)
        .get();
    await (db.delete(db.bookPlacements)
          ..where((p) =>
              p.environmentId.equals(layout.environmentId) &
              p.id.isNotIn({...applied, ...trashed})))
        .go();
  });
  return skipped;
}
