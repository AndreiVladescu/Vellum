import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../book_detail/book_detail_page.dart';
import '../data/database.dart';
import '../data/external_open.dart';
import '../data/library_repository.dart';
import '../l10n/gen/app_localizations.dart';
import '../l10n/labels.dart';
import '../reader/reader_hotkeys.dart';
import '../settings/app_settings.dart';
import '../shelf/shelf_view.dart' show SpineFace;
import '../shortcuts.dart';
import 'book_picker.dart';
import 'bookcase_template.dart';
import 'room_gestures.dart';
import 'room_history.dart';
import 'bulk_place.dart';
import 'history_buttons.dart';
import 'labels.dart';
import 'locate.dart';
import 'make_room.dart';
import 'photo/shelf_photo_page.dart';
import 'physical_metrics.dart';
import 'placement_toolbar.dart';
import 'prop_sheets.dart';
import 'room_backdrop.dart';
import 'room_measure.dart';
import 'room_painter.dart';
import 'room_prop.dart';
import 'room_semantics.dart';
import 'settle.dart';
import 'shelf_snap.dart';
import 'stacks.dart';
import 'stocktake_page.dart';
import 'shelf_dialogs.dart';

/// A book's footprint (width × height) in metres, after rotation.
typedef _Foot = ({double w, double h});

Color? _colorOrNull(int? argb) => argb == null ? null : Color(argb);

/// A book on a shelf with everything lying on it, and how far that reaches.
typedef _Stack = ({
  String id,
  PlacedBook lead,
  List<PlacedBook> books,
  double left,
  double right,
});

/// How thick an upright is treated as being when it comes to books bumping into
/// it (metres). A panel or divider is drawn from a single X, so without this it
/// would have no width to collide with — 18 mm is what a shelf board actually
/// measures.
const _barrierThickness = 0.018;

/// The shelf editor: a front-elevation, to-scale view of one physical
/// environment. Pan and pinch-zoom the room; drag books so they rest on the
/// nearest shelf or on top of another book (no overlaps); tap a book to rotate,
/// resize, or remove it. Everything is stored in metres.
class EnvironmentEditorPage extends StatefulWidget {
  const EnvironmentEditorPage({
    super.key,
    required this.repository,
    required this.settings,
    required this.environmentId,
    required this.environmentName,
    this.focusPlacementId,
  });

  final LibraryRepository repository;
  final AppSettingsStore settings;
  final String environmentId;
  final String environmentName;

  /// A placement to pan to and pulse once the room is on screen — how *Find my
  /// copy* (plan 5 #28) arrives here.
  final String? focusPlacementId;

  @override
  State<EnvironmentEditorPage> createState() => _EnvironmentEditorPageState();
}

