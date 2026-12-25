import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/database.dart';
import '../../data/library_repository.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../settings/app_settings.dart';
import '../../shelf/shelf_view.dart' show SpineFace;
import '../../widgets/page_insets.dart';
import '../room_backdrop.dart';
import '../room_painter.dart';
import '../room_prop.dart';
import 'photo_parts.dart';
import 'photo_room.dart';
import 'seen_shelf.dart';
import 'shelf_check.dart';
import 'shelf_model.dart' show photoToSend;

/// The room that was written; [name] is null when one was replaced.
typedef MadeRoom = ({String id, String? name});

/// The room a photo would become, next to the photo, to be put right before it
/// is made. Pops a [MadeRoom] once a room was written.
class PhotoRoomPage extends StatefulWidget {
  const PhotoRoomPage({
    super.key,
    required this.repository,
    required this.settings,
    required this.check,
    required this.image,
    required this.photoPath,
    this.environmentId,
    this.environmentName,
  });

  final LibraryRepository repository;
  final AppSettingsStore settings;
  final ShelfCheck check;

  /// Belongs to the page before this one.
  final ui.Image image;
  final String photoPath;

  /// The room this was opened from, which can be replaced.
  final String? environmentId;
  final String? environmentName;

  @override
  State<PhotoRoomPage> createState() => _PhotoRoomPageState();
}

class _PhotoRoomPageState extends State<PhotoRoomPage> {
  final _width = TextEditingController();
  final _left = <SeenBook>{};
  Map<String, GivenSize> _sizes = const {};
  PhotoRoomPlan? _plan;

  /// Books that stand in another room, and books without a copy, if a new room
  /// is made.
  var _elsewhere = 0;
  var _move = true;
  var _backdrop = false;
  var _busy = false;

