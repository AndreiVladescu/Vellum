/// A room out of a photo of a bookcase: planks, sides, and the books where they
/// stand.
///
/// [planRoom] is arithmetic on what was seen ([SeenPhoto]) and which books those
/// are. It decides nothing that the preview does not show, and writes nothing.
/// [applyPhotoRoom] writes a plan, all of it or none of it.
///
/// What a photo cannot give is metres. They come from the books themselves: the
/// library knows how many pages a book has, so how thick it is, so how many
/// pixels a centimetre takes. The person can say better by typing how wide the
/// bookcase is.
library;

import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../data/database.dart';
import '../bookcase_template.dart';
import '../layout_repository.dart';
import '../physical_metrics.dart';
import '../room_measure.dart';
import '../room_painter.dart' show skirtingMetres;
import '../room_prop.dart';
import 'seen_shelf.dart';

/// A size somebody gave a book where it stands now, kept when it moves: a preset
/// (`BookFormat.key`) and measurements that win over it.
typedef GivenSize = ({String? format, double? thickness, double? height});

/// A book at its place in the planned room, in world metres. ([x], [y]) is the
/// bottom-left corner of what it covers.
class PlannedBook {
  const PlannedBook({
    required this.seen,
    required this.book,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.flat,
    this.size,
  });

  final SeenBook seen;
  final Book book;
  final GivenSize? size;
  final double x;
  final double y;
  final double width;
  final double height;
  final bool flat;
}

typedef PlannedProp = ({
  PropKind kind,
  double x,
  double y,
  double width,
  double height,
});

/// Where the metres came from.
enum PhotoScale {
  /// Typed in by the person.
  typed,

  /// Worked out from the thickness or the height of recognised books.
  books,

  /// Neither: an ordinary bookcase is assumed.
  assumed,
}

class PhotoRoomPlan {
  const PhotoRoomPlan({
    required this.segments,
    required this.books,
    required this.props,
    required this.width,
    required this.height,
    required this.scale,
    required this.leftOut,
    required this.inPhoto,
  });

  final List<TemplateSegment> segments;
  final List<PlannedBook> books;
  final List<PlannedProp> props;

  /// Of the bookcase, in metres.
  final double width;
  final double height;
  final PhotoScale scale;

  /// Books for which there was no room on their shelf at the width typed.
  final List<Book> leftOut;

  /// Where the bookcase starts in the photo's own terms: pixels of its left and
  /// right edge, for laying the photo behind the room.
  final ({double x1, double x2, double bottom}) inPhoto;

  bool get isEmpty => books.isEmpty;

  /// Everything there is to show, in world metres from the floor up: what hangs
  /// or stands beside the bookcase may be a good way off.
  ({double left, double right, double top}) get extent {
    var left = 0.0, right = width, top = skirtingMetres + height;
    for (final p in props) {
      left = math.min(left, p.x);
      right = math.max(right, p.x + p.width);
      top = math.max(top, p.y + p.height);
    }
    return (left: left, right: right, top: top);
  }
}

/// Narrowest and widest a bookcase in one photo can sensibly be.
const minBookcaseWidth = 0.20;
const maxBookcaseWidth = 6.0;

const _usualWidth = 0.80;

/// Above the tallest book on a shelf.
const _headroom = 0.02;
const _leastShelf = 0.18;
const _mostShelf = 0.60;

/// What a side or a divider takes up, from its x to the right: the editor
/// keeps books out of that stretch.
const uprightThickness = 0.018;

/// Gaps smaller than this are measuring errors; the books stand together.
const _snug = 0.025;

