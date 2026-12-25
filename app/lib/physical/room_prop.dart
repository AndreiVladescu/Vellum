import 'dart:math' as math;

export 'prop_art.dart' show PropArt;

/// Where a decoration belongs, which is what decides how it behaves.
enum PropPlace {
  /// Stands on a shelf, takes up room on it, and falls like a book.
  shelf,

  /// Hangs where it is put. Nothing holds it up and nothing goes round it.
  wall,

  /// Stands on the floor line. Books don't go round it either.
  floor;

  /// How much smaller and larger than its real size a decoration may be made.
  double get minScale => switch (this) { shelf => 0.6, wall => 0.5, floor => 0.7 };
  double get maxScale => switch (this) { shelf => 1.6, wall => 2.5, floor => 1.5 };
}

/// What a decoration is drawn between, back to front.
enum PropLayer {
  /// Against the wall, with the furniture drawn over it: a picture that a
  /// bookcase stands in front of.
  behindShelves,

  /// Over the planks and under the spines.
  behindBooks,

  /// Over everything.
  front,
}

/// The colours a decoration can be given besides the room's own. Mid tones:
/// each has to show on parchment and on the dark themes' near-black walls, so
/// there is no white and no black.
enum PropColor {
  sand(0xFFCDB68F),
  brass(0xFFC2983F),
  terracotta(0xFFB9623F),
  berry(0xFF97404F),
  moss(0xFF71854F),
  sea(0xFF3E8386),
  blue(0xFF4C69A6),
  walnut(0xFF85603F),
  slate(0xFF6B7682);

  const PropColor(this.argb);

  /// What `room_props.color` stores.
  final int argb;
}

/// The things that decorate a room: ornaments next to the books (next features
/// #10, stage 2), and what hangs on the wall or stands on the floor.
///
/// **Drawn, not shipped.** Each is a few dozen shapes (`prop_art.dart`) rather
/// than an image: nothing to license, nothing to bundle, no pixelation at any
/// zoom, and each one takes a colour from the room rather than bringing its own
/// lighting to argue with everything else. That last part is what usually makes
/// a decorated room look like a collage.
///
/// The names are stored and published, so they are never renamed. They and
/// [about] are plain English, enough to pick one by from a description.
enum PropKind {
  statuette('Statuette',
      about: 'a small sculpted bust on a plinth',
      natural: PropColor.sand,
      width: 0.08, height: 0.18),
  // Leaves overhang the pot, so what books must avoid is much narrower than
  // what is drawn — see `solidWidthFraction`.
  plant('Small plant',
      about: 'an upright leafy plant in a small pot',
      natural: PropColor.terracotta,
      width: 0.16,
      height: 0.24,
      solidWidthFraction: 0.55),
  vase('Vase',
      about: 'an empty vase with a narrow neck',
      natural: PropColor.terracotta,
      width: 0.11,
      height: 0.22,
      solidWidthFraction: 0.8),
  clock('Clock',
      about: 'a small round desk clock on two feet',
      natural: PropColor.berry,
      width: 0.13, height: 0.13),
  boxes('Stack of boxes',
      about: 'two storage boxes, one on the other',
      natural: PropColor.walnut,
      width: 0.22, height: 0.14),

  /// The one with a job as well as a look: books stop at it, like a divider.
  bookend('Bookend',
      about: 'an upright metal plate that holds books up',
      natural: PropColor.slate,
      width: 0.02,
      height: 0.15),

  photoFrame('Photo frame',
      about: 'a framed photo standing on a shelf',
      natural: PropColor.walnut,
      width: 0.13, height: 0.18),
  candle('Candle',
      about: 'a lit candle in a dish with a handle',
      natural: PropColor.brass,
      width: 0.10, height: 0.17),
  tableLamp('Table lamp',
      about: 'a small lamp with a round base and a fabric shade',
      natural: PropColor.brass,
      width: 0.20,
      height: 0.33,
      solidWidthFraction: 0.65),
  globe('Globe',
      about: 'a world globe on a stand',
      natural: PropColor.blue,
      width: 0.20,
      height: 0.28,
      solidWidthFraction: 0.85),
  sleepingCat('Sleeping cat',
      about: 'a cat curled up asleep',
      natural: PropColor.slate,
      width: 0.34, height: 0.16),
  mug('Mug',
      about: 'a mug with a handle',
      natural: PropColor.sea,
      width: 0.12, height: 0.10),
  trailingPlant('Trailing plant',
      about: 'a potted plant whose stems hang down over the shelf edge',
      natural: PropColor.sand,
      width: 0.24,
      height: 0.17,
      solidWidthFraction: 0.55,
      overhang: 1.0),
  hourglass('Hourglass',
      about: 'a sand timer in a wooden frame',
      natural: PropColor.walnut,
      width: 0.09, height: 0.17),
  radio('Radio',
      about: 'an old radio with a dial and a handle',
      natural: PropColor.walnut,
      width: 0.27,
      height: 0.19),
  camera('Camera',
      about: 'an old film camera with a round lens',
      natural: PropColor.slate,
      width: 0.14,
      height: 0.10),

  framedPicture('Framed picture',
      about: 'a painting or poster in a frame, hung on the wall',
      natural: PropColor.walnut,
      place: PropPlace.wall,
      width: 0.50,
      height: 0.40),
  wallClock('Wall clock',
      about: 'a large round clock hung on the wall',
      natural: PropColor.brass,
      place: PropPlace.wall,
      width: 0.30,
      height: 0.30),
  bunting('Bunting',
      about: 'a string of small triangular flags along the wall',
      natural: PropColor.berry,
      place: PropPlace.wall,
      width: 1.20,
      height: 0.28),
  hangingPlant('Hanging plant',
      about: 'a plant in a pot hung from a cord',
      natural: PropColor.sand,
      place: PropPlace.wall,
      width: 0.38,
      height: 0.75),