  /// Counts the plans, so one overtaken by the next is dropped.
  var _turn = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_replan());
  }

  @override
  void dispose() {
    _width.dispose();
    super.dispose();
  }

  /// What was typed, in metres; null when it is empty or makes no sense.
  double? get _typed {
    final cm = double.tryParse(_width.text.trim().replaceAll(',', '.'));
    if (cm == null || !cm.isFinite) return null;
    final m = cm / 100;
    return m < minBookcaseWidth || m > maxBookcaseWidth ? null : m;
  }

  Map<SeenBook, Book> get _books => {
        for (final MapEntry(key: seen, value: book)
            in widget.check.known.entries)
          if (!_left.contains(seen)) seen: book,
      };

  Future<void> _replan() async {
    final turn = ++_turn;
    final db = widget.repository.db;
    final books = _books;
    final sizes = await givenSizes(db, books.values.map((b) => b.id));
    final plan =
        planRoom(widget.check.photo, books, width: _typed, sizes: sizes);
    final copies = await copiesFor(db, plan, replacing: widget.environmentId);
    if (!mounted || turn != _turn) return;
    setState(() {
      _sizes = sizes;
      _plan = plan;
      _elsewhere =
          copies.where((c) => c.source == CopySource.elsewhere).length;
    });
  }

  /// Redraws at once while a width is typed; the copies do not depend on it.
  void _widthChanged(String _) {
    setState(() => _plan = planRoom(widget.check.photo, _books,
        width: _typed, sizes: _sizes));
  }

  Future<void> _tapped(PlannedBook planned) async {
    final l10n = L10n.of(context);
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(planned.book.title,
                      style: Theme.of(sheet).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  PhotoCrop(
                    image: widget.image,
                    photo: widget.check.photo,
                    book: planned.seen,
                  ),
                ],
              ),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(l10n.photoRoomChange),
              onTap: () => Navigator.pop(sheet, 'change'),
            ),
            ListTile(
              leading: const Icon(Icons.close),
              title: Text(l10n.photoRoomLeaveOut),
              onTap: () => Navigator.pop(sheet, 'leave'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'leave') {
      _left.add(planned.seen);
    } else {
      final book = await pickOneBook(context, widget.repository);
      if (book == null) return;
      widget.check.settle(planned.seen, book);
    }
    if (mounted) await _replan();
  }

  Future<void> _create() async {
    final l10n = L10n.of(context);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NameDialog(initial: l10n.photoRoomNameDefault),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    await _apply(name: name.trim());
  }

  Future<void> _replace() async {
    final l10n = L10n.of(context);
    final room = widget.environmentName!;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.photoRoomReplaceTitle(room)),
        content: Text(l10n.photoRoomReplaceBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.photoRoomReplaceGo),
          ),
        ],
      ),
    );
    if (yes == true && mounted) await _apply(replacing: widget.environmentId);
  }

  Future<void> _apply({String? name, String? replacing}) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final plan = _plan!;
    setState(() => _busy = true);
    try {
      final room = await applyPhotoRoom(
        widget.repository.layout,
        plan,
        name: name,
        replacing: replacing,
        moveFromOtherRooms: _move,
      );
      // The room is there now, with or without its picture: a photo that cannot
      // be stored must not invite making the room twice.
      if (_backdrop) {
        try {
          await _setBackdrop(room, plan);
        } on Exception catch (e) {
          messenger.showSnackBar(
              SnackBar(content: Text(l10n.backdropSaveFailed('$e'))));
        }
      }
      if (!mounted) return;
      navigator.pop<MadeRoom>((id: room, name: name));
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      messenger.showSnackBar(
          SnackBar(content: Text(l10n.shelfPhotoFailed('$e'))));
    }
  }

  /// The photo behind the room, at the room's scale and in its place.
  Future<void> _setBackdrop(String room, PhotoRoomPlan plan) async {
    // The upright copy without place and date, as a model would get it.
    final copy = await photoToSend(widget.photoPath);
    await storeRoomBackdrop(widget.repository, room, copy.jpeg);
    final metre = plan.width / math.max(1, plan.inPhoto.x2 - plan.inPhoto.x1);
    await widget.repository.layout.updateBackdrop(
      room,
      scale: Value(metre * copy.width / copy.jpegWidth),
      offsetX: -plan.inPhoto.x1 * metre,
      offsetY: skirtingMetres + plan.inPhoto.bottom * metre,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final plan = _plan;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.photoRoomTitle)),
      body: plan == null
          ? const Center(child: CircularProgressIndicator())
          : plan.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(l10n.photoRoomEmpty, textAlign: TextAlign.center),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, box) => ListView(
                    padding: pageInsets(
                        context, const EdgeInsets.fromLTRB(16, 12, 16, 24)),
                    children: [
                      _pictures(context, plan, box),
                      const SizedBox(height: 16),
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 640),
                          child: _controls(context, plan),
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }

  Widget _pictures(BuildContext context, PhotoRoomPlan plan, BoxConstraints box) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final wide = box.maxWidth >= 720;
    Widget part(String label, Widget child) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            child,
          ],
        );
    final known = _books;
    final photo = part(
      l10n.photoRoomPhoto,
      ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: wide ? math.max(260, box.maxHeight * 0.6) : 260),
        child: FramedPhoto(
          image: widget.image,
          photo: widget.check.photo,
          colorOf: (b) => known.containsKey(b) ? theme.colorScheme.primary : null,
        ),
      ),
    );
    final room = part(
      l10n.photoRoomPreview,
      SizedBox(
        height: wide ? math.max(260, box.maxHeight * 0.6) : 320,
        width: double.infinity,
        child: RoomPreview(
          plan: plan,
          repository: widget.repository,
          settings: widget.settings,
          onTap: _busy ? null : _tapped,
        ),
      ),
    );
    return wide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: photo),
              const SizedBox(width: 20),
              Expanded(child: room),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [photo, const SizedBox(height: 16), room],
          );
  }

  Widget _controls(BuildContext context, PhotoRoomPlan plan) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final note = TextStyle(color: theme.colorScheme.onSurfaceVariant);
    final unknown = widget.check.photo.books.length - _books.length;
    final typedBadly = _width.text.trim().isNotEmpty && _typed == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(photoRoomSummary(l10n, plan), style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(l10n.photoRoomTap, style: note),
        if (unknown > 0) ...[
          const SizedBox(height: 4),
          Text(l10n.photoRoomUnknown(unknown), style: note),
        ],
        const SizedBox(height: 16),
        TextField(
          controller: _width,
          onChanged: _widthChanged,
          enabled: !_busy,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            labelText: l10n.photoRoomWidth,
            hintText: (plan.width * 100).round().toString(),
            floatingLabelBehavior: FloatingLabelBehavior.always,
            errorText: typedBadly ? l10n.photoRoomWidthBad : null,
            helperMaxLines: 3,
            helperText: switch (plan.scale) {
              PhotoScale.books => l10n.photoRoomWidthBooks,
              PhotoScale.assumed => l10n.photoRoomWidthAssumed,
              PhotoScale.typed => null,
            },
          ),
        ),
        if (plan.leftOut.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            l10n.photoRoomLeftOut(
                [for (final b in plan.leftOut) b.title].join(', ')),
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ],
        const SizedBox(height: 8),
        if (_elsewhere > 0)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.photoRoomMove(_elsewhere)),
            subtitle: _move ? null : Text(l10n.photoRoomMoveOff),
            value: _move,
            onChanged: _busy ? null : (v) => setState(() => _move = v),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.photoRoomBackdrop),
          subtitle: Text(l10n.photoRoomBackdropNote),
          value: _backdrop,
          onChanged: _busy ? null : (v) => setState(() => _backdrop = v),
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _busy ? null : _create,
          child: Text(l10n.photoRoomCreate),
        ),
        if (widget.environmentId != null) ...[
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _busy ? null : _replace,
            child: Text(l10n.photoRoomReplace(widget.environmentName!)),
          ),
        ],
      ],
    );
  }
}