/// Lays out what [photo] shows. [books] says which of the seen books is which
/// of the library's; the others leave the gap they take up.
///
/// [width] is how wide the bookcase is when somebody measured it. [sizes] are
/// the sizes books were given in the rooms they stand in, by book id
/// ([givenSizes]).
PhotoRoomPlan planRoom(
  SeenPhoto photo,
  Map<SeenBook, Book> books, {
  double? width,
  Map<String, GivenSize> sizes = const {},
}) {
  final rows = _rows(photo, books);
  if (rows.isEmpty) {
    return const PhotoRoomPlan(
      segments: [], books: [], props: [], width: 0, height: 0, //
      scale: PhotoScale.assumed, leftOut: [], inPhoto: (x1: 0, x2: 0, bottom: 0),
    );
  }
  var x1 = rows.map((r) => r.box.left).reduce(math.min);
  var x2 = rows.map((r) => r.box.right).reduce(math.max);
  if (x2 - x1 < 1) x2 = x1 + 1;

  final perMetre = _fromThickness(rows, books, sizes) ??
      _fromHeight(photo.by, rows, books, sizes);
  double wide = width ??
      (perMetre == null
          ? _usualWidth
          : ((x2 - x1) / perMetre).clamp(minBookcaseWidth, maxBookcaseWidth)
              .toDouble());
  final contents = [
    for (final row in rows) _contents(row, books, sizes, (x2 - x1) / wide),
  ];
  if (width == null) {
    // The books are known to fit: they are standing there.
    for (final items in contents) {
      wide = math.max(wide, items.fold<double>(0, (s, i) => s + i.w) + uprightThickness + 0.01);
    }
  }
  final metre = (x2 - x1) / wide;

  final planned = <PlannedBook>[];
  final props = <PlannedProp>[];
  final leftOut = <Book>[];
  final segments = <TemplateSegment>[];

  var y = skirtingMetres;
  // From the floor up; the photo's shelves come from the top down.
  for (var r = rows.length - 1; r >= 0; r--) {
    final items = [...contents[r]];
    // More than fits on the width that was typed: the last ones go.
    var sum = items.fold<double>(0, (s, i) => s + i.w);
    while (sum > wide - uprightThickness + 1e-6) {
      final at = items.lastIndexWhere((i) => !i.divider);
      if (at < 0) break;
      final last = items.removeAt(at);
      sum -= last.w;
      leftOut.addAll([for (final b in last.books) b.book]);
    }

    // Everything at its place in the photo, pushed apart where that overlaps:
    // first to the right, and what goes over the end back to the left.
    const start = uprightThickness;
    final at = <double>[
      for (final i in items)
        ((i.seenX - x1) / metre - i.w / 2)
            .clamp(start, math.max(start, wide - i.w))
            .toDouble(),
    ];
    var free = start;
    for (final (k, i) in items.indexed) {
      final gap = at[k] - free;
      if (gap < 0 || gap < _snug && !i.gapBefore) at[k] = free;
      free = at[k] + i.w;
    }
    var end = wide;
    for (var k = items.length - 1; k >= 0; k--) {
      at[k] = math.min(at[k], end - items[k].w);
      end = at[k];
    }

    var tallest = 0.0;
    for (final (k, item) in items.indexed) {
      var base = 0.0;
      for (final b in item.books) {
        planned.add(PlannedBook(
          seen: b.seen,
          book: b.book,
          x: at[k],
          y: y + base,
          width: b.w,
          height: b.h,
          flat: b.flat,
          size: b.size,
        ));
        base += b.h;
      }
      if (item.prop case final kind?) {
        props.add((
          kind: kind, x: at[k], y: y, width: item.w, height: item.propHeight, //
        ));
        base = item.propHeight;
      }
      tallest = math.max(tallest, base);
    }

    // Books lying on top of the row, not next to it.
    for (final b in _onTop(rows[r], books, sizes)) {
      final x = ((b.seen.box.centerX - x1) / metre - b.w / 2)
          .clamp(start, math.max(start, wide - b.w))
          .toDouble();
      var base = y;
      for (final p in planned) {
        if (p.y >= y - 1e-6 && p.x < x + b.w && p.x + p.width > x) {
          base = math.max(base, p.y + p.height);
        }
      }
      planned.add(PlannedBook(
        seen: b.seen, book: b.book, x: x, y: base, width: b.w, height: b.h, //
        flat: true, size: b.size,
      ));
      tallest = math.max(tallest, base + b.h - y);
    }

    final seenHeight = r == 0
        ? 0.0
        : (rows[r].box.bottom - rows[r - 1].box.bottom) / metre;
    final gap = math.max(
        tallest + _headroom, seenHeight.clamp(_leastShelf, _mostShelf));
    segments.add((
      x1: 0, y1: y, x2: wide, y2: y, label: null, kind: ShelfKind.shelf, //
    ));
    for (final (k, item) in items.indexed) {
      if (!item.divider) continue;
      segments.add((
        x1: at[k], y1: y, x2: at[k], y2: y + gap - 0.005, //
        label: null, kind: ShelfKind.divider,
      ));
    }
    y += gap;
  }
  for (final x in [0.0, wide]) {
    segments.add((
      x1: x, y1: skirtingMetres, x2: x, y2: y, //
      label: null, kind: ShelfKind.panel,
    ));
  }
  _addAround(photo, rows.last.box.bottom, props,
      x1: x1, metre: metre, width: wide, top: y);
  return PhotoRoomPlan(
    segments: segments,
    books: planned,
    props: props,
    width: wide,
    height: y - skirtingMetres,
    scale: width != null
        ? PhotoScale.typed
        : perMetre != null
            ? PhotoScale.books
            : PhotoScale.assumed,
    leftOut: leftOut,
    inPhoto: (x1: x1, x2: x2, bottom: rows.last.box.bottom),
  );
}