  floorPlant('Floor plant',
      about: 'a tall plant with large leaves in a floor pot',
      natural: PropColor.terracotta,
      place: PropPlace.floor,
      width: 0.65,
      height: 1.15),
  floorLamp('Floor lamp',
      about: 'a tall standing lamp on a thin pole',
      natural: PropColor.brass,
      place: PropPlace.floor,
      width: 0.42,
      height: 1.55),
  armchair('Armchair',
      about: 'an upholstered reading chair with arms',
      natural: PropColor.moss,
      place: PropPlace.floor,
      width: 0.84,
      height: 0.90),
  stepStool('Step stool',
      about: 'low wooden library steps with three treads',
      natural: PropColor.walnut,
      place: PropPlace.floor,
      width: 0.46,
      height: 0.62);

  const PropKind(
    this.label, {
    required this.about,
    required this.natural,
    required this.width,
    required this.height,
    this.place = PropPlace.shelf,
    this.solidWidthFraction = 1.0,
    this.overhang = 0,
  });

  final String label;

  /// What it looks like, in one plain English line. Not shown to anyone: it is
  /// for whoever has to match a thing in a photo to a kind.
  final String about;

  final PropPlace place;

  /// The colour a new one starts out in. A plant's is its pot's; the leaves are
  /// green in any colour.
  final PropColor natural;

  /// How far the drawing hangs below the foot, as a fraction of the height.
  /// Only for show: nothing is pushed or caught by it.
  final double overhang;

  /// Real sizes in metres. The room is drawn to scale, so a prop that is
  /// roughly the wrong size next to a paperback is immediately obvious.
  final double width;
  final double height;

  /// How much of the drawn width books actually have to keep clear.
  ///
  /// Until this existed a prop's **artwork was its collider**: the box it was
  /// painted in was the box books were pushed out of, so nothing could
  /// overhang its own footprint. A plant's leaves and a vase's shoulder are
  /// exactly the cases where that reads wrong — a book tucked under the leaves
  /// is what a real shelf looks like, and refusing it left a suspicious gap.
  ///
  /// A fraction rather than a second stored size, so it holds when a prop is
  /// resized, and needs no migration: the *drawn* footprint is still what the
  /// database keeps.
  final double solidWidthFraction;

  /// The part of a prop at [x] of [drawnWidth] that books must avoid,
  /// horizontally centred within the artwork.
  ///
  /// Centred because every prop here is drawn about its own vertical axis; a
  /// prop whose mass sat off-centre would want its own offset.
  ({double x, double w}) solidSpan(double x, double drawnWidth) {
    final w = drawnWidth * solidWidthFraction;
    return (x: x + (drawnWidth - w) / 2, w: w);
  }

  /// Whether books have to make room for it. A thing standing on a shelf takes
  /// up shelf; one on the wall or the floor must never push a book about.
  bool get blocksBooks => place == PropPlace.shelf;

  /// Which layer it is drawn in, and so which it is grabbed in.
  PropLayer layerOf({required bool inFront}) => inFront
      ? PropLayer.front
      : place == PropPlace.shelf
          ? PropLayer.behindBooks
          : PropLayer.behindShelves;

  /// Where one let go at ([x], [y]) stays, or null for a kind that has to
  /// settle onto a shelf instead. World metres, bottom-left corner, Y up.
  ({double x, double y})? restingAt(double x, double y) => switch (place) {
        PropPlace.shelf => null,
        PropPlace.wall => (x: x, y: math.max(0, y)),
        PropPlace.floor => (x: x, y: 0),
      };

  /// The kind called [raw], or null when this version has none by that name.
  static PropKind? tryParse(String? raw) => _byName[raw];
  static final _byName = values.asNameMap();

  /// An unknown kind from a newer version still occupies its space rather than
  /// vanishing, which would silently let books overlap it. Only shelf kinds can
  /// arrive unknown: a published document lists the others apart, and a reader
  /// leaves out the ones it has never heard of (`layout_doc.dart`).
  static PropKind parse(String? raw) => tryParse(raw) ?? PropKind.boxes;
}

/// The nearest place to ([x], [y]) where a box of [w] by [h] touches nothing in
/// [taken], within [view], or null when there is none.
///
/// For hanging a picture or standing a chair without putting it behind a
/// bookcase, where it would seem that nothing had been added. All boxes are in
/// world metres; ([x], [y]) is the wanted bottom-left corner. [onFloor] keeps
/// the search to the floor line.
({double x, double y})? freeSpotNear({
  required double x,
  required double y,
  required double w,
  required double h,
  required ({double left, double right, double bottom, double top}) view,
  required List<({double x, double y, double w, double h})> taken,
  bool onFloor = false,
}) {
  const step = 0.05;
  ({double x, double y})? best;
  var bestDistance = double.infinity;
  final firstY = onFloor ? 0.0 : math.max(0.0, view.bottom);
  final lastY = onFloor ? 0.0 : view.top - h;
  for (var py = firstY; py <= lastY + 1e-9; py += step) {
    for (var px = view.left; px <= view.right - w + 1e-9; px += step) {
      final distance = (px - x) * (px - x) + (py - y) * (py - y);
      if (distance >= bestDistance) continue;
      final free = taken.every((t) =>
          px + w <= t.x ||
          px >= t.x + t.w ||
          py + h <= t.y ||
          py >= t.y + t.h);
      if (!free) continue;
      best = (x: px, y: py);
      bestDistance = distance;
    }
  }
  return best;
}