String photoRoomSummary(L10n l10n, PhotoRoomPlan plan) => l10n.photoRoomSummary(
      plan.books.length,
      plan.segments.where((s) => s.kind.holdsBooks).length,
    );

/// A plan drawn as the room will look, with the room's own painter and spines.
class RoomPreview extends StatelessWidget {
  const RoomPreview({
    super.key,
    required this.plan,
    required this.repository,
    required this.settings,
    this.onTap,
  });

  final PhotoRoomPlan plan;
  final LibraryRepository repository;
  final AppSettingsStore settings;
  final void Function(PlannedBook book)? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: L10n.of(context)
          .photoRoomPreviewLabel(photoRoomSummary(L10n.of(context), plan)),
      child: LayoutBuilder(
        builder: (context, box) {
          const edge = 10.0;
          final (:left, :right, :top) = plan.extent;
          final scale = math.min((box.maxWidth - 2 * edge) / (right - left),
              (box.maxHeight - 2 * edge) / top);
          final origin = Offset(
              (box.maxWidth - (right + left) * scale) / 2, box.maxHeight - edge);
          Widget at(double x, double y, double w, double h, Widget child) =>
              Positioned(
                left: origin.dx + x * scale,
                top: origin.dy - (y + h) * scale,
                width: w * scale,
                height: h * scale,
                child: child,
              );
          return ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: RoomPainter(
                      shelves: [
                        for (final (i, s) in plan.segments.indexed)
                          PhysicalShelf(
                            id: '$i',
                            environmentId: '',
                            x1: s.x1,
                            y1: s.y1,
                            x2: s.x2,
                            y2: s.y2,
                            kind: s.kind.key,
                            anchored: true,
                            createdAt: DateTime(2000),
                          ),
                      ],
                      origin: origin,
                      scale: scale,
                      line: colors.outlineVariant,
                      plank: colors.onSurfaceVariant,
                      label: colors.onSurface,
                      shelfDelta: const AlwaysStoppedAnimation(Offset.zero),
                      pieceColor: colors.tertiary,
                      pieces: [
                        for (final p in plan.props)
                          if (p.kind.place != PropPlace.shelf)
                            (
                              kind: p.kind, x: p.x, y: p.y, //
                              w: p.width, h: p.height,
                              chosen: Color(p.kind.natural.argb),
                            ),
                      ],
                    ),
                  ),
                ),
                for (final p in plan.props)
                  if (p.kind.place == PropPlace.shelf)
                    at(
                      p.x, p.y, p.width, p.height, //
                      PropArt(
                        kind: p.kind,
                        color: colors.tertiary,
                        chosen: Color(p.kind.natural.argb),
                      ),
                    ),
                for (final b in plan.books)
                  at(b.x, b.y, b.width, b.height, _book(b, scale)),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _book(PlannedBook b, double scale) {
    Widget spine = SpineFace(
      book: b.book,
      coverFile: repository.coverFileOf(b.book),
      spineArt: settings.spineArt,
      decodeHeight: math.max(b.width, b.height) * scale,
    );
    if (b.flat) spine = RotatedBox(quarterTurns: 3, child: spine);
    return Semantics(
      button: onTap != null,
      label: b.book.title,
      excludeSemantics: true,
      child: Tooltip(
        message: b.book.title,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap == null ? null : () => onTap!(b),
          child: spine,
        ),
      ),
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.initial});

  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial)
    ..selection =
        TextSelection(baseOffset: 0, extentOffset: widget.initial.length);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return AlertDialog(
      title: Text(l10n.photoRoomCreate),
      content: TextField(
        controller: _name,
        autofocus: true,
        decoration: InputDecoration(labelText: l10n.photoRoomName),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _name.text),
          child: Text(l10n.photoRoomCreate),
        ),
      ],
    );
  }
}