/// How far up the wall the lowest things hang, in metres.
const _lowestHung = 0.6;

/// Adds what hangs on the wall or stands on the floor to [props], where the
/// photo has it or as near to that as there is room. The bookcase would hide
/// it, so it goes beside or above.
void _addAround(
  SeenPhoto photo,
  double bottom,
  List<PlannedProp> props, {
  required double x1,
  required double metre,
  required double width,
  required double top,
}) {
  final taken = [
    // With some air above, where a picture would touch the top.
    (x: 0.0, y: 0.0, w: width, h: top + 0.05),
  ];
  for (final (seen, onShelf) in [
    for (final o in photo.around) (o, false),
    for (final s in photo.shelves)
      for (final o in s.ornaments) (o, true),
  ]) {
    final kind = propKindNamed(seen.kind, onShelf: onShelf);
    // What belongs on a shelf was put there with the books, or has none.
    if (kind == null || kind.place == PropPlace.shelf) continue;
    final (:w, :h) = _sizeOf(kind, seen.box.height, metre);
    // A photo of one plank says nothing about its height, and a picture down by
    // the floor looks fallen.
    final lowest = kind.place == PropPlace.wall ? _lowestHung : 0.0;
    final spot = freeSpotNear(
      x: (seen.box.centerX - x1) / metre - w / 2,
      y: math.max(
          lowest, skirtingMetres + (bottom - seen.box.bottom) / metre),
      w: w,
      h: h,
      onFloor: kind.place == PropPlace.floor,
      view: (left: -2.5, right: width + 2.5, bottom: lowest, top: top + 1.5),
      taken: taken,
    );
    if (spot == null) continue;
    taken.add((x: spot.x, y: spot.y, w: w, h: h));
    props.add((kind: kind, x: spot.x, y: spot.y, width: w, height: h));
  }
}

/// The planks worth drawing, top to bottom. A stray line of print makes a
/// "shelf" with one unread book on it, which is no shelf; two bookcases side by
/// side make two of the same height, which become one with a divider.
List<_Row> _rows(SeenPhoto photo, Map<SeenBook, Book> books) {
  final kept = [
    for (final s in photo.shelves)
      if (s.books.any(books.containsKey) ||
          s.books.length >= 3 ||
          photo.by == SeenBy.model &&
              (s.books.isNotEmpty || s.ornaments.isNotEmpty))
        s,
  ];
  final rows = <_Row>[];
  for (final shelf in kept) {
    final box = shelf.box;
    final level = rows.where((r) {
      final o = r.box;
      final shared =
          math.min(o.bottom, box.bottom) - math.max(o.top, box.top);
      final besides = box.left >= o.right - 0.1 * o.width ||
          box.right <= o.left + 0.1 * o.width;
      return besides && shared > 0.6 * math.min(o.height, box.height);
    }).firstOrNull;
    if (level == null) {
      rows.add(_Row(box, [...shelf.books], [...shelf.ornaments],
          [...shelf.dividers]));
    } else {
      final between = box.centerX > level.box.centerX
          ? (level.box.right + box.left) / 2
          : (box.right + level.box.left) / 2;
      level
        ..box = level.box.union(box)
        ..books.addAll(shelf.books)
        ..ornaments.addAll(shelf.ornaments)
        ..dividers.addAll([...shelf.dividers, between]);
    }
  }
  return rows..sort((a, b) => a.box.centerY.compareTo(b.box.centerY));
}