class _EnvironmentEditorPageState extends State<EnvironmentEditorPage>
    with SingleTickerProviderStateMixin {
  // Camera: pixels-per-metre and the screen offset of world (0, 0). World Y is
  // up, so screen Y is flipped in the transforms below.
  double _scale = 300;

  /// The screen offset of world (0, 0), published to the parts that move with
  /// it — the room painter and the translated layer holding every book and
  /// prop — so a pan moves them without rebuilding anything
  /// (docs/PERFORMANCE.md). Null until the canvas has a size.
  final ValueNotifier<Offset?> _originVN = ValueNotifier(null);
  Offset? get _origin => _originVN.value;
  set _origin(Offset? value) => _originVN.value = value;
  double _canvasHeight = 0;
  static const _minScale = 40.0;
  static const _maxScale = 1600.0;

  // Latest stream data, so gesture callbacks can hit-test.
  List<PhysicalShelf> _shelves = const [];
  List<PlacedBook> _placed = const [];

  /// Books in the trash that still have a place here. Never drawn or counted,
  /// but their spot stays taken and they move with their shelf, so a restored
  /// book comes back where it stood.
  List<PlacedBook> _trashed = const [];
  List<PlacedBook>? _lastPlaced;

  static bool _isTrashed(PlacedBook pb) => pb.book.deletedAt != null;

  /// Everything that takes up shelf, seen or not.
  List<PlacedBook> get _standing => [..._placed, ..._trashed];
  List<RoomProp> _props = const [];

  /// The prop being dragged, and where it currently is. Kept separate from the
  /// book drag: a prop has no placement, no copy and no rotation, and merging
  /// the two paths would mean a null check on every line of both.
  String? _dragPropId;
  Offset _propDragPos = Offset.zero;

  String? _selectedId;


  /// Segment ids picked while building a group by hand. Non-null means the
  /// "choose the parts" mode is on.
  Set<String>? _grouping;

  // Gesture bookkeeping.
  String? _dragId; // placement being dragged (null = panning/zooming)
  Offset _dragPos = Offset.zero; // dragged book's world bottom-left
  Offset _grabWorld = Offset.zero;
  Offset _bookStart = Offset.zero;
  bool _moved = false;

  /// The fingers on the canvas, and where the first of them was put down. A
  /// gesture is only recognised some way on, 36 px for a finger, by when it has
  /// left the thin spine or plank it was aimed at.
  final _fingers = <int>{};
  Offset? _pressedAt;

  /// Whether a second finger joined since: from then on, until all are lifted,
  /// they move the camera and nothing in the room.
  bool _severalFingers = false;

  void _onPointerDown(PointerDownEvent event) {
    if (_fingers.isEmpty) {
      _pressedAt = event.localPosition;
      _severalFingers = false;
    }
    _fingers.add(event.pointer);
    if (_fingers.length > 1) _severalFingers = true;
  }

  double _camStartScale = 1;
  Offset _camWorldFocal = Offset.zero;
  // Shelf dragging.
  String? _dragShelfId;
  PhysicalShelf? _shelfStart;
  /// The segments moving with the one being dragged (its bookcase, or just it).
  List<PhysicalShelf> _dragGroup = const [];
  Offset _shelfGrabWorld = Offset.zero;
  Offset _shelfDelta = Offset.zero; // world offset applied while dragging
  // Placement ids of the books resting on the shelf being dragged, so they ride
  // along with it — live via [_shelfDeltaVN], then persisted on release.
  Set<String> _ridingIds = const {};
  /// Props standing on the shelf being dragged. They ride it exactly as the
  /// books do — an ornament that stayed put while the shelf slid out from
  /// under it would be the one thing in the room ignoring gravity.
  Set<String> _ridingPropIds = const {};

  // In-flight drag positions, published without a whole-canvas setState: the
  // dragged book's overlay listens to [_dragPosVN], and the room painter
  // repaints from [_shelfDeltaVN]. A single setState enters "drag mode" on the
  // first real movement; every frame after that only pokes a notifier.
  final ValueNotifier<Offset> _dragPosVN = ValueNotifier(Offset.zero);
  final ValueNotifier<Offset> _shelfDeltaVN = ValueNotifier(Offset.zero);

  // ---- find, search and snapshot (plan 5 #28) -----------------------------

  /// The in-room filter. Non-matching books are *dimmed*, never hidden: a room
  /// with holes in it stops being a picture of your shelves.
  final _search = TextEditingController();
  String _query = '';
  bool _searchOpen = false;

  /// Authors, for the filter — the field would be useless if typing a surname
  /// matched nothing. Watched rather than fetched so a rename shows up.
  Map<String, List<String>> _authorsByBook = const {};
  StreamSubscription<Map<String, List<String>>>? _authorsSub;

  /// The placement being pulsed after a *Find my copy*, and the animation that
  /// draws the ring. One-shot: it runs three times and stops, because a marker
  /// that pulses forever becomes part of the furniture.
  String? _pulseId;
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );
  bool _didFocus = false;

  /// Wraps the canvas so it can be captured as a PNG.
  final GlobalKey _canvasKey = GlobalKey();

  // ---- room realism (plan 5 #29) ------------------------------------------

  /// The decoded backdrop photo, and the row it came from. Decoded once and
  /// held rather than re-read per frame: a wall photo is megabytes, and the
  /// painter runs on every pan.
  ui.Image? _backdrop;

  /// The photo's own pixel size; [_backdrop] may be a smaller decode of it.
  Size? _backdropSource;
  PhysicalEnvironment? _environment;

  /// The measure tool. Non-null `_measureFrom` means the tool is armed; the
  /// two points are world metres.
  bool _measuring = false;
  Offset? _measureFrom;
  Offset? _measureTo;

  /// The room's three streams, made once. Made in `build`, they were new
  /// streams on every rebuild — every zoom step, every selection — and each
  /// new one re-ran its query (the books one joins every placement to its
  /// book) and rebuilt the page again when the answer came.
  late final Stream<List<PhysicalShelf>> _shelvesStream =
      repo.layout.watchShelves(widget.environmentId);
  late final Stream<List<PlacedBook>> _placedStream =
      repo.layout.watchPlacedBooks(widget.environmentId, withTrashed: true);
  late final Stream<List<RoomProp>> _propsStream =
      repo.layout.watchProps(widget.environmentId);

  /// What this room can take back, from when it was opened.
  late final RoomHistory _history;

  /// Runs [change] as one step of [_history] — see
  /// [LayoutRepository.recordStep].
  Future<T> _step<T>(Future<T> Function() change) =>
      repo.layout.recordStep(widget.environmentId, change);

  Future<void> _undo() => _walkHistory(repo.layout.undo);
  Future<void> _redo() => _walkHistory(repo.layout.redo);

  Future<void> _walkHistory(Future<bool> Function(String) walk) async {
    // Not while something is held: it would be let go into another room.
    if (_dragId != null || _dragShelfId != null || _dragPropId != null) return;
    if (!await walk(widget.environmentId)) return;
    // The room's colours are read once, not watched like the rest.
    final environment = await repo.layout.environment(widget.environmentId);
    if (mounted) setState(() => _environment = environment);
  }

  /// Ctrl+Z, Ctrl+Shift+Z and Ctrl+Y, wherever the focus is: a click on the
  /// canvas or in a menu leaves it anywhere. A text field keeps its own undo.
  bool _onHistoryKey(KeyEvent event) {
    if (event is KeyUpEvent ||
        !mounted ||
        ModalRoute.of(context)?.isCurrent == false ||
        ReaderHotkeys.editableHasFocus()) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isAltPressed ||
        !(usesMetaModifier ? keys.isMetaPressed : keys.isControlPressed)) {
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyZ) {
      keys.isShiftPressed ? _redo() : _undo();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyY && !keys.isShiftPressed) {
      _redo();
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    _history = repo.layout.openHistory(widget.environmentId);
    HardwareKeyboard.instance.addHandler(_onHistoryKey);
    _authorsSub = repo.watchAuthorsByBook().listen((byBook) {
      if (mounted) setState(() => _authorsByBook = byBook);
    });
    _loadEnvironment();
  }

  /// Reads the room row and decodes its backdrop, if any.
  Future<void> _loadEnvironment() async {
    final environment = await repo.layout.environment(widget.environmentId);
    if (!mounted) return;
    setState(() => _environment = environment);
    await _loadBackdrop(environment?.backdropPath);
  }

  Future<void> _loadBackdrop(String? relativePath) async {
    if (relativePath == null) {
      // Dispose the old one: an image held after its row is gone is a leak the
      // size of a photo.
      _backdrop?.dispose();
      if (mounted) setState(() => _backdrop = null);
      return;
    }
    try {
      final file = File(p.join(repo.dataDir.path, relativePath));
      final bytes = await file.readAsBytes();
      final decoded = await decodeBackdrop(bytes);
      if (!mounted) {
        decoded.image.dispose();
        return;
      }
      _backdrop?.dispose();
      setState(() {
        _backdrop = decoded.image;
        _backdropSource = decoded.sourceSize;
      });
    } catch (_) {
      // A missing or unreadable photo draws nothing rather than failing the
      // room — the geometry is the part that matters.
      if (mounted) setState(() => _backdrop = null);
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHistoryKey);
    repo.layout.closeHistory(widget.environmentId);
    _backdrop?.dispose();
    _authorsSub?.cancel();
    _search.dispose();
    _pulse.dispose();
    _dragPosVN.dispose();
    _shelfDeltaVN.dispose();
    _decodeTimer?.cancel();
    _originVN.dispose();
    super.dispose();
  }

  LibraryRepository get repo => widget.repository;

  Offset _worldToScreen(Offset w) =>
      Offset(_origin!.dx + w.dx * _scale, _origin!.dy - w.dy * _scale);

  /// Where world point [w] sits in the translated layer the books and props
  /// are drawn in: the screen position without the camera's offset, which the
  /// layer adds as a transform.
  Offset _worldToLayer(Offset w) => Offset(w.dx * _scale, -w.dy * _scale);

  Offset _screenToWorld(Offset s) =>
      Offset((s.dx - _origin!.dx) / _scale, (_origin!.dy - s.dy) / _scale);

  _Foot _foot(Book b, int rot, String? fmt, double? wo, double? ho) {
    final format = BookFormat.byKey(fmt);
    final t = PhysicalMetrics.thickness(b, format: format, override: wo);
    final h = PhysicalMetrics.height(b, format: format, override: ho);
    return rot == 0 ? (w: t, h: h) : (w: h, h: t);
  }

  _Foot _footOf(PlacedBook pb) => _foot(
        pb.book,
        pb.placement.rotation,
        pb.placement.format,
        pb.placement.widthOverride,
        pb.placement.heightOverride,
      );

  Rect _screenRectOf(PlacedBook pb) {
    final f = _footOf(pb);
    final topLeft = _worldToScreen(
      Offset(pb.placement.x, pb.placement.y + f.h),
    );
    return topLeft & Size(f.w * _scale, f.h * _scale);
  }

  // A grab band around a shelf's plank, so the thin line is easy to hit.
  /// A grab band around a segment, thin in whichever direction the segment is
  /// thin.
  ///
  /// This used to assume every segment was horizontal — it built a band across
  /// the top edge — so once uprights gained a real vertical extent, a side
  /// panel or divider was only clickable in a 12×22 box at its very top. In
  /// practice that meant they could not be selected or dragged at all.
  Rect _shelfHitRect(PhysicalShelf s) {
    final p1 = _worldToScreen(Offset(s.x1, s.y1));
    final p2 = _worldToScreen(Offset(s.x2, s.y2));
    final bounds = Rect.fromPoints(p1, p2);
    // Inflate to a comfortable target in both axes: a 1px line is not something
    // anyone can hit with a finger, and the bound is *at least* this thick
    // rather than exactly it, so a wide shelf stays wide.
    const grab = 11.0;
    return Rect.fromLTRB(
      bounds.left - grab,
      bounds.top - grab,
      bounds.right + grab,
      bounds.bottom + grab,
    );
  }

  /// The uprights books can be bracketed by — side panels and dividers with a
  /// real vertical extent. [exceptId] leaves out the segment being moved.
  List<Upright> _uprights({String? exceptId}) => [
        for (final s in _shelves)
          if (s.id != exceptId &&
              !ShelfKind.parse(s.kind).holdsBooks &&
              (s.y2 - s.y1).abs() > 1e-9)
            (
              x: (s.x1 + s.x2) / 2,
              bottom: math.min(s.y1, s.y2),
              top: math.max(s.y1, s.y2),
            ),
      ];

  /// Every segment that moves with [s] — its whole bookcase when it is part of
  /// one, otherwise just itself.
  List<PhysicalShelf> _groupOf(PhysicalShelf s) {
    final group = s.groupId;
    if (group == null) return [s];
    return [
      for (final other in _shelves)
        if (other.groupId == group) other,
    ];
  }

  /// Every standing book as a box, for the arithmetic in `stacks.dart` and
  /// `make_room.dart`.
  List<StandingBook> get _boxes => [
        for (final pb in _standing)
          () {
            final f = _footOf(pb);
            return (
              id: pb.placement.id,
              x: pb.placement.x,
              y: pb.placement.y,
              w: f.w,
              h: f.h,
            );
          }(),
      ];

  /// Everything the shelves in [parts] carry: the books on them, whatever is
  /// stacked on those, and the ornaments on either.
  ({List<PlacedBook> books, List<RoomProp> props}) _carriedBy(
    Iterable<PhysicalShelf> parts,
  ) {
    final ids = withStacks({
      for (final part in parts)
        for (final pb in _ridersOf(part)) pb.placement.id,
    }, lyingOn(_boxes));
    final books = [
      for (final pb in _standing)
        if (ids.contains(pb.placement.id)) pb,
    ];
    final propIds = {
      for (final part in parts)
        for (final prop in _propRidersOf(part)) prop.id,
      for (final prop in _props)
        if (books.any((pb) => _standsOn(prop, pb))) prop.id,
    };
    return (
      books: books,
      props: [
        for (final prop in _props)
          if (propIds.contains(prop.id)) prop,
      ],
    );
  }

  bool _standsOn(RoomProp prop, PlacedBook pb) {
    final f = _footOf(pb);
    return PropKind.parse(prop.kind).blocksBooks &&
        (prop.y - pb.placement.y - f.h).abs() <= 0.002 &&
        prop.x + prop.widthM > pb.placement.x &&
        prop.x < pb.placement.x + f.w;
  }

  /// The props resting on shelf [s], by the same test the books use.
  List<RoomProp> _propRidersOf(PhysicalShelf s) {
    final seg = SettleSegment(x1: s.x1, y1: s.y1, x2: s.x2, y2: s.y2);
    return [
      for (final prop in _props)
        if (PropKind.parse(prop.kind).blocksBooks && restsOnShelf(
          SettleBox(x: prop.x, y: prop.y, w: prop.widthM, h: prop.heightM),
          seg,
        ))
          prop,
    ];
  }

  /// The placed books resting on shelf [s] itself; see [_carriedBy] for all
  /// that travels with it.
  List<PlacedBook> _ridersOf(PhysicalShelf s) {
    final seg = SettleSegment(x1: s.x1, y1: s.y1, x2: s.x2, y2: s.y2);
    return [
      for (final pb in _standing)
        if (restsOnShelf(
          SettleBox(
            x: pb.placement.x,
            y: pb.placement.y,
            w: _footOf(pb).w,
            h: _footOf(pb).h,
          ),
          seg,
        ))
          pb,
    ];
  }

  /// Keep a shelf move on or above the floor (y = 0): a horizontal shelf can't
  /// be dragged below the ground, nor can any part of its bookcase. The room is
  /// open sideways, so x is free.
  Offset _clampShelfDelta(Offset delta) {
    final base =
        _dragGroup.map((s) => math.min(s.y1, s.y2)).reduce(math.min);
    final dy = base + delta.dy < 0 ? -base : delta.dy;
    return Offset(delta.dx, dy);
  }

  // ---- camera -------------------------------------------------------------

  /// The zoom the covers were last decoded for, while a zoom is running; null
  /// when none is. A pinch or wheel burst changes the spines' height on every
  /// step, and each bucket it crosses decodes and uploads every cover again —
  /// ~2,000 decodes in the profiling zoom. So the decode keeps the size from
  /// before the burst, the GPU scales it, and it is redone once, a moment
  /// after the last step.
  double? _decodeScale;
  Timer? _decodeTimer;

  void _holdDecode() {
    _decodeScale ??= _scale;
    _decodeTimer?.cancel();
    _decodeTimer = Timer(const Duration(milliseconds: 250), () {
      _decodeTimer = null;
      if (mounted) setState(() => _decodeScale = null);
    });
  }

  void _zoomAt(Offset focal, double factor) {
    final newScale = (_scale * factor).clamp(_minScale, _maxScale);
    final worldFocal = _screenToWorld(focal);
    _holdDecode();
    setState(() {
      _scale = newScale;
      _origin = Offset(
        focal.dx - worldFocal.dx * newScale,
        focal.dy + worldFocal.dy * newScale,
      );
    });
  }

  void _onScaleStart(ScaleStartDetails d) {
    _moved = false;
    final cameraOnly = _severalFingers || d.pointerCount > 1;
    final focal =
        cameraOnly ? d.localFocalPoint : _pressedAt ?? d.localFocalPoint;
    // The measure tool takes over the canvas while it is armed (plan 5 #29):
    // one drag, one distance. A modeless gesture would have to compete with
    // pan, zoom, drag-a-book and drag-a-shelf, and lose.
    if (_measuring) {
      setState(() {
        _measureFrom = _screenToWorld(focal);
        _measureTo = _measureFrom;
      });
      return;
    }
    // Topmost book under the finger, if any.
    _dragId = null;
    _dragShelfId = null;
    _dragPropId = null;
    _dragGroup = const [];
    _ridingIds = const {};
    _ridingPropIds = const {};

    _camStartScale = _scale;
    _camWorldFocal = _screenToWorld(d.localFocalPoint);
    if (cameraOnly) return;
    // A prop drawn in front of the books is grabbed before them, so the
    // hit-test matches what is on top — the same order the painter uses.
    for (final prop in _props.reversed) {
      if (prop.inFront && _propRect(prop).contains(focal)) {
        _dragPropId = prop.id;
        _propDragPos = Offset(prop.x, prop.y);
        _grabWorld = _screenToWorld(focal) - _propDragPos;
        break;
      }
    }

    // Whether the press landed on a book at all, selected or not — see
    // `bookAcceptsDrag`. A book that refuses the drag still swallows it, so
    // the press pans the room instead of reaching the prop behind the book.
    var onABook = false;
    for (final pb in _placed.reversed) {
      if (_dragPropId != null) break;
      if (_screenRectOf(pb).contains(focal)) {
        onABook = true;
        if (bookAcceptsDrag(
          bookId: pb.placement.id,
          selectedBookId: _selectedId,
        )) {
          _dragId = pb.placement.id;
          _bookStart = Offset(pb.placement.x, pb.placement.y);
          _grabWorld = _screenToWorld(focal);
          _dragPos = _bookStart;
        }
        break;
      }
    }
    // A prop, before the shelf it is standing on — it is drawn on top, so it
    // should be grabbed first.
    if (_dragId == null && _dragPropId == null && !onABook) {
      final prop = _propAt(focal, PropLayer.behindBooks) ??
          // What is behind the shelves is out of reach under a plank.
          (_shelves.any((s) => _shelfHitRect(s).contains(focal))
              ? null
              : _propAt(focal, PropLayer.behindShelves));
      if (prop != null) {
        _dragPropId = prop.id;
        _propDragPos = Offset(prop.x, prop.y);
        _grabWorld = _screenToWorld(focal) - _propDragPos;
      }
    }
    // Otherwise a shelf — any shelf can be dragged, and the books resting on it
    // ride along (captured here so they follow live and persist on release).
    if (_dragId == null && _dragPropId == null && !onABook) {
      for (final s in _shelves.reversed) {
        if (_shelfHitRect(s).contains(focal)) {
          // Anchored is the default, so a left-click on a shelf pans the room
          // rather than dragging the furniture. Unanchor it from its menu
          // first — see `PhysicalShelves.anchored`.
          if (s.anchored) continue;
          _dragShelfId = s.id;
          _shelfStart = s;
          _shelfGrabWorld = _screenToWorld(focal);
          _shelfDelta = Offset.zero;
          // A bookcase moves as one, and everything standing on any of its
          // shelves rides along — dragging a side panel and leaving the shelves
          // behind would be a very surprising way to take a bookcase apart.
          _dragGroup = _groupOf(s);
          final riding = _carriedBy(_dragGroup);
          _ridingIds = {for (final pb in riding.books) pb.placement.id};
          _ridingPropIds = {for (final prop in riding.props) prop.id};
          break;
        }
      }
    }
  }

  /// While the parts of a new bookcase are being picked, ticks or unticks the
  /// segment under [focal]. False when none are being picked.
  bool _pickAt(Offset focal) {
    final picking = _grouping;
    if (picking == null) return false;
    for (final s in _shelves.reversed) {
      if (_shelfHitRect(s).contains(focal)) {
        setState(() {
          if (!picking.remove(s.id)) picking.add(s.id);
        });
        break;
      }
    }
    return true;
  }

  /// Selects the topmost book under [focal], or clears the selection when the
  /// tap lands on anything else.
  void _selectAt(Offset focal) {
    if (_pickAt(focal)) return;
    for (final pb in _placed.reversed) {
      if (_screenRectOf(pb).contains(focal)) {
        setState(() => _selectedId = pb.placement.id);
        return;
      }
    }
    setState(() => _selectedId = null);
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    final focal = d.localFocalPoint;
    if (_measuring && _measureFrom != null) {
      setState(() => _measureTo = _screenToWorld(focal));
      return;
    }
    final draggingItem =
        _dragId != null || _dragShelfId != null || _dragPropId != null;
    if (d.scale != 1.0 || d.pointerCount >= 2 || !draggingItem) {
      // Pan + zoom the camera, anchoring the world point grabbed at start.
      final newScale = (_camStartScale * d.scale).clamp(_minScale, _maxScale);
      final origin = Offset(
        focal.dx - _camWorldFocal.dx * newScale,
        focal.dy + _camWorldFocal.dy * newScale,
      );
      if (newScale == _scale) {
        // A pan: only the camera moves. The painter and the book layer listen
        // to it, so nothing is rebuilt — a setState here rebuilt and laid out
        // all 400 placed books on every frame of a drag.
        _origin = origin;
      } else {
        _holdDecode();
        setState(() {
          _scale = newScale;
          _origin = origin;
        });
      }
      _moved = true;
      return;
    }
    if (_dragPropId != null) {
      // A prop is one widget with no riders, so a plain setState is cheap
      // enough — the book path needs a notifier because it also moves an
      // overlay and everything resting on the shelf.
      final to = _screenToWorld(focal) - _grabWorld;
      final kind = PropKind.parse(
          _props.where((p) => p.id == _dragPropId).firstOrNull?.kind);
      final rest = kind.restingAt(to.dx, to.dy);
      setState(() => _propDragPos = rest == null ? to : Offset(rest.x, rest.y));
      _moved = true;
      return;
    }
    if (_dragId != null) {
      // Drag the grabbed book (camera fixed). Publish via the notifier so only
      // the dragged book's overlay repaints, not every other book and the room.
      final delta = _screenToWorld(focal) - _grabWorld;
      _dragPos = _bookStart + delta;
      _dragPosVN.value = _dragPos;
      if (delta.distance > 0.002 && !_moved) {
        // First real movement: one rebuild to enter drag mode (drop this book
        // from the static list and show the moving overlay). Later frames only
        // update the notifier above.
        _moved = true;
        setState(() {});
      }
      return;
    }
    // Drag the grabbed shelf — the painter and any riding books repaint from
    // _shelfDeltaVN. Clamp so the shelf can't be pushed below the floor.
    final delta = _clampShelfDelta(_screenToWorld(focal) - _shelfGrabWorld);
    _shelfDelta = delta;
    _shelfDeltaVN.value = delta;
    if (delta.distance > 0.002 && !_moved) {
      // One rebuild so the painter picks up draggingShelfId; then notifier-only.
      _moved = true;
      setState(() {});
    }
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (_measuring) {
      // The measurement stays on screen until the next drag or until the tool
      // is switched off — reading a number that vanished on lift-off is the
      // classic way to make a measure tool useless.
      return;
    }
    // A second finger came down: this was going to be a pinch, so what the
    // first one had picked up goes back.
    final abandoned = d.pointerCount > 1;
    final dragId = _dragId;
    final dragShelfId = _dragShelfId;
    final propRiders = [
      for (final prop in _props)
        if (_ridingPropIds.contains(prop.id)) prop,
    ];
    final riders = [
      for (final pb in _standing)
        if (_ridingIds.contains(pb.placement.id)) pb,
    ];
    final dragPropId = _dragPropId;
    _dragId = null;
    _dragShelfId = null;
    _dragPropId = null;
    _dragGroup = const [];
    _ridingIds = const {};
    _ridingPropIds = const {};

    // A released prop settles like a book: onto the highest surface beneath it,
    // nudged clear of whatever is already there. Dropped in mid-air it goes
    // back where it came from rather than floating, because unlike a book there
    // is no "not on a shelf any more" state for it to fall into.
    if (dragPropId != null) {
      final prop = _props.where((p) => p.id == dragPropId).firstOrNull;
      final put = prop != null && _moved && !abandoned;
      // On the wall or the floor it stays where it was let go.
      if (put && !PropKind.parse(prop.kind).blocksBooks) {
        _step(() => repo.layout
            .moveProp(prop.id, x: _propDragPos.dx, y: _propDragPos.dy));
      } else if (put) {
        final y = math.max(0.0, _propDragPos.dy);
        final settled = _settle(
          draggedId: prop.id,
          x: _propDragPos.dx,
          y: y,
          w: prop.widthM,
          h: prop.heightM,
          // Put down on the floor, not let go high above it.
          withFloor: y < 0.1,
        );
        if (settled.onSurface) {
          _step(() => repo.layout.moveProp(
                prop.id,
                x: settled.pos.dx,
                y: settled.pos.dy,
              ));
        }
      }
      setState(() {});
      return;
    }

    // Finished dragging a shelf: persist the shifted endpoints and carry every
    // book that was resting on it by the same delta, then settle.
    if (dragShelfId != null) {
      final s = _shelfStart;
      final delta = _shelfDelta;
      if (_moved && s != null && !abandoned) {
        _step(() async {
          // How far the shelf really went, snap included.
          var shift = delta;
          final group = s.groupId;
          if (group != null) {
            await repo.layout.moveGroup(group, delta);
          } else {
            // A loose shelf dropped inside a bookcase snaps to span it, so it
            // lines up with the sides instead of stopping a few millimetres
            // short — which at this zoom is impossible to do by eye. The
            // arithmetic is pure and tested; see `dragSegment`.
            final moved = dragSegment(
              x1: s.x1,
              y1: s.y1,
              x2: s.x2,
              y2: s.y2,
              delta: delta,
              holdsBooks: ShelfKind.parse(s.kind).holdsBooks,
              uprights: _uprights(exceptId: s.id),
            );
            shift = Offset(
              math.min(moved.x1, moved.x2) - math.min(s.x1, s.x2),
              delta.dy,
            );
            await repo.layout.updateShelf(
              s.id,
              x1: moved.x1,
              y1: moved.y1,
              x2: moved.x2,
              y2: moved.y2,
            );
          }

          for (final pb in riders) {
            await repo.layout.updatePlacement(
              pb.placement.id,
              x: pb.placement.x + shift.dx,
              y: pb.placement.y + shift.dy,
            );
          }
          // Ornaments travel with the shelf too, by the same delta.
          for (final prop in propRiders) {
            await repo.layout.moveProp(
              prop.id,
              x: prop.x + shift.dx,
              y: prop.y + shift.dy,
            );
          }
          await _applyGravity();
        });
      }
      _shelfDeltaVN.value = Offset.zero;
      setState(() => _shelfDelta = Offset.zero);
      return;
    }

    if (dragId == null) {
      if (!_moved) setState(() => _selectedId = null);
      return;
    }
    if (!_moved) {
      setState(() => _selectedId = dragId);
      return;
    }
    final pb = _placed.where((p) => p.placement.id == dragId).firstOrNull;
    if (pb == null || abandoned) {
      setState(() {});
      return;
    }
    final f = _footOf(pb);
    final settled = _settle(
      draggedId: dragId,
      x: _dragPos.dx,
      y: _dragPos.dy,
      w: f.w,
      h: f.h,
    );
    if (!settled.onSurface) {
      // Dropped into empty space with no shelf beneath — take it off the shelf,
      // then let anything that was on top of it fall.
      // Drawn back in its place meanwhile, as it may be asked about first.
      setState(() {});
      _removeSelected(pb);
      return;
    }
    // Move it, then settle anything left unsupported at its old spot.
    _moveAndSettle(dragId, settled.pos);
    setState(() => _selectedId = dragId);
  }

  /// Resolve where a dragged book comes to rest: drop onto the highest shelf or
  /// book-top beneath it (within its horizontal span), then nudge sideways out
  /// of any overlaps. A plain packing heuristic — no physics. `onSurface` is
  /// false when nothing (no shelf or book) was under it — the caller treats that
  /// as "dropped into empty space". [withFloor] is for a book that may be
  /// standing on the floor already, which is not somewhere to drop one.
  ({Offset pos, bool onSurface}) _settle({
    required String draggedId,
    required double x,
    required double y,
    required double w,
    required double h,
    bool withFloor = false,
  }) {
    // Only surfaces books actually rest on (plan 5 #29): a side panel or a
    // divider is geometry, not a shelf, and landing a book on one would put it
    // in mid-air as far as anyone looking at the room is concerned.
    final shelves = [
      for (final s in _shelves)
        if (ShelfKind.parse(s.kind).holdsBooks)
          SettleSegment(x1: s.x1, y1: s.y1, x2: s.x2, y2: s.y2),
      if (withFloor)
        const SettleSegment(x1: -10000, y1: 0, x2: 10000, y2: 0),
    ];
    // ...but furniture with a vertical extent is still in the way. A side panel
    // is the end of a bookcase and a divider splits a shelf into sections;
    // either way a book slid along the shelf has to stop at it rather than pass
    // through. Zero-height rows are skipped: those are the flat, pre-#29 ones
    // that never had an upright to speak of.
    final barriers = [
      for (final s in _shelves)
        if (!ShelfKind.parse(s.kind).holdsBooks && (s.y2 - s.y1).abs() > 1e-9)
          SettleBox(
            x: math.min(s.x1, s.x2),
            y: math.min(s.y1, s.y2),
            w: math.max((s.x2 - s.x1).abs(), _barrierThickness),
            h: (s.y2 - s.y1).abs(),
          ),
    ];
    // A prop standing on a shelf occupies shelf, so books nudge around it —
    // but as a *barrier*, not as a surface. Handed over as an ordinary
    // neighbour, `settle` would happily balance a paperback on a statuette's
    // head, since anything with a top is somewhere to stack.
    final propBoxes = [
      for (final prop in _props)
        if (prop.id != draggedId && PropKind.parse(prop.kind).blocksBooks)
          // The *solid* part, not the drawn one. A plant's leaves overhang its
          // pot, and a book tucked under them is what a real shelf looks like;
          // colliding with the artwork left a gap that looked like a bug.
          () {
            final span = PropKind.parse(prop.kind).solidSpan(prop.x, prop.widthM);
            return SettleBox(
              x: span.x,
              y: prop.y,
              w: span.w,
              h: prop.heightM,
            );
          }(),
    ];
    final others = _standing
        .where((p) => p.placement.id != draggedId)
        .map((p) {
          final of = _footOf(p);
          return SettleBox(
            x: p.placement.x,
            y: p.placement.y,
            w: of.w,
            h: of.h,
          );
        })
        .toList();
    final r = settle(
      x: x,
      y: y,
      w: w,
      h: h,
      shelves: shelves,
      others: others,
      barriers: [...barriers, ...propBoxes],
    );
    return (pos: Offset(r.x, r.y), onSurface: r.onSurface);
  }

  /// See [LayoutRepository.settleRoom].
  Future<void> _applyGravity() => repo.layout.settleRoom(widget.environmentId);

  Future<void> _removeAndSettle(BookPlacement p) => _step(() async {
        await repo.layout.removePlacement(p);
        await _applyGravity();
      });

  Future<void> _moveAndSettle(String id, Offset pos) => _step(() async {
        await repo.layout.updatePlacement(id, x: pos.dx, y: pos.dy);
        await _applyGravity();
      });

  // ---- actions ------------------------------------------------------------

  /// A whole bookcase in one gesture (next features #11): pick a style, adjust
  /// the numbers, and its shelves and side panels are written together.
  ///
  /// Dropped at the right-hand edge of what is already in the room, so a second
  /// bookcase stands beside the first rather than inside it.
  /// Stands a prop in the room, settled onto whatever is under the middle of
  /// the view — the same landing a book gets, so an ornament ends up *on* a
  /// shelf rather than hanging in the air.
  Future<void> _addProp() async {
    final l10n = L10n.of(context);
    final kind = await showPropPicker(context);
    if (kind == null || _origin == null || !mounted) return;

    final size = context.size ?? const Size(400, 600);
    final centre = _screenToWorld(Offset(size.width / 2, size.height / 2));
    final pos = kind.blocksBooks
        ? _settle(
            draggedId: '',
            x: centre.dx - kind.width / 2,
            y: centre.dy,
            w: kind.width,
            h: kind.height,
          ).pos
        : _openSpotFor(kind, _canvasKey.currentContext?.size ?? size);
    await _step(() => repo.layout.addProp(
          widget.environmentId,
          kind: kind,
          x: pos.dx,
          y: pos.dy,
        ));
    if (mounted) {
      _say(l10n.roomPropAdded(kind.labelOf(l10n).toLowerCase()));
    }
  }

  /// Where a new thing for the wall or the floor goes: as near the middle of
  /// the view as it can be without the furniture hiding it. With no such place
  /// in view it goes in the middle anyway, and the floor is brought into view.
  Offset _openSpotFor(PropKind kind, Size size) {
    if (kind.place == PropPlace.floor &&
        _worldToScreen(Offset.zero).dy > size.height) {
      setState(() => _origin = Offset(_origin!.dx, size.height * 0.8));
    }
    final centre = _screenToWorld(Offset(size.width / 2, size.height / 2));
    final low = _screenToWorld(Offset(0, size.height));
    final high = _screenToWorld(Offset(size.width, 0));
    final x = centre.dx - kind.width / 2;
    final y = centre.dy - kind.height / 2;
    final spot = freeSpotNear(
      x: x,
      y: y,
      w: kind.width,
      h: kind.height,
      onFloor: kind.place == PropPlace.floor,
      view: (left: low.dx, right: high.dx, bottom: low.dy, top: high.dy),
      taken: [
        // With 30 cm over each, which is where books and ornaments go.
        for (final box in furnitureBoxes(_shelves))
          (
            x: box.left,
            y: box.bottom,
            w: box.right - box.left,
            h: box.top - box.bottom + 0.3,
          ),
        for (final pb in _placed)
          (
            x: pb.placement.x,
            y: pb.placement.y,
            w: _footOf(pb).w,
            h: _footOf(pb).h,
          ),
        for (final prop in _props)
          (x: prop.x, y: prop.y, w: prop.widthM, h: prop.heightM),
      ],
    );
    final at = spot ?? kind.restingAt(x, y)!;
    return Offset(at.x, at.y);
  }

  Future<void> _addBookcase() async {
    final spec = await showDialog<BookcaseSpec>(
      context: context,
      builder: (_) => const BookcaseDialog(),
    );
    if (spec == null || !mounted) return;

    final rightEdge = _shelves.isEmpty
        ? 0.0
        : _shelves
                .map((s) => math.max(s.x1, s.x2))
                .reduce(math.max) +
            0.2;
    // Stood on the skirting rather than on the floor line: at y = 0 the bottom
    // shelf lands inside the skirting band and reads as a stripe across the
    // base of the case. Real bookcases have a plinth for the same reason.
    await _step(() => repo.layout.addBookcase(
          widget.environmentId,
          bookcaseSegments(
            style: spec.style,
            x: rightEdge,
            y: skirtingMetres,
            width: spec.width,
            height: spec.height,
            shelves: spec.shelves,
            label: spec.label,
          ),
        ));
    if (!mounted) return;
    _say(L10n.of(context).roomBookcaseAdded);
  }

  /// Re-shapes a bookcase in place: same corner, new numbers.
  ///
  /// What stays is the same shelf as before, with its id (printed labels carry
  /// it), its own name and its lock; see `reshapeBookcase`. Its books go with
  /// it, as when a shelf is moved by hand, and the gravity pass catches
  /// whatever is left unsupported.
  Future<void> _editBookcase(String groupId) async {
    final parts = _shelves.where((s) => s.groupId == groupId).toList();
    if (parts.isEmpty) return;
    final now = BookcaseShape.of(parts);

    final spec = await showDialog<BookcaseSpec>(
      context: context,
      builder: (_) => BookcaseDialog(
        initialStyle:
            now.hasSides ? BookcaseStyle.billy : BookcaseStyle.floating,
        initialWidth: now.width,
        initialHeight: now.height,
        initialShelves: now.shelves,
        initialLabel: now.label,
      ),
    );
    if (spec == null || !mounted) return;

    final plan = reshapeBookcase(
      parts,
      style: spec.style,
      width: spec.width,
      height: spec.height,
      shelves: spec.shelves,
      label: spec.label,
    );
    final byId = {for (final part in parts) part.id: part};
    final carried = {
      for (final id in plan.kept.keys) id: _carriedBy([byId[id]!]),
    };
    await _step(() async {
      for (final id in plan.removed) {
        await repo.layout.deleteShelf(id);
      }
      final moved = <String>{};
      for (final MapEntry(key: id, value: to) in plan.kept.entries) {
        await repo.layout.updateShelf(
          id,
          x1: to.x1,
          y1: to.y1,
          x2: to.x2,
          y2: to.y2,
          label: Value(to.label),
        );
        final up = to.y1 - byId[id]!.y1;
        if (up.abs() < 1e-9) continue;
        for (final pb in carried[id]!.books) {
          if (!moved.add(pb.placement.id)) continue;
          await repo.layout
              .updatePlacement(pb.placement.id, y: pb.placement.y + up);
        }
        for (final prop in carried[id]!.props) {
          if (!moved.add(prop.id)) continue;
          await repo.layout.moveProp(prop.id, x: prop.x, y: prop.y + up);
        }
      }
      // Under the same group, so anything still pointing at this bookcase
      // keeps doing so.
      await repo.layout
          .addBookcase(widget.environmentId, plan.added, groupId: groupId);
      if (plan.added.isNotEmpty && !parts.first.anchored) {
        await repo.layout.setAnchored(
          widget.environmentId,
          [for (final s in await repo.layout.shelvesInGroup(groupId)) s.id],
          anchored: false,
        );
      }
      await _applyGravity();
    });
    if (mounted) _say(L10n.of(context).roomBookcaseUpdated);
  }

  Future<void> _finishGrouping() async {
    final picked = _grouping;
    if (picked == null || picked.length < 2) return;
    await _step(() =>
        repo.layout.groupShelves(widget.environmentId, picked.toList()));
    if (!mounted) return;
    setState(() => _grouping = null);
    _say(L10n.of(context).roomGrouped(picked.length));
  }

  Future<void> _deleteBookcase(String groupId) async {
    final l10n = L10n.of(context);
    final parts = _shelves.where((s) => s.groupId == groupId).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.roomDeleteCaseTitle),
        content: Text(l10n.roomDeleteCaseBody(parts)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _step(() async {
      await repo.layout.deleteGroup(groupId);
      await _applyGravity();
    });
  }

  Future<void> _addShelf() async {
    // Default a new shelf a bit above whatever's already there.
    final topY = _shelves.isEmpty
        ? 0.3
        : _shelves.map((s) => math.max(s.y1, s.y2)).reduce(math.max) + 0.35;
    final result = await showDialog<ShelfSpec>(
      context: context,
      builder: (_) => ShelfDialog(defaultY: double.parse(topY.toStringAsFixed(2))),
    );
    if (result == null) return;
    await _step(() => repo.layout.addShelf(
          widget.environmentId,
          x1: result.left,
          y1: result.y,
          x2: result.right,
          y2: result.y2,
          label: result.label,
          kind: result.kind,
        ));
  }

  /// Bulk add: tick any number of books, choose a shelf, and they are packed
  /// onto it left to right.
  ///
  /// [shelf] pre-selects the target — how *Add books to this shelf…* arrives
  /// here. Otherwise the shelf is chosen after picking, from a list showing how
  /// much room each one has left, because "will they fit" is the question you
  /// actually have at that moment.
  Future<void> _addBooks({PhysicalShelf? shelf}) async {
    final l10n = L10n.of(context);
    final placedIds = {for (final pb in _placed) pb.book.id};
    final books = await showModalBottomSheet<List<Book>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => BookPicker(
        repository: repo,
        alreadyPlacedIds: placedIds,
        title: shelf == null
            ? l10n.roomAddBooksToRoom(widget.environmentName)
            : l10n.roomAddBooksToShelf(shelfName(l10n, shelf, _shelves)),
      ),
    );
    if (books == null || books.isEmpty || !mounted) return;

    final target = shelf ?? await _askWhichShelf(books.length);
    if (target == null || !mounted) return;
    await _placeOnShelf(target, books);
  }

  /// The shelves books can rest on, with how full each one is — furniture is
  /// left out, since nothing can be packed onto it.
  List<PhysicalShelf> get _bookShelves => [
        for (final s in _shelves)
          if (ShelfKind.parse(s.kind).holdsBooks) s,
      ];

  Future<PhysicalShelf?> _askWhichShelf(int count) async {
    final l10n = L10n.of(context);
    final shelves = _bookShelves;
    if (shelves.isEmpty) {
      _say(l10n.roomNoShelvesYet);
      return null;
    }
    if (shelves.length == 1) return shelves.single;
    // Highest first: that is the order they appear on screen, and matching the
    // picture beats sorting by anything cleverer.
    final ordered = [...shelves]..sort(
        (a, b) => math.max(b.y1, b.y2).compareTo(math.max(a.y1, a.y2)),
      );
    if (!mounted) return null;
    return showDialog<PhysicalShelf>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(l10n.roomPutBooksOn(count)),
        children: [
          for (final s in ordered)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogContext).pop(s),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(shelfName(l10n, s, _shelves)),
                subtitle:
                    Text(fillOf(shelf: s, placed: _placed).describe(l10n)),
              ),
            ),
        ],
      ),
    );
  }

  /// What books on a surface at height [surface] have to go around, because it
  /// doesn't move for them: the uprights that cross it and the ornaments
  /// standing on it.
  List<Occupied> _fixedAt(double surface) => [
        for (final s in _shelves)
          if (!ShelfKind.parse(s.kind).holdsBooks &&
              math.min(s.y1, s.y2) <= surface + 0.02 &&
              math.max(s.y1, s.y2) > surface + 0.02)
            (
              start: math.min(s.x1, s.x2),
              end: math.min(s.x1, s.x2) +
                  math.max((s.x2 - s.x1).abs(), _barrierThickness),
            ),
        for (final prop in _props)
          if (PropKind.parse(prop.kind).blocksBooks &&
              (prop.y - surface).abs() <= 0.02)
            () {
              final span =
                  PropKind.parse(prop.kind).solidSpan(prop.x, prop.widthM);
              return (start: span.x, end: span.x + span.w);
            }(),
      ];

  /// Packs [books] into the free space on [shelf] and writes them in one go.
  Future<void> _placeOnShelf(PhysicalShelf shelf, List<Book> books) async {
    final l10n = L10n.of(context);
    final surface = math.max(shelf.y1, shelf.y2);
    final left = math.min(shelf.x1, shelf.x2);
    final right = math.max(shelf.x1, shelf.x2);

    // What is in the way: books already resting here, and what divides the
    // shelf — a batch packs up to a divider and continues on the far side
    // rather than through it.
    final occupied = [
      // Stacks too, which may hang over the plank beside them.
      for (final pb in _carriedBy([shelf]).books)
        (start: pb.placement.x, end: pb.placement.x + _footOf(pb).w),
      ..._fixedAt(surface),
    ];

    final result = packOntoShelf(
      shelfLeft: left,
      shelfRight: right,
      widths: [for (final b in books) _foot(b, 0, null, null, null).w],
      occupied: occupied,
    );

    final placed = await _step(() => repo.layout.placeBooks(
          widget.environmentId,
          [
            for (final p in result.placed)
              (bookId: books[p.index].id, x: p.x, y: surface),
          ],
        ));
    if (!mounted) return;

    final where = shelfName(l10n, shelf, _shelves);
    if (result.unplaced.isEmpty) {
      _say(l10n.roomAddedBooks(placed, where));
    } else if (placed == 0) {
      _say(l10n.roomNoRoomOn(where));
    } else {
      _say(l10n.roomAddedSome(placed, where, result.unplaced.length));
    }
  }

  /// The shelf [pb] is on, whether it stands on the plank itself or on other
  /// books. Null for one on the floor.
  PhysicalShelf? _shelfUnder(PlacedBook pb) {
    final left = pb.placement.x;
    final right = left + _footOf(pb).w;
    PhysicalShelf? best;
    double topOf(PhysicalShelf s) => math.max(s.y1, s.y2);
    for (final s in _bookShelves) {
      if (right <= math.min(s.x1, s.x2) || left >= math.max(s.x1, s.x2)) {
        continue;
      }
      if (topOf(s) > pb.placement.y + 0.02) continue;
      if (best == null || topOf(s) > topOf(best)) best = s;
    }
    return best;
  }

  void _sayNoRoom(PhysicalShelf? shelf) {
    final l10n = L10n.of(context);
    _say(l10n.roomNoRoomToChange(shelf == null
        ? widget.environmentName
        : shelfName(l10n, shelf, _shelves)));
  }

  Future<void> _rotateSelected(PlacedBook pb) async {
    final newRot = pb.placement.rotation == 0 ? 90 : 0;
    final f = _foot(
      pb.book,
      newRot,
      pb.placement.format,
      pb.placement.widthOverride,
      pb.placement.heightOverride,
    );
    final settled = _settle(
      draggedId: pb.placement.id,
      x: pb.placement.x,
      y: pb.placement.y,
      w: f.w,
      h: f.h,
      withFloor: true,
    );
    // A full shelf passes the book on to whatever is below, which is right for
    // one being dropped and wrong for one that was only turned.
    final under = _shelfUnder(pb);
    if (under != null &&
        settled.pos.dy < math.max(under.y1, under.y2) - 0.02) {
      _sayNoRoom(under);
      return;
    }
    await _step(() async {
      await repo.layout.updatePlacement(
        pb.placement.id,
        rotation: newRot,
        x: settled.pos.dx,
        y: settled.pos.dy,
      );
      await _applyGravity();
    });
  }

  Future<void> _resizeSelected(PlacedBook pb) async {
    final format = BookFormat.byKey(pb.placement.format);
    final result = await showDialog<SizeSpec>(
      context: context,
      builder: (_) => SizeDialog(
        book: pb.book,
        formatKey: pb.placement.format,
        thicknessCm: PhysicalMetrics.thickness(
              pb.book,
              format: format,
              override: pb.placement.widthOverride,
            ) *
            100,
        heightCm: PhysicalMetrics.height(
              pb.book,
              format: format,
              override: pb.placement.heightOverride,
            ) *
            100,
      ),
    );
    if (result == null) return;
    if (result.reset) {
      await _resetSize(pb);
      return;
    }
    // Store the preset, and keep a dimension override only when it differs from
    // what the preset would compute (so a plain preset recomputes from pages).
    final fmt = BookFormat.byKey(result.formatKey);
    final defT = PhysicalMetrics.thickness(pb.book, format: fmt);
    final defH = PhysicalMetrics.height(pb.book, format: fmt);
    final t = result.thicknessCm / 100;
    final h = result.heightCm / 100;
    await _applySize(
      pb,
      format: result.formatKey,
      width: (t - defT).abs() < 0.0005 ? null : t,
      height: (h - defH).abs() < 0.0005 ? null : h,
    );
  }

  Future<void> _resetSize(PlacedBook pb) => _applySize(pb);

  /// Gives [pb] a size, moving its neighbours aside for it. With no room for
  /// that everything stays as it was.
  Future<void> _applySize(
    PlacedBook pb, {
    String? format,
    double? width,
    double? height,
  }) async {
    if (!mounted) return;
    final shelf = _shelfUnder(pb);
    final surface = shelf == null ? 0.0 : math.max(shelf.y1, shelf.y2);
    final size = _foot(pb.book, pb.placement.rotation, format, width, height);
    final boxes = {for (final b in _boxes) b.id: b};
    final moves = makeRoomFor(
      pb.placement.id,
      width: size.w,
      height: size.h,
      books: [
        for (final other in _standing)
          if (_shelfUnder(other)?.id == shelf?.id)
            boxes[other.placement.id]!,
      ],
      surface: surface,
      // The floor has no ends.
      left: shelf == null ? -10000 : math.min(shelf.x1, shelf.x2),
      right: shelf == null ? 10000 : math.max(shelf.x1, shelf.x2),
      fixed: _fixedAt(surface),
    );
    if (moves == null) {
      _sayNoRoom(shelf);
      return;
    }
    await _step(() async {
      await repo.layout.updatePlacement(
        pb.placement.id,
        format: Value(format),
        widthOverride: Value(width),
        heightOverride: Value(height),
      );
      for (final MapEntry(key: id, value: to) in moves.entries) {
        await repo.layout.updatePlacement(id, x: to.x, y: to.y);
      }
      await _applyGravity();
    });
  }

  /// Takes a book out of the room, and its copy with it. A copy someone has at
  /// home is asked about first, because its loan goes too.
  Future<void> _removeSelected(PlacedBook pb) async {
    final loan = await repo.physical.activeLoanOf(pb.placement.copyId);
    if (!mounted) return;
    if (loan != null) {
      final l10n = L10n.of(context);
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.roomRemoveLentTitle(pb.book.title)),
          content: Text(l10n.roomRemoveLentBody(loan.borrower)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(l10n.stocktakeRemove),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => _selectedId = null);
    await _removeAndSettle(pb.placement);
  }

  /// Open the book's detail page (from which it can be read), so the physical
  /// view isn't only for organising.
  void _openBook(PlacedBook pb) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => BookDetailPage(
          book: pb.book,
          repository: repo,
          settings: widget.settings,
        ),
      ),
    );
  }

  RelativeRect _menuPosition(Offset global) {
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox;
    return RelativeRect.fromRect(
      Rect.fromLTWH(global.dx, global.dy, 0, 0),
      Offset.zero & overlay.size,
    );
  }

  /// Long-press (touch) or right-click (desktop) a book — or, failing that, a
  /// shelf — for a quick menu.
  Future<void> _contextMenuAt(Offset local, Offset global) async {
    if (_pickAt(local)) return;
    // What is drawn on top answers first, as it does to a drag.
    final front = _propAt(local, PropLayer.front);
    if (front != null) return _propMenu(front, global);
    for (final pb in _placed.reversed) {
      if (_screenRectOf(pb).contains(local)) {
        await _bookMenu(pb, global);
        return;
      }
    }
    final prop = _propAt(local, PropLayer.behindBooks);
    if (prop != null) return _propMenu(prop, global);
    for (final s in _shelves.reversed) {
      if (_shelfHitRect(s).contains(local)) {
        await _shelfMenu(s, global);
        return;
      }
    }
    final piece = _propAt(local, PropLayer.behindShelves);
    if (piece != null) await _propMenu(piece, global);
  }

  Future<void> _bookMenu(PlacedBook pb, Offset global) async {
    final l10n = L10n.of(context);
    setState(() => _selectedId = pb.placement.id);
    final choice = await showMenu<String>(
      context: context,
      position: _menuPosition(global),
      items: [
        PopupMenuItem(value: 'open', child: Text(l10n.roomMenuOpenBook)),
        PopupMenuItem(
          value: 'rotate',
          child: Text(pb.placement.rotation == 0
              ? l10n.roomMenuLayFlat
              : l10n.roomMenuStandUp),
        ),
        PopupMenuItem(value: 'resize', child: Text(l10n.roomMenuResize)),
        PopupMenuItem(value: 'reset', child: Text(l10n.roomMenuResetSize)),
        PopupMenuItem(
            value: 'remove', child: Text(l10n.roomMenuRemoveFromRoom)),
      ],
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'open':
        _openBook(pb);
      case 'rotate':
        await _rotateSelected(pb);
      case 'resize':
        await _resizeSelected(pb);
      case 'reset':
        await _resetSize(pb);
      case 'remove':
        await _removeSelected(pb);
    }
  }

  Future<void> _propMenu(RoomProp prop, Offset global) async {
    final l10n = L10n.of(context);
    final kind = PropKind.parse(prop.kind);
    final choice = await showMenu<String>(
      context: context,
      position: _menuPosition(global),
      items: [
        PopupMenuItem(
          value: 'depth',
          child: Text(switch ((prop.inFront, kind.blocksBooks)) {
            (true, true) => l10n.roomMenuSendBehind,
            (false, true) => l10n.roomMenuBringFront,
            (true, false) => l10n.roomMenuSendBehindShelves,
            (false, false) => l10n.roomMenuBringFrontShelves,
          }),
        ),
        PopupMenuItem(value: 'style', child: Text(l10n.roomMenuPropStyle)),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'remove',
          child:
              Text(l10n.roomMenuRemoveProp(kind.labelOf(l10n).toLowerCase())),
        ),
      ],
    );
    if (choice == 'depth') {
      await _step(() => repo.layout.setPropInFront(prop.id, !prop.inFront));
      return;
    }
    if (choice == 'style') return _stylePropMenu(prop);
    if (choice != 'remove') return;
    await _step(() async {
      await repo.layout.deleteProp(prop.id);
      // Books that were pushed aside by it can spread back out.
      await _applyGravity();
    });
  }

  /// Changes the colour and size of [prop] while its sheet is open. Always
  /// worked out from where it stood when the sheet opened, so trying sizes
  /// doesn't walk it along the shelf.
  Future<void> _stylePropMenu(RoomProp prop) async {
    final kind = PropKind.parse(prop.kind);
    final before = prop.heightM > 0 ? prop.heightM / kind.height : 1.0;
    // Whatever is tried in the sheet is one step.
    final sheet = Object();
    await showPropStyle(
      context,
      kind: kind,
      color: prop.color,
      scale: before,
      onChanged: (color, scale) {
        final w = prop.widthM * scale / before;
        final h = prop.heightM * scale / before;
        var x = prop.x + (prop.widthM - w) / 2;
        // A thing on the wall grows about its middle, the rest from its foot.
        var y = prop.y;
        if (kind.place == PropPlace.wall) y += (prop.heightM - h) / 2;
        final rest = kind.restingAt(x, y);
        if (rest != null) {
          (x: x, y: y) = rest;
        } else if (w > prop.widthM) {
          // Clear of its neighbours if the shelf has room for that, and
          // overlapping them if not: a shelf below is not where it belongs.
          final settled =
              _settle(draggedId: prop.id, x: x, y: y, w: w, h: h);
          if (settled.onSurface && (settled.pos.dy - y).abs() < 0.02) {
            x = settled.pos.dx;
          }
        }
        repo.layout.recordStep(
          widget.environmentId,
          () => repo.layout.restyleProp(prop.id,
              x: x, y: y, width: w, height: h, color: color),
          joining: sheet,
        );
      },
    );
  }

  Future<void> _shelfMenu(PhysicalShelf s, Offset global) async {
    final l10n = L10n.of(context);
    final choice = await showMenu<String>(
      context: context,
      position: _menuPosition(global),
      items: [
        if (ShelfKind.parse(s.kind).holdsBooks)
          PopupMenuItem(
            value: 'fill',
            child: Text(l10n.roomMenuAddBooksHere),
          ),
        // First, because it is the reason most people open this menu: nothing
        // in the room can be dragged until it is unanchored.
        PopupMenuItem(
          value: 'anchor',
          child: Text(
            s.anchored
                ? (s.groupId != null
                    ? l10n.roomMenuUnlockCase
                    : l10n.roomMenuUnlock)
                : (s.groupId != null
                    ? l10n.roomMenuLockCase
                    : l10n.roomMenuLock),
          ),
        ),
        const PopupMenuDivider(),
        if (s.groupId != null) ...[
          PopupMenuItem(
            value: 'edit-case',
            child: Text(l10n.roomMenuEditCase),
          ),
          PopupMenuItem(value: 'ungroup', child: Text(l10n.roomMenuUngroup)),
          PopupMenuItem(
            value: 'delete-case',
            child: Text(l10n.roomMenuDeleteCase),
          ),
          const PopupMenuDivider(),
        ] else
          PopupMenuItem(
            value: 'group',
            child: Text(l10n.roomMenuGroup),
          ),
        PopupMenuItem(value: 'edit', child: Text(l10n.roomMenuEditSegment)),
        if (ShelfKind.parse(s.kind).holdsBooks)
          PopupMenuItem(value: 'tidy', child: Text(l10n.roomMenuTidy)),
        if (ShelfKind.parse(s.kind).holdsBooks)
          PopupMenuItem(
              value: 'photo', child: Text(l10n.shelfPhotoMenuCheck)),
        PopupMenuItem(
            value: 'delete', child: Text(l10n.roomMenuDeleteSegment)),
      ],
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'fill':
        await _addBooks(shelf: s);
      case 'photo':
        await openShelfPhoto(
          context, repo, widget.settings, //
          environmentId: widget.environmentId,
          environmentName: widget.environmentName,
          shelf: s,
        );
      case 'anchor':
        final parts = _groupOf(s);
        await _step(() => repo.layout.setAnchored(
              widget.environmentId,
              [for (final part in parts) part.id],
              anchored: !s.anchored,
            ));
        if (mounted) {
          _say(s.anchored ? l10n.roomUnlockedSnack : l10n.roomLockedSnack);
        }
      case 'edit-case':
        await _editBookcase(s.groupId!);
      case 'ungroup':
        await _step(() => repo.layout.ungroup(s.groupId!));
        if (mounted) _say(l10n.roomUngroupedSnack);
      case 'delete-case':
        await _deleteBookcase(s.groupId!);
      case 'group':
        // The bar this brings up says what to do. A message as well would lie
        // right on its buttons.
        ScaffoldMessenger.of(context).clearSnackBars();
        setState(() => _grouping = {s.id});
      case 'delete':
        await _step(() async {
          await repo.layout.deleteShelf(s.id);
          await _applyGravity();
        });
      case 'tidy':
        final sort = await _askTidySort();
        if (sort != null && mounted) await _tidyShelf(s, sort);
      default:
        await _editShelf(s);
    }
  }

  Future<void> _editShelf(PhysicalShelf s) async {
    final l10n = L10n.of(context);
    final result = await showDialog<ShelfSpec>(
      context: context,
      builder: (_) => ShelfDialog(
        title: l10n.roomShelfEditTitle,
        defaultY: math.min(s.y1, s.y2),
        initialLeft: math.min(s.x1, s.x2),
        initialRight: math.max(s.x1, s.x2),
        initialLabel: s.label,
        initialKind: ShelfKind.parse(s.kind),
        initialTopY: math.max(s.y1, s.y2),
        // "42 cm of 90 cm used" — the number you actually want while deciding
        // whether to move this shelf (plan 5 #29).
        fill: fillOf(shelf: s, placed: _placed),
      ),
    );
    if (result == null) return;

    // What rests on the shelf should travel with it, so an edit doesn't
    // strand it in mid-air. Capture them (and the move delta) before the edit.
    // With the right end where it was, the shelf was made longer or shorter at
    // the left, and the books stay where they stand.
    final dx = result.right == math.max(s.x1, s.x2) && result.right > result.left
        ? 0.0
        : result.left - math.min(s.x1, s.x2);
    final dy = result.y - math.max(s.y1, s.y2);
    final (books: riders, props: propRiders) = _carriedBy([s]);

    await _step(() async {
      await repo.layout.updateShelf(
        s.id,
        x1: result.left,
        y1: result.y,
        x2: result.right,
        y2: result.y2,
        label: Value(result.label),
        kind: result.kind,
      );
      if (dx.abs() > 1e-9 || dy.abs() > 1e-9) {
        for (final pb in riders) {
          await repo.layout.updatePlacement(
            pb.placement.id,
            x: pb.placement.x + dx,
            y: pb.placement.y + dy,
          );
        }
        for (final prop in propRiders) {
          await repo.layout.moveProp(prop.id, x: prop.x + dx, y: prop.y + dy);
        }
      }
      await _applyGravity();
    });
  }

  // ---- find, tidy, labels, snapshot (plan 5 #28) ---------------------------

  /// Centres the camera on [placement] and pulses it.
  ///
  /// Zooms *in* to at least 500 px/m but never zooms out: arriving from "find
  /// my copy" at a wall-sized view would technically show the book and tell you
  /// nothing. The camera is placed so the book sits slightly above centre,
  /// which is where the eye looks first.
  void _focusOn(BookPlacement placement, {double? width, double? height}) {
    final size = context.size ?? const Size(400, 600);
    final scale = math.max(_scale, 500.0).clamp(_minScale, _maxScale);
    final centreWorld = Offset(
      placement.x + (width ?? 0.03) / 2,
      placement.y + (height ?? PhysicalMetrics.defaultHeight) / 2,
    );
    setState(() {
      _scale = scale;
      _origin = Offset(
        size.width / 2 - centreWorld.dx * scale,
        size.height * 0.55 + centreWorld.dy * scale,
      );
      _pulseId = placement.id;
    });
    _pulse
      ..reset()
      ..repeat(reverse: true, count: 6).then((_) {
        if (mounted && _pulseId == placement.id) {
          setState(() => _pulseId = null);
        }
      });
  }

  /// Runs the pending *Find my copy* once the canvas has a size and the
  /// placement has actually arrived from the stream.
  void _maybeFocusInitial() {
    if (_didFocus || widget.focusPlacementId == null || _origin == null) return;
    for (final pb in _placed) {
      if (pb.placement.id == widget.focusPlacementId) {
        _didFocus = true;
        final f = _footOf(pb);
        // After this frame: we are inside a build, and focusing calls setState.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _focusOn(pb.placement, width: f.w, height: f.h);
        });
        return;
      }
    }
  }

  bool _matchesQuery(PlacedBook pb) => bookMatches(
        pb.book,
        _query,
        authors: _authorsByBook[pb.book.id] ?? const [],
      );

  /// Picks a photo of the wall and stores it beside the room's other blobs.
  ///
  /// Copied into the data dir rather than referenced: a photo picked from the
  /// camera roll can be deleted tomorrow, and the same reasoning as #51's
  /// condition photos applies — a backdrop that evaporates is worse than none.
  Future<void> _chooseBackdrop() async {
    final picked = await addRoomBackdrop(context, repo, widget.environmentId);
    if (picked == null || !mounted) return;
    await _loadEnvironment();
    if (mounted) {
      _say(L10n.of(context).roomPhotoAdded);
    }
  }

  /// The two-point calibration: mark a length you know, say what it really is.
  ///
  /// Asked in pixels-on-the-photo terms rather than by dragging on the canvas,
  /// because the canvas is already carrying pan, zoom, drag-a-book and
  /// drag-a-shelf gestures — a fifth would need a mode nobody would find.
  Future<void> _calibrateBackdrop() async {
    final image = _backdrop;
    if (image == null) return;
    final result = await showDialog<BackdropCalibration>(
      context: context,
      builder: (_) => BackdropCalibrationDialog(
        imageWidth: (_backdropSource?.width ?? image.width).round(),
        imageHeight: (_backdropSource?.height ?? image.height).round(),
      ),
    );
    final metresPerPixel = result?.metresPerPixel;
    if (metresPerPixel == null) {
      if (result != null && mounted) {
        // Rejected rather than clamped: a wrong scale looks authoritative.
        _say(L10n.of(context).roomCalibrateBad);
      }
      return;
    }
    await repo.layout.updateBackdrop(
      widget.environmentId,
      scale: Value(metresPerPixel),
    );
    await _loadEnvironment();
    if (mounted) {
      _say(L10n.of(context).roomCalibrated);
    }
  }

  /// The room's own look (next features #10): a wall colour, a floor colour,
  /// and whether the floor line, skirting and shelf shadows are drawn.
  ///
  /// A short list of picked colours rather than a colour wheel — the aim is a
  /// room that looks like a room, and a free choice mostly produces one that
  /// fights the spines. "Use the theme" stays available and is the default.
  Future<void> _showRoomDecor() async {
    final l10n = L10n.of(context);
    final walls = <(String, int?)>[
      (l10n.roomSwatchTheme, null),
      (l10n.roomWallWarmWhite, 0xFFF2EDE4),
      (l10n.roomWallClay, 0xFFD9C3B0),
      (l10n.roomWallSage, 0xFFBFC9BA),
      (l10n.roomWallInk, 0xFF2A2E33),
    ];
    final floors = <(String, int?)>[
      (l10n.roomSwatchTheme, null),
      (l10n.roomFloorOak, 0xFFC9A87C),
      (l10n.roomFloorWalnut, 0xFF7A5A42),
      (l10n.roomFloorSlate, 0xFF6E7278),
      (l10n.roomFloorRugRed, 0xFF8C4A3F),
    ];

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheet) {
          Widget swatches(
            String title,
            List<(String, int?)> options,
            int? current,
            Future<void> Function(int?) pick,
          ) =>
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(sheetContext).textTheme.titleSmall),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        for (final (name, value) in options)
                          InkWell(
                            onTap: () async {
                              await pick(value);
                              setSheet(() {});
                            },
                            child: Column(
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: value == null
                                        ? Theme.of(sheetContext)
                                            .colorScheme
                                            .surfaceContainerHighest
                                        : Color(value),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: current == value
                                          ? Theme.of(sheetContext)
                                              .colorScheme
                                              .primary
                                          : Theme.of(sheetContext)
                                              .colorScheme
                                              .outlineVariant,
                                      width: current == value ? 3 : 1,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(name,
                                    style: Theme.of(sheetContext)
                                        .textTheme
                                        .labelSmall),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              );

          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                swatches(l10n.roomWallTitle, walls, _environment?.wallColor,
                    (v) async {
                  await _step(() => repo.layout.updateRoomLook(
                      widget.environmentId,
                      wallColor: Value(v)));
                  await _loadEnvironment();
                }),
                const SizedBox(height: 12),
                swatches(l10n.roomFloorTitle, floors, _environment?.floorColor,
                    (v) async {
                  await _step(() => repo.layout.updateRoomLook(
                      widget.environmentId,
                      floorColor: Value(v)));
                  await _loadEnvironment();
                }),
                SwitchListTile(
                  title: Text(l10n.roomSurfacesTitle),
                  subtitle: Text(l10n.roomSurfacesNote),
                  value: _environment?.roomSurfaces ?? true,
                  onChanged: (v) async {
                    await _step(() => repo.layout
                        .updateRoomLook(widget.environmentId, surfaces: v));
                    await _loadEnvironment();
                    setSheet(() {});
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _showBackdropSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (_) => BackdropSettingsSheet(
        repository: repo,
        environmentId: widget.environmentId,
        opacity: _environment?.backdropOpacity ?? 0.5,
        onChanged: _loadEnvironment,
      ),
    );
    await _loadEnvironment();
  }

  /// Re-packs the books resting on [s] in [sort] order, flush from its left end.
  Future<void> _tidyShelf(PhysicalShelf s, TidySort sort) async {
    final l10n = L10n.of(context);
    // A stack is tidied as one book, as wide as its widest reach.
    final lying = lyingOn(_boxes);
    final stacks = [
      for (final pb in _ridersOf(s))
        if (!lying.containsKey(pb.placement.id)) _stackOn(pb, lying),
    ];
    final trashed = [for (final st in stacks) if (_isTrashed(st.lead)) st];
    final seen = [for (final st in stacks) if (!_isTrashed(st.lead)) st];
    if (seen.isEmpty) {
      _say(l10n.roomTidyNothing);
      return;
    }
    // Series *names* live in their own table; the book row only holds the id.
    final seriesById = {
      for (final row in await repo.db.select(repo.db.series).get())
        row.id: row.name,
    };
    if (!mounted) return;

    List<TidyBook> tidyBooks(Iterable<_Stack> from) => [
            for (final st in from)
              TidyBook(
                placementId: st.id,
                width: st.right - st.left,
                title: st.lead.book.title,
                author:
                    (_authorsByBook[st.lead.book.id] ?? const []).firstOrNull,
                seriesName: seriesById[st.lead.book.seriesId],
                seriesIndex: st.lead.book.seriesIndex,
              ),
          ];
    final right = math.max(s.x1, s.x2);
    final moves = tidyPositions(
      [
        ...tidyOrder(tidyBooks(seen), sort),
        // Books in the trash go to the end, where the place kept for them
        // doesn't leave a hole in the row.
        ...tidyOrder(tidyBooks(trashed), sort),
      ],
      shelfLeft: math.min(s.x1, s.x2),
      shelfRight: right,
      currentX: {for (final st in stacks) st.id: st.left},
      occupied: _fixedAt(math.max(s.y1, s.y2)),
    );
    final target = {for (final move in moves) move.placementId: move.x};
    final moved = [for (final st in stacks) if (target.containsKey(st.id)) st];
    if (moved.every((st) => _isTrashed(st.lead))) {
      _say(l10n.roomTidyAlready);
      return;
    }
    // In order and around the dividers they can need more shelf than they
    // took before.
    if (moved.any(
        (st) => target[st.id]! + st.right - st.left > right + 0.0005)) {
      _sayNoRoom(s);
      return;
    }
    await _step(() async {
      for (final st in moved) {
        final shift = target[st.id]! - st.left;
        for (final pb in st.books) {
          await repo.layout
              .updatePlacement(pb.placement.id, x: pb.placement.x + shift);
        }
        for (final prop in _props) {
          if (st.books.any((pb) => _standsOn(prop, pb))) {
            await repo.layout.moveProp(prop.id, x: prop.x + shift, y: prop.y);
          }
        }
      }
      await _applyGravity();
    });
    if (mounted) {
      int count(Iterable<_Stack> of) => of
          .expand((st) => st.books)
          .where((pb) => !_isTrashed(pb))
          .length;
      _say(l10n.roomTidied(count(moved), count(seen)));
    }
  }

  /// [base] with everything lying on it. It goes by the name of its lowest book
  /// that isn't in the trash.
  _Stack _stackOn(PlacedBook base, Map<String, String> lying) {
    final ids = withStacks([base.placement.id], lying);
    final books = [
      for (final pb in _standing)
        if (ids.contains(pb.placement.id)) pb,
    ]..sort((a, b) => a.placement.y.compareTo(b.placement.y));
    return (
      id: base.placement.id,
      lead: books.where((pb) => !_isTrashed(pb)).firstOrNull ?? base,
      books: books,
      left: books.map((pb) => pb.placement.x).reduce(math.min),
      right: books
          .map((pb) => pb.placement.x + _footOf(pb).w)
          .reduce(math.max),
    );
  }

  Future<TidySort?> _askTidySort() => showDialog<TidySort>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
          title: Text(L10n.of(dialogContext).roomTidyTitle),
          children: [
            for (final sort in TidySort.values)
              SimpleDialogOption(
                onPressed: () => Navigator.of(dialogContext).pop(sort),
                child: Text(sort.labelOf(L10n.of(dialogContext))),
              ),
          ],
        ),
      );

  /// Generates the printable label sheet and hands it to the system.
  Future<void> _printLabels() async {
    final l10n = L10n.of(context);
    final shelves = [
      for (final s in _shelves)
        if (ShelfKind.parse(s.kind).holdsBooks) s,
    ];
    if (shelves.isEmpty) {
      _say(l10n.roomLabelsNone);
      return;
    }
    final labels = [
      for (final s in shelves)
        ShelfLabel(
          shelfId: s.id,
          environmentName: widget.environmentName,
          shelfName: s.label,
          bookCount: _carriedBy([s])
              .books
              .where((pb) => !_isTrashed(pb))
              .length,
        ),
    ]..sort((a, b) =>
        a.displayNameOf(l10n).compareTo(b.displayNameOf(l10n)));

    final file = File(p.join(
      (await getTemporaryDirectory()).path,
      'vellum-labels-${DateTime.now().millisecondsSinceEpoch}.html',
    ));
    await file.writeAsString(buildLabelSheetHtml(
      l10n: l10n,
      labels: labels,
      title: l10n.roomLabelsSheetTitle(widget.environmentName),
    ));
    final opened = await openOrShare(file, mimeType: 'text/html');
    if (!mounted) return;
    _say(opened ? l10n.roomLabelsOpened : l10n.roomLabelsSaved(file.path));
  }

  /// Saves the room as a PNG.
  ///
  /// Captures exactly what is on screen, deliberately: framing the picture is
  /// what the pan and zoom you already have are for, and re-deriving a "whole
  /// room" bounding box would produce a different image from the one you set up.
  Future<void> _saveSnapshot() async {
    final l10n = L10n.of(context);
    final boundary =
        _canvasKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) {
      _say(l10n.roomSnapNothing);
      return;
    }
    // 2× so the picture survives being looked at on a phone or printed small.
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) {
      if (mounted) _say(l10n.roomSnapFailed);
      return;
    }
    final safeName = widget.environmentName
        .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '-')
        .toLowerCase();
    final file = File(p.join(
      (await getTemporaryDirectory()).path,
      'vellum-$safeName-${DateTime.now().millisecondsSinceEpoch}.png',
    ));
    await file.writeAsBytes(bytes.buffer.asUint8List());
    final opened = await openOrShare(file, mimeType: 'image/png');
    if (!mounted) return;
    _say(opened ? l10n.roomSnapSaved : l10n.roomSnapSavedTo(file.path));
  }

  void _say(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  // ---- build --------------------------------------------------------------

  /// Walks this room against its map (plan 5 #30).
  Future<void> _startStocktake() async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => StocktakePage(
        repository: repo,
        environmentId: widget.environmentId,
        scopeLabel: widget.environmentName,
      ),
    ));
  }

  /// The room as a navigable list (plan 5 #42).
  ///
  /// The canvas carries the same information as one spoken summary, but a
  /// summary can only be heard start to finish. This sheet is the version you
  /// can move through item by item — and it turns out to be the fastest way to
  /// answer "what's on the middle shelf?" with a mouse, too, which is why it
  /// sits in the toolbar rather than behind an accessibility setting.
  Future<void> _showRoomContents() async {
    final l10n = L10n.of(context);
    final summaries = summarizeRoom(l10n,
        shelves: _shelves, placed: _placed, props: _props);
    // A shelf, then each book on it.
    final rows = <(ShelfSummary, PlacedBook?)>[
      for (final shelf in summaries) ...[
        (shelf, null),
        for (final book in shelf.books) (shelf, book),
      ],
    ];
    final picked = await showModalBottomSheet<PlacedBook>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: summaries.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Text(l10n.roomEmptySheet),
              )
            : ListView.builder(
                shrinkWrap: true,
                itemCount: rows.length,
                itemBuilder: (context, i) => switch (rows[i]) {
                  (final shelf, null) => ListTile(
                      leading: const Icon(Icons.shelves),
                      title: Text(shelf.name),
                      subtitle: switch (shelf.besidesBooks(l10n)) {
                        final String text => Text(text),
                        null => null,
                      },
                    ),
                  // The way to a single book without a pointer: the canvas has
                  // no order to walk its spines in, this list does.
                  (_, final book?) => ListTile(
                      contentPadding:
                          const EdgeInsetsDirectional.only(start: 56, end: 16),
                      title: Text(book.book.title),
                      selected: book.placement.id == _selectedId,
                      onTap: () => Navigator.pop(sheetContext, book),
                    ),
                },
              ),
      ),
    );
    if (picked == null || !mounted) return;
    final foot = _footOf(picked);
    _focusOn(picked.placement, width: foot.w, height: foot.h);
    setState(() => _selectedId = picked.placement.id);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        title: _searchOpen
            ? TextField(
                controller: _search,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: l10n.roomSearchHint,
                  border: InputBorder.none,
                ),
                onChanged: (value) => setState(() => _query = value),
              )
            : Text(widget.environmentName),
        // Seven-plus actions plus the leading back arrow don't fit an
        // ordinary phone width: the room name (the title) was losing the
        // fight for space and getting squeezed to nothing, which is also what
        // made the search field unusable the moment it opened — it inherited
        // the same crowded row instead of taking it over. Search now replaces
        // the row outright while it's open, the way the readers' in-book
        // search already does; closed, only the two actions people reach for
        // while building a room (add a bookcase, add a shelf) stay on the bar,
        // and everything else — including zoom, which pinch and the scroll
        // wheel already do — moves into "More".
        actions: _searchOpen
            ? [
                IconButton(
                  tooltip: l10n.roomCloseSearchTooltip,
                  onPressed: () => setState(() {
                    _searchOpen = false;
                    _search.clear();
                    _query = '';
                  }),
                  icon: const Icon(Icons.close),
                ),
              ]
            : [
                if (_historyInBar) _historyButtons(),
                IconButton(
                  tooltip: l10n.roomSearchTooltip,
                  onPressed: () => setState(() => _searchOpen = true),
                  icon: const Icon(Icons.search),
                ),
                IconButton(
                  tooltip: l10n.roomAddBookcaseTooltip,
                  onPressed: _addBookcase,
                  icon: const Icon(Icons.shelves),
                ),
                IconButton(
                  tooltip: l10n.roomAddShelfTooltip,
                  onPressed: _addShelf,
                  icon: const Icon(Icons.horizontal_rule),
                ),
                PopupMenuButton<String>(
                  tooltip: l10n.roomMoreTooltip,
                  onSelected: (choice) async {
                    switch (choice) {
                      case 'prop':
                        await _addProp();
                      case 'contents':
                        await _showRoomContents();
                      case 'zoom-in':
                        _zoomAt(_viewCentre(), 1.25);
                      case 'zoom-out':
                        _zoomAt(_viewCentre(), 0.8);
                      case 'labels':
                        await _printLabels();
                      case 'snapshot':
                        await _saveSnapshot();
                      case 'stocktake':
                        await _startStocktake();
                      case 'photo-check' || 'photo-arrange':
                        final rebuilt = await openShelfPhoto(
                          context, repo, widget.settings, //
                          environmentId: widget.environmentId,
                          environmentName: widget.environmentName,
                          arrange: choice == 'photo-arrange',
                        );
                        if (rebuilt) await _loadEnvironment();
                      case 'backdrop':
                        await _chooseBackdrop();
                      case 'calibrate':
                        await _calibrateBackdrop();
                      case 'backdrop-opacity':
                        await _showBackdropSettings();
                      case 'measure':
                        setState(() {
                          _measuring = !_measuring;
                          _measureFrom = null;
                          _measureTo = null;
                        });
                      case 'decor':
                        await _showRoomDecor();
                      case 'help':
                        _showHelp();
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'prop',
                      child: Text(l10n.roomMenuProp),
                    ),
                    PopupMenuItem(
                      value: 'contents',
                      child: Text(l10n.roomMenuContents),
                    ),
                    PopupMenuItem(
                      value: 'zoom-in',
                      child: Text(l10n.roomMenuZoomIn),
                    ),
                    PopupMenuItem(
                      value: 'zoom-out',
                      child: Text(l10n.roomMenuZoomOut),
                    ),
                    const PopupMenuDivider(),
                    PopupMenuItem(
                      value: 'measure',
                      child: Text(_measuring
                          ? l10n.roomMenuStopMeasuring
                          : l10n.roomMenuMeasure),
                    ),
                    PopupMenuItem(
                      value: 'decor',
                      child: Text(l10n.roomMenuDecor),
                    ),
                    PopupMenuItem(
                      value: 'backdrop',
                      child: Text(_environment?.backdropPath == null
                          ? l10n.roomMenuAddPhoto
                          : l10n.roomMenuChangePhoto),
                    ),
                    if (_environment?.backdropPath != null) ...[
                      PopupMenuItem(
                        value: 'calibrate',
                        child: Text(l10n.roomMenuCalibrate),
                      ),
                      PopupMenuItem(
                        value: 'backdrop-opacity',
                        child: Text(l10n.roomMenuPhotoStrength),
                      ),
                    ],
                    PopupMenuItem(
                      value: 'labels',
                      child: Text(l10n.roomMenuLabels),
                    ),
                    PopupMenuItem(
                      value: 'snapshot',
                      child: Text(l10n.roomMenuSnapshot),
                    ),
                    PopupMenuItem(
                      value: 'stocktake',
                      child: Text(l10n.roomMenuStocktake),
                    ),
                    PopupMenuItem(
                      value: 'photo-check',
                      child: Text(l10n.shelfPhotoMenuCheck),
                    ),
                    PopupMenuItem(
                      value: 'photo-arrange',
                      child: Text(l10n.shelfPhotoMenuArrange),
                    ),
                    PopupMenuItem(value: 'help', child: Text(l10n.roomMenuHelp)),
                  ],
                ),
              ],
      ),
      // Listen to settings so a spine-artwork preference change repaints the
      // books (they use widget.settings.spineArt in _bookVisual).
      body: Stack(
        fit: StackFit.expand,
        children: [
          ListenableBuilder(
        listenable: widget.settings,
        builder: (context, _) => StreamBuilder<List<PhysicalShelf>>(
          stream: _shelvesStream,
          builder: (context, shelfSnap) {
            _shelves = shelfSnap.data ?? const [];
            return StreamBuilder<List<PlacedBook>>(
              stream: _placedStream,
              builder: (context, bookSnap) {
                final standing = bookSnap.data ?? const <PlacedBook>[];
                if (!identical(standing, _lastPlaced)) {
                  _lastPlaced = standing;
                  _trashed = standing.where(_isTrashed).toList();
                  _placed = _trashed.isEmpty
                      ? standing
                      : [
                          for (final pb in standing)
                            if (!_isTrashed(pb)) pb,
                        ];
                  // Forget the reusable visuals of books no longer here.
                  final ids = {for (final pb in _placed) pb.placement.id};
                  _visuals.removeWhere((id, _) => !ids.contains(id));
                  // Selected and gone: the bar under it goes by itself, but
                  // the button it hides is outside this builder.
                  if (_selectedId != null && !ids.contains(_selectedId)) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted &&
                          !_placed.any((p) => p.placement.id == _selectedId)) {
                        setState(() => _selectedId = null);
                      }
                    });
                  }
                }
                return StreamBuilder<List<RoomProp>>(
                  stream: _propsStream,
                  builder: (context, propSnap) {
                _props = propSnap.data ?? const [];
                return LayoutBuilder(
                  builder: (context, constraints) {
                    // The floor stays where it is from the bottom edge, so a
                    // window made shorter doesn't push the room out of it.
                    final height = constraints.maxHeight;
                    final origin = _origin;
                    if (origin == null) {
                      _origin = Offset(40, height - 90);
                    } else if (height != _canvasHeight) {
                      _origin = origin.translate(0, height - _canvasHeight);
                    }
                    _canvasHeight = height;
                    _maybeFocusInitial();
                    // The boundary is what `_saveSnapshot` captures, so it wraps
                    // the room and nothing else — no app bar, no snackbar.
                    //
                    // The Semantics wrapper is the canvas's accessible
                    // alternative (plan 5 #42): a drag-and-drop spatial view
                    // has no useful traversal order, so it reports as a single
                    // node describing the room shelf by shelf, and the canvas
                    // and its spines are excluded, or they would announce
                    // themselves as well, out of any order. The bars over it
                    // stay reachable.
                    return Semantics(
                      container: true,
                      explicitChildNodes: true,
                      label: roomSemanticLabel(
                        l10n,
                        summarizeRoom(l10n,
                            shelves: _shelves, placed: _placed, props: _props),
                      ),
                      hint: l10n.roomSemanticsHint,
                      child: RepaintBoundary(
                        key: _canvasKey,
                        child: _buildCanvas(constraints),
                      ),
                    );
                  },
                );
                  },
                );
              },
            );
          },
        ),
      ),
          // Over the room rather than in it: not part of a saved picture, and
          // not swallowed by the room's one spoken description.
          if (!_historyInBar)
            Positioned(top: 8, left: 8, child: _historyButtons(floating: true)),
        ],
      ),
      // Hidden while anything else owns the bottom of the screen: the
      // selected-book toolbar, and the grouping bar — which was the bug, since
      // this knew about the first mode and not the second, and sat on top of
      // its Cancel and Group buttons.
      floatingActionButton: !showAddBooksButton(
        bookSelected: _selectedId != null,
        grouping: _grouping != null,
      )
          ? null
          : FloatingActionButton.extended(
              onPressed: _addBooks,
              icon: const Icon(Icons.add),
              label: Text(l10n.roomAddBooksFab),
            ),
    );
  }

  /// A phone's bar has no room for two more buttons beside the room's name.
  bool get _historyInBar => MediaQuery.sizeOf(context).width >= 600;

  Widget _historyButtons({bool floating = false}) => HistoryButtons(
        history: _history,
        onUndo: _undo,
        onRedo: _redo,
        floating: floating,
      );

  Offset _viewCentre() {
    final size = context.size ?? const Size(400, 600);
    return Offset(size.width / 2, size.height / 2);
  }

  void _showHelp() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(L10n.of(context).roomHelpTitle),
        content: Text(L10n.of(context).roomHelpBody),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(L10n.of(context).roomHelpGotIt),
          ),
        ],
      ),
    );
  }

  Widget _buildCanvas(BoxConstraints constraints) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final selected = _selectedId == null
        ? null
        : _placed
            .where((p) => p.placement.id == _selectedId)
            .cast<PlacedBook?>()
            .firstWhere((p) => true, orElse: () => null);

    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        // Esc clears the current selection.
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            _selectedId != null) {
          setState(() => _selectedId = null);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Stack(
        children: [
        Positioned.fill(
          child: ExcludeSemantics(child: Listener(
            onPointerDown: _onPointerDown,
            onPointerUp: (event) => _fingers.remove(event.pointer),
            onPointerCancel: (event) => _fingers.remove(event.pointer),
            onPointerSignal: (event) {
              // Sideways is not a zoom either way.
              if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
                _zoomAt(event.localPosition, event.scrollDelta.dy < 0 ? 1.1 : 0.9);
              }
            },
            child: GestureDetector(
              onScaleStart: _onScaleStart,
              onScaleUpdate: _onScaleUpdate,
              onScaleEnd: _onScaleEnd,
              // Selection used to fall out of a scale gesture that ended
              // without movement, which never fired for a plain mouse click —
              // so on a desktop a book could only be selected by right-
              // clicking it or by starting to drag it. An explicit tap
              // handler says what it means.
              onTapUp: (d) => _selectAt(d.localPosition),
              onLongPressStart: (d) =>
                  _contextMenuAt(d.localPosition, d.globalPosition),
              onSecondaryTapDown: (d) =>
                  _contextMenuAt(d.localPosition, d.globalPosition),
              child: CustomPaint(
                painter: RoomPainter(
                  shelves: _shelves,
                  locale: L10n.of(context).localeName,
                  origin: _origin!,
                  camera: _originVN,
                  scale: _scale,
                  line: theme.colorScheme.outlineVariant,
                  plank: theme.colorScheme.primary,
                  label: theme.colorScheme.onSurfaceVariant,
                  draggingIds: {for (final part in _dragGroup) part.id},
                  shelfDelta: _shelfDeltaVN,
                  backdrop: _backdrop,
                  backdropSource: _backdropSource,
                  backdropOpacity: _environment?.backdropOpacity ?? 0.5,
                  backdropScale: _environment?.backdropScale,
                  backdropOffset: Offset(
                    _environment?.backdropOffsetX ?? 0,
                    _environment?.backdropOffsetY ?? 0,
                  ),
                  measureFrom: _measureFrom,
                  measureTo: _measureTo,
                  measureColor: theme.colorScheme.tertiary,
                  // The room's own look (next features #10). Null falls back to
                  // the theme, which is what a room made before this had.
                  wallColor: _colorOrNull(_environment?.wallColor),
                  floorColor: _colorOrNull(_environment?.floorColor),
                  surfaces: _environment?.roomSurfaces ?? true,
                  // Ticks are only for picking the parts of a new group. A
                  // *selected* bookcase gets one box round the whole thing.
                  highlightIds: _grouping ?? const {},
                  outlines: unlockedBoxes(_shelves),
                  pieceColor: theme.colorScheme.tertiary,
                  pieces: [
                    for (final prop in _props)
                      // The one being dragged is drawn over the shelves until
                      // it is let go, so it can be seen on the way.
                      if (_layerOf(prop) == PropLayer.behindShelves &&
                          prop.id != _dragPropId)
                        (
                          kind: PropKind.parse(prop.kind),
                          x: prop.x,
                          y: prop.y,
                          w: prop.widthM,
                          h: prop.heightM,
                          chosen: _chosenColor(prop),
                        ),
                  ],
                ),
                size: Size.infinite,
              ),
            ),
          )),
        ),
        // Everything that lives in the room — props, books, the one being
        // dragged — in one layer the camera moves by a transform. A pan changes
        // only the transform: the books are neither rebuilt nor repainted.
        Positioned.fill(
          child: ExcludeSemantics(child: IgnorePointer(
            child: ValueListenableBuilder<Offset?>(
              valueListenable: _originVN,
              child: RepaintBoundary(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                  // Props are drawn in two passes, either side of the books,
                  // because which side a prop belongs on is a property of the
                  // prop (issue #10 item 4). Behind is the default and the
                  // ordinary case — an ornament pushed to the back of a shelf,
                  // with the spines readable in front of it. In front is for
                  // the things that really do stand at the edge.
                  for (final prop in _props)
                    if (_layerOf(prop) == PropLayer.behindBooks ||
                        (!prop.inFront && prop.id == _dragPropId))
                      _ridingPropIds.contains(prop.id)
                          ? _ridingPropWidget(prop)
                          : _propWidget(prop),
                  // Books (each in its own RepaintBoundary; the one being
                  // dragged is drawn as a live overlay instead of in this
                  // static list).
                  for (final pb in _placed)
                    if (pb.placement.id != _dragId)
                      (_dragShelfId != null &&
                              _ridingIds.contains(pb.placement.id))
                          ? _ridingBookWidget(pb)
                          : _bookWidget(pb),
                  // The other pass. Before the dragged book, not after:
                  // whatever is under your finger stays visible, or dragging a
                  // book behind a plant would mean dragging something you
                  // cannot see.
                  for (final prop in _props)
                    if (prop.inFront)
                      _ridingPropIds.contains(prop.id)
                          ? _ridingPropWidget(prop)
                          : _propWidget(prop),
                  if (_dragId != null) _draggedBookOverlay(),
                  ],
                ),
              ),
              builder: (context, origin, child) => Transform.translate(
                offset: origin ?? Offset.zero,
                child: child,
              ),
            ),
          )),
        ),
        // Empty-state hint.
        if (_placed.isEmpty && _shelves.isEmpty)
          Center(
            child: ExcludeSemantics(child: Text(
              l10n.roomEmptyHint,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: inkOn(_colorOrNull(_environment?.wallColor),
                    theme.colorScheme.onSurfaceVariant),
              ),
            )),
          ),
        // Persistent tip on how to edit — a small box top-right, under the
        // zoom icons.
        if (_placed.isNotEmpty || _shelves.isNotEmpty)
          Positioned(
            top: 8,
            right: 8,
            child: Container(
              width: 150,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface.withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              child: ExcludeSemantics(child: Text(
                l10n.roomEditTip,
                style: theme.textTheme.bodySmall,
              )),
            ),
          ),
        // Scale readout.
        Positioned(
          left: 12,
          bottom: 12,
          child: ExcludeSemantics(child: ValueListenableBuilder<Offset?>(
            valueListenable: _originVN,
            builder: (context, origin, _) => ScaleBar(
              scale: _scale,
              on: _colorOrNull((origin?.dy ?? 0) < _canvasHeight - 24
                  ? _environment?.floorColor
                  : _environment?.wallColor),
            ),
          )),
        ),
        if (_grouping != null)
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.roomGroupingBar(_grouping!.length),
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _grouping = null),
                      child: Text(l10n.cancel),
                    ),
                    FilledButton(
                      onPressed: _grouping!.length < 2 ? null : _finishGrouping,
                      child: Text(l10n.roomGroup),
                    ),
                  ],
                ),
              ),
            ),
          ),
        // Selected-book toolbar.
        if (selected != null)
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: SelectionBar(
              title: selected.book.title,
              onOpen: () => _openBook(selected),
              onRotate: () => _rotateSelected(selected),
              onResize: () => _resizeSelected(selected),
              onRemove: () => _removeSelected(selected),
              onClose: () => setState(() => _selectedId = null),
            ),
          ),
        ],
      ),
    );
  }

  /// A book resting at its stored placement. In its own RepaintBoundary so a
  /// neighbour being dragged doesn't force it to re-raster.
  Widget _bookWidget(PlacedBook pb) {
    final f = _footOf(pb);
    final topLeft = _worldToLayer(Offset(pb.placement.x, pb.placement.y + f.h));
    return Positioned(
      left: topLeft.dx,
      top: topLeft.dy,
      width: f.w * _scale,
      height: f.h * _scale,
      child: RepaintBoundary(child: _bookVisual(pb, dragging: false)),
    );
  }

  /// A book riding a shelf that's being dragged: positioned live from
  /// [_shelfDeltaVN] so it follows the plank frame-for-frame, mirroring the
  /// dragged-book overlay. On release its new position is persisted.
  Widget _ridingBookWidget(PlacedBook pb) {
    final f = _footOf(pb);
    final w = f.w * _scale;
    final h = f.h * _scale;
    return Positioned.fill(
      child: ValueListenableBuilder<Offset>(
        valueListenable: _shelfDeltaVN,
        child: RepaintBoundary(child: _bookVisual(pb, dragging: false)),
        builder: (context, delta, child) {
          final topLeft = _worldToLayer(
            Offset(pb.placement.x + delta.dx, pb.placement.y + delta.dy + f.h),
          );
          return Stack(
            children: [
              Positioned(
                left: topLeft.dx,
                top: topLeft.dy,
                width: w,
                height: h,
                child: child!,
              ),
            ],
          );
        },
      ),
    );
  }

  /// The book currently under the finger, positioned live from [_dragPosVN] so
  /// dragging repaints only this overlay — the rest of the canvas is untouched.
  Widget _draggedBookOverlay() {
    PlacedBook? dragged;
    for (final pb in _placed) {
      if (pb.placement.id == _dragId) {
        dragged = pb;
        break;
      }
    }
    if (dragged == null) return const SizedBox.shrink();
    final pb = dragged;
    final f = _footOf(pb);
    final w = f.w * _scale;
    final h = f.h * _scale;
    return Positioned.fill(
      child: ValueListenableBuilder<Offset>(
        valueListenable: _dragPosVN,
        // `child` (the spine artwork) is built once and reused every frame; only
        // the surrounding Positioned is recomputed from the drag position.
        child: _bookVisual(pb, dragging: true),
        builder: (context, dragPos, child) {
          final topLeft = _worldToLayer(Offset(dragPos.dx, dragPos.dy + f.h));
          return Stack(
            children: [
              Positioned(
                left: topLeft.dx,
                top: topLeft.dy,
                width: w,
                height: h,
                child: child!,
              ),
            ],
          );
        },
      ),
    );
  }

  /// One prop, positioned and drawn. Dragging moves it; a long-press or a
  /// right-click offers to take it away.
  Widget _propWidget(RoomProp prop) {
    final kind = PropKind.parse(prop.kind);
    final dragging = _dragPropId == prop.id;
    final at = dragging ? _propDragPos : Offset(prop.x, prop.y);
    final topLeft = _worldToLayer(Offset(at.dx, at.dy + prop.heightM));
    return Positioned(
      left: topLeft.dx,
      top: topLeft.dy,
      width: prop.widthM * _scale,
      height: prop.heightM * _scale,
      child: IgnorePointer(
        child: Opacity(
          opacity: dragging ? 0.75 : 1,
          child: PropArt(
            kind: kind,
            // The room's own colour rather than one of its own, so a shelf of
            // ornaments reads as one scene instead of a collection of stickers.
            color: Theme.of(context).colorScheme.tertiary,
            chosen: _chosenColor(prop),
          ),
        ),
      ),
    );
  }

  /// A prop standing on the shelf being dragged: follows [_shelfDeltaVN] live,
  /// so it moves *with* the plank rather than catching up on release.
  Widget _ridingPropWidget(RoomProp prop) {
    final kind = PropKind.parse(prop.kind);
    return Positioned.fill(
      child: ValueListenableBuilder<Offset>(
        valueListenable: _shelfDeltaVN,
        child: PropArt(
          kind: kind,
          color: Theme.of(context).colorScheme.tertiary,
          chosen: _chosenColor(prop),
        ),
        builder: (context, delta, child) {
          final topLeft = _worldToLayer(
            Offset(prop.x + delta.dx, prop.y + delta.dy + prop.heightM),
          );
          return Stack(
            children: [
              Positioned(
                left: topLeft.dx,
                top: topLeft.dy,
                width: prop.widthM * _scale,
                height: prop.heightM * _scale,
                child: IgnorePointer(child: child!),
              ),
            ],
          );
        },
      ),
    );
  }

  Color? _chosenColor(RoomProp prop) =>
      prop.color == null ? null : Color(prop.color!);

  PropLayer _layerOf(RoomProp prop) =>
      PropKind.parse(prop.kind).layerOf(inFront: prop.inFront);

  /// The topmost prop in [layer] under the screen point [at].
  RoomProp? _propAt(Offset at, PropLayer layer) => _props.reversed
      .where((p) => _layerOf(p) == layer && _propRect(p).contains(at))
      .firstOrNull;

  /// The screen box a prop occupies, for hit-testing.
  Rect _propRect(RoomProp prop) {
    final topLeft = _worldToScreen(Offset(prop.x, prop.y + prop.heightM));
    return topLeft & Size(prop.widthM * _scale, prop.heightM * _scale);
  }

  /// The visual for a placed book: the same spine artwork as the digital shelf
  /// (cover slice or generated), a quarter-turn for a flat book so its title
  /// still reads left-to-right, and a selection outline. Purely visual —
  /// gestures are handled by the canvas.
  ///
  /// A resting book's visual is reused while nothing it shows has changed: a
  /// zoom step or a selection rebuilds the page, and handing Flutter the very
  /// same widget object tells it the subtree below needs no rebuilding — only
  /// the box around it, which is what a zoom actually changes.
  Widget _bookVisual(PlacedBook pb, {required bool dragging}) {
    // Dimmed, not hidden, when a search is running and this book doesn't match:
    // the room stays a room, and the matches stand out because everything else
    // recedes.
    final dimmed = _query.trim().isNotEmpty && !_matchesQuery(pb);
    if (dragging) return _buildBookVisual(pb, dragging: true, dimmed: dimmed);
    final key = (
      pb.placement,
      pb.book,
      _selectedId == pb.placement.id,
      _pulseId == pb.placement.id,
      dimmed,
      widget.settings.spineArt,
      _decodeScale ?? _scale,
      _tooSmallForTitle(pb),
      Theme.of(context).colorScheme,
    );
    final cached = _visuals[pb.placement.id];
    if (cached != null && cached.key == key) return cached.widget;
    final built = _buildBookVisual(pb, dragging: false, dimmed: dimmed);
    _visuals[pb.placement.id] = (key: key, widget: built);
    return built;
  }

  /// [_bookVisual]'s reusable widgets, by placement id.
  bool _tooSmallForTitle(PlacedBook pb) {
    final f = _footOf(pb);
    return (pb.placement.rotation == 90 ? f.w : f.h) * _scale <
        SpineFace.barestLength;
  }

  final _visuals = <String, ({Object key, Widget widget})>{};

  Widget _buildBookVisual(
    PlacedBook pb, {
    required bool dragging,
    required bool dimmed,
  }) {
    final selected = _selectedId == pb.placement.id;
    final flat = pb.placement.rotation == 90;
    final foot = _footOf(pb);
    Widget spine = SpineFace(
      book: pb.book,
      coverFile: repo.coverFileOf(pb.book),
      spineArt: widget.settings.spineArt,
      decodeHeight: (flat ? foot.w : foot.h) * (_decodeScale ?? _scale),
      bare: _tooSmallForTitle(pb),
    );
    if (flat) spine = RotatedBox(quarterTurns: 3, child: spine);
    return IgnorePointer(
      child: Opacity(
        opacity: dimmed ? 0.22 : (dragging ? 0.85 : 1),
        child: Stack(
          fit: StackFit.expand,
          children: [
            spine,
            if (_pulseId == pb.placement.id) _pulseRing(),
            if (selected)
              DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: Theme.of(context).colorScheme.secondary,
                    width: 2.5,
                  ),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The "here it is" marker: a ring that breathes a few times and stops.
  Widget _pulseRing() {
    final colour = Theme.of(context).colorScheme.tertiary;
    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, _) => DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: colour, width: 2 + _pulse.value * 3),
          borderRadius: BorderRadius.circular(3),
          boxShadow: [
            BoxShadow(
              color: colour.withValues(alpha: 0.55 * (1 - _pulse.value)),
              blurRadius: 14 * _pulse.value + 4,
              spreadRadius: 3 * _pulse.value,
            ),
          ],
        ),
      ),
    );
  }
}