class _Row {
  _Row(this.box, this.books, this.ornaments, this.dividers);

  PhotoBox box;
  final List<SeenBook> books;
  final List<SeenOrnament> ornaments;
  final List<double> dividers;
}

class _Sized {
  _Sized(this.seen, this.book, this.size, {required this.flat}) {
    final thick = _thickness(book, size);
    final tall = PhysicalMetrics.height(book,
        format: BookFormat.byKey(size?.format), override: size?.height);
    w = flat ? tall : thick;
    h = flat ? thick : tall;
  }

  final SeenBook seen;
  final Book book;
  final GivenSize? size;
  final bool flat;
  late final double w, h;
}

double _thickness(Book book, GivenSize? size) => PhysicalMetrics.thickness(book,
    format: BookFormat.byKey(size?.format), override: size?.thickness);

/// Something that takes up a stretch of plank: a standing book, a pile, an
/// ornament, a divider.
class _Item {
  _Item(this.seenX, this.books, {this.gapBefore = false})
      : divider = false,
        prop = null,
        propHeight = 0,
        w = books.map((b) => b.w).reduce(math.max);

  _Item.prop(this.seenX, PropKind this.prop, ({double w, double h}) size)
      : books = const [],
        gapBefore = false,
        divider = false,
        propHeight = size.h,
        w = size.w;

  _Item.divider(this.seenX)
      : books = const [],
        prop = null,
        propHeight = 0,
        gapBefore = false,
        divider = true,
        w = uprightThickness;

  /// Its middle, in the photo.
  final double seenX;
  final List<_Sized> books;
  final PropKind? prop;
  final double propHeight;
  final bool divider;

  /// Whether something nobody could name stands before it.
  final bool gapBefore;
  final double w;
}

bool _lies(SeenBook b) => b.pose == SeenPose.flat;

/// Whether [b] lies on top of standing books of [row].
bool _isOnTop(SeenBook b, _Row row) =>
    _lies(b) &&
    row.books.any((o) =>
        !_lies(o) &&
        o.box.centerX > b.box.left &&
        o.box.centerX < b.box.right &&
        b.box.centerY < o.box.centerY);

Iterable<_Sized> _onTop(_Row row, Map<SeenBook, Book> books,
    Map<String, GivenSize> sizes) sync* {
  final some = [
    for (final b in row.books)
      if (_isOnTop(b, row)) b,
  ]..sort((a, b) => b.box.centerY.compareTo(a.box.centerY));
  for (final b in some) {
    if (books[b] case final book?) yield _Sized(b, book, sizes[book.id], flat: true);
  }
}

List<_Item> _contents(_Row row, Map<SeenBook, Book> books,
    Map<String, GivenSize> sizes, double perMetre) {
  final out = <_Item>[];
  var unknown = false;
  final standing = [
    for (final b in row.books)
      if (!_isOnTop(b, row)) b,
  ];
  for (var i = 0; i < standing.length; i++) {
    final seen = standing[i];
    if (!_lies(seen)) {
      final book = books[seen];
      if (book == null) {
        unknown = true;
        continue;
      }
      out.add(_Item(seen.box.centerX, [_Sized(seen, book, sizes[book.id], flat: false)],
          gapBefore: unknown));
      unknown = false;
      continue;
    }
    // A pile: the ones after it that lie over the same stretch.
    final pile = [seen];
    var box = seen.box;
    while (i + 1 < standing.length &&
        _lies(standing[i + 1]) &&
        standing[i + 1].box.left < box.right &&
        standing[i + 1].box.right > box.left) {
      pile.add(standing[++i]);
      box = box.union(standing[i].box);
    }
    final known = [
      for (final b in pile)
        if (books[b] case final book?) _Sized(b, book, sizes[book.id], flat: true),
    ];
    if (known.isEmpty) {
      unknown = true;
    } else {
      out.add(_Item(box.centerX, known, gapBefore: unknown));
      unknown = false;
    }
  }
  for (final o in row.ornaments) {
    if (propKindNamed(o.kind) case final kind?
        when kind.place == PropPlace.shelf) {
      out.add(_Item.prop(
          o.box.centerX, kind, _sizeOf(kind, o.box.height, perMetre)));
    }
  }
  for (final x in row.dividers) {
    // Next to an end it is the side of the bookcase, seen twice.
    final edge = 0.03 * row.box.width;
    if (x > row.box.left + edge && x < row.box.right - edge) {
      out.add(_Item.divider(x));
    }
  }
  // Stable, so books the photo could not tell apart keep their order.
  final order = [for (final (i, item) in out.indexed) (i, item)]
    ..sort((a, b) {
      final by = a.$2.seenX.compareTo(b.$2.seenX);
      return by != 0 ? by : a.$1.compareTo(b.$1);
    });
  return [for (final (_, item) in order) item];
}

/// The decoration called [name], or null when the app has none like it. The
/// kinds are read as they are, so one added later is found by its own name.
///
/// [onShelf] says where it was seen, for words that mean one thing on a shelf
/// and another beside it: a lamp, a clock, a picture. The kind's own
/// [PropKind.place] still decides where it goes.
PropKind? propKindNamed(String name, {bool onShelf = true}) {
  final word = name.toLowerCase().trim();
  if (word.isEmpty) return null;
  PropKind? exact(String word) {
    final plain = word.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    for (final kind in PropKind.values) {
      if (kind.name.toLowerCase() == plain) return kind;
    }
    return null;
  }

  final others = {
    'figurine': 'statuette', 'figure': 'statuette', 'statue': 'statuette', //
    'sculpture': 'statuette', 'bust': 'statuette',
    'flower': 'plant', 'flowers': 'plant', 'cactus': 'plant',
    'succulent': 'plant', 'pot': 'plant',
    'box': 'boxes', 'jar': 'vase', 'pitcher': 'vase', 'cup': 'mug',
    'cat': 'sleepingCat', 'sandglass': 'hourglass', 'speaker': 'radio',
    'flags': 'bunting', 'garland': 'bunting', 'chair': 'armchair',
    'stool': 'stepStool', 'ladder': 'stepStool', 'steps': 'stepStool',
    'lamp': onShelf ? 'tableLamp' : 'floorLamp',
    for (final picture in const ['photo', 'picture', 'frame', 'photograph'])
      picture: onShelf ? 'photoFrame' : 'framedPicture',
    'painting': 'framedPicture', 'poster': 'framedPicture',
    if (!onShelf) ...{'plant': 'floorPlant', 'clock': 'wallClock'},
  };
  PropKind? meant(String word) =>
      (others[word] == null ? null : exact(others[word]!)) ?? exact(word);
  if (meant(word) case final kind?) return kind;
  // "potted plant", "alarm clock", "small vase": the last word is the thing.
  for (final part in word.split(RegExp(r'[^a-z]+')).reversed) {
    if (part.isEmpty) continue;
    if (meant(part) case final kind?) return kind;
  }
  return null;
}

/// How large [kind] is drawn for something [pixels] high in the photo, within
/// what the editor allows.
({double w, double h}) _sizeOf(PropKind kind, double pixels, double perMetre) {
  final scale = (pixels / perMetre / kind.height)
      .clamp(kind.place.minScale, kind.place.maxScale);
  return (w: kind.width * scale, h: kind.height * scale);
}

/// How many pixels a metre of plank takes, or null when too few books say so.
///
/// From the middle of one standing book to the middle of the next is half of
/// each one's thickness. The boxes themselves are no use: on the device they
/// are drawn around the print, not around the book.
double? _fromThickness(List<_Row> rows, Map<SeenBook, Book> books,
    Map<String, GivenSize> sizes) {
  final found = <double>[];
  for (final row in rows) {
    for (var i = 1; i < row.books.length; i++) {
      final a = row.books[i - 1], b = row.books[i];
      if (_lies(a) || _lies(b)) continue;
      final first = books[a], second = books[b];
      if (first?.pageCount == null || second?.pageCount == null) continue;
      final metres = (_thickness(first!, sizes[first.id]) +
              _thickness(second!, sizes[second.id])) /
          2;
      final pixels = b.box.centerX - a.box.centerX;
      if (pixels > 1 && metres > 0.004) found.add(pixels / metres);
    }
  }
  if (found.length < 3) return null;
  found.sort();
  // An unread book between two makes them look far apart, never close.
  return found[(found.length - 1) * 2 ~/ 5];
}

/// The same from how tall the standing books are: rougher, as most heights are
/// only the usual one, but far better than guessing a bookcase.
double? _fromHeight(SeenBy by, List<_Row> rows, Map<SeenBook, Book> books,
    Map<String, GivenSize> sizes) {
  final found = <double>[
    for (final row in rows)
      for (final seen in row.books)
        if (books[seen] case final book? when seen.pose == SeenPose.upright)
          seen.box.height / _Sized(seen, book, sizes[book.id], flat: false).h,
  ]..sort();
  // On the device a box is as tall as the print. Among a few books there is one
  // printed nearly from end to end; a single one says little.
  if (found.length < (by == SeenBy.model ? 1 : 3) || found.last < 1) return null;
  return found[(found.length - 1) * 4 ~/ 5];
}

// --- Writing it --------------------------------------------------------------

/// Where the copy of a book comes from when a plan is applied.
enum CopySource {
  /// A copy the library has that stands in no room.
  unplaced,

  /// One in the room that is being replaced.
  sameRoom,

  /// One that stands in another room and would move here.
  elsewhere,

  /// The library has no copy to use, so one is added.
  added,
}

/// Which copy each book of [plan] would use, in the order of `plan.books`.
///
/// `placeBook` adds a copy every time, which is right for somebody dragging a
/// book from a list and wrong here: a photo shows books the person has, and most
/// of them are in the library already. So a copy that stands nowhere is used
/// first, then one from the room being replaced, then one from another room,
/// and only then is a copy added. A copy that is lent out is not on the shelf,
/// so it is never taken.
Future<List<({String? copyId, CopySource source, String? room})>> copiesFor(
  VellumDatabase db,
  PhotoRoomPlan plan, {
  String? replacing,
}) async {
  final ids = {for (final b in plan.books) b.book.id};
  final lent = {
    for (final l in await (db.select(db.loans)
          ..where((l) => l.returnedAt.isNull()))
        .get())
      l.copyId,
  };
  final rooms = {
    for (final e in await db.select(db.physicalEnvironments).get()) e.id: e.name,
  };
  final placedIn = {
    for (final p in await db.select(db.bookPlacements).get())
      p.copyId: p.environmentId,
  };
  final free = <String, List<PhysicalCopy>>{};
  for (final some in _chunks(ids.toList())) {
    final copies =
        await (db.select(db.physicalCopies)..where((c) => c.bookId.isIn(some)))
            .get();
    for (final c in copies) {
      if (!lent.contains(c.id)) free.putIfAbsent(c.bookId, () => []).add(c);
    }
  }
  CopySource sourceOf(PhysicalCopy c) {
    final room = placedIn[c.id];
    if (room == null) return CopySource.unplaced;
    return room == replacing ? CopySource.sameRoom : CopySource.elsewhere;
  }

  for (final copies in free.values) {
    copies.sort((a, b) {
      final by = sourceOf(a).index.compareTo(sourceOf(b).index);
      return by != 0 ? by : a.id.compareTo(b.id);
    });
  }
  return [
    for (final b in plan.books)
      if (free[b.book.id] case final left? when left.isNotEmpty)
        () {
          final copy = left.removeAt(0);
          return (
            copyId: copy.id,
            source: sourceOf(copy),
            room: rooms[placedIn[copy.id]],
          );
        }()
      else
        (copyId: null, source: CopySource.added, room: null),
  ];
}

Iterable<List<String>> _chunks(List<String> ids) sync* {
  for (var i = 0; i < ids.length; i += 500) {
    yield ids.sublist(i, math.min(i + 500, ids.length));
  }
}

/// The sizes given to [bookIds] where they stand now.
Future<Map<String, GivenSize>> givenSizes(
    VellumDatabase db, Iterable<String> bookIds) async {
  final out = <String, GivenSize>{};
  for (final some in _chunks(bookIds.toSet().toList())) {
    final rows = await (db.select(db.bookPlacements).join([
      innerJoin(db.physicalCopies,
          db.physicalCopies.id.equalsExp(db.bookPlacements.copyId)),
    ])
          ..where(db.physicalCopies.bookId.isIn(some)))
        .get();
    for (final row in rows) {
      final p = row.readTable(db.bookPlacements);
      if (p.format == null &&
          p.widthOverride == null &&
          p.heightOverride == null) {
        continue;
      }
      out[row.readTable(db.physicalCopies).bookId] = (
        format: p.format,
        thickness: p.widthOverride,
        height: p.heightOverride,
      );
    }
  }
  return out;
}

/// Writes [plan] as a new room called [name], or in place of everything in the
/// room [replacing]. One transaction: it lands whole or not at all. Replacing is
/// one step of the room's undo, which puts back every book, also into the rooms
/// they were taken from.
///
/// [moveFromOtherRooms] false leaves books that stand in another room where
/// they are, and out of this one. Replacing a room takes its books off the
/// shelves without deleting their copies: a copy may have a history of loans
/// and photos, and one that is not in the picture is still in the house.
///
/// Returns the room's id.
Future<String> applyPhotoRoom(
  LayoutRepository layout,
  PhotoRoomPlan plan, {
  String? name,
  String? replacing,
  bool moveFromOtherRooms = true,
}) async {
  assert((name == null) != (replacing == null));
  const uuid = Uuid();
  final db = layout.db;
  Future<String> write() async {
    final copies = await copiesFor(db, plan, replacing: replacing);
    final room = replacing ?? await layout.createEnvironment(name!);
    if (replacing != null) {
      await (db.delete(db.bookPlacements)
            ..where((p) => p.environmentId.equals(room)))
          .go();
      await (db.delete(db.physicalShelves)
            ..where((s) => s.environmentId.equals(room)))
          .go();
      await (db.delete(db.roomProps)..where((p) => p.environmentId.equals(room)))
          .go();
    }
    await layout.addBookcase(room, plan.segments);
    final left = <String>{};
    for (final (i, b) in plan.books.indexed) {
      final from = copies[i];
      if (from.source == CopySource.elsewhere) {
        if (!moveFromOtherRooms) continue;
        for (final p in await (db.select(db.bookPlacements)
              ..where((p) => p.copyId.equals(from.copyId!)))
            .get()) {
          left.add(p.environmentId);
        }
        await (db.delete(db.bookPlacements)
              ..where((p) => p.copyId.equals(from.copyId!)))
            .go();
      }
      final copyId = from.copyId ?? uuid.v4();
      if (from.copyId == null) {
        await db.into(db.physicalCopies).insert(
              PhysicalCopiesCompanion.insert(id: copyId, bookId: b.book.id),
            );
      }
      await db.into(db.bookPlacements).insert(
            BookPlacementsCompanion.insert(
              id: uuid.v4(),
              environmentId: room,
              copyId: copyId,
              x: b.x,
              y: b.y,
              rotation: Value(b.flat ? 90 : 0),
              format: Value(b.size?.format),
              widthOverride: Value(b.size?.thickness),
              heightOverride: Value(b.size?.height),
            ),
          );
    }
    for (final p in plan.props) {
      // In the colour the kind comes in, which `addProp` gives it.
      await layout.addProp(room,
          kind: p.kind, x: p.x, y: p.y, width: p.width, height: p.height);
    }
    for (final id in {room, ...left}) {
      await layout.markDirty(id);
    }
    return room;
  }

  // Replacing is one step of the open room; a new room has nothing to go back
  // to.
  if (replacing == null) return db.transaction(write);
  return layout.recordStep(replacing, write, bringing: {
    for (final some in _chunks({for (final b in plan.books) b.book.id}.toList()))
      for (final copy in await (db.select(db.physicalCopies)
            ..where((c) => c.bookId.isIn(some)))
          .get())
        copy.id,
  });
}
