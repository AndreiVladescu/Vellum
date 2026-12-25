import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../add_book/add_book_page.dart';
import '../../add_book/cover/cover_reader.dart';
import '../../data/database.dart';
import '../../data/library_repository.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../reader/ai/ai_client.dart';
import '../../reader/ai/ai_settings.dart';
import '../../reader/ai/ai_setup_sheet.dart';
import '../../settings/app_settings.dart';
import '../../widgets/page_insets.dart';
import '../environment_editor_page.dart';
import '../stocktake.dart';
import 'photo_parts.dart';
import 'photo_room_page.dart';
import 'seen_shelf.dart';
import 'shelf_check.dart';
import 'shelf_model.dart';
import 'shelf_reader.dart';

/// What the page needs from the device and the network, so that a test can
/// stand in for a camera, a text recogniser and a model.
class ShelfPhotoSource {
  const ShelfPhotoSource();

  bool get hasCamera => Platform.isAndroid || Platform.isIOS;

  /// The path of a picture, or null when the person backed out.
  Future<String?> pick({required bool camera}) async {
    // As taken: a spine at the far end of a shelf needs every pixel there is.
    final shot = await ImagePicker().pickImage(
      source: camera ? ImageSource.camera : ImageSource.gallery,
      requestFullMetadata: false,
    );
    return shot?.path;
  }

  Future<bool> canReadHere() => coverReaderAvailable();
  Future<SeenPhoto> readHere(String path) => readShelfPhoto(path);
  Future<AiSettings> aiSettings() => AiSettings.load();

  ShelfModel model(AiSettings settings) => ShelfModel(
        baseUrl: settings.baseUrl,
        model: settings.model,
        apiKey: settings.apiKey,
      );
  Future<PhotoToSend> prepare(String path) => photoToSend(path);
}

/// Opens [ShelfPhotoPage]. True when the room it was opened from was rebuilt.
Future<bool> openShelfPhoto(
  BuildContext context,
  LibraryRepository repository,
  AppSettingsStore settings, {
  String? environmentId,
  String? environmentName,
  PhysicalShelf? shelf,
  bool arrange = false,
}) async =>
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ShelfPhotoPage(
          repository: repository,
          settings: settings,
          environmentId: environmentId,
          environmentName: environmentName,
          shelfId: shelf?.id,
          scopeLabel: switch (shelf?.label?.trim()) {
            final label? when label.isNotEmpty => label,
            _ => null,
          },
          arrange: arrange,
        ),
      ),
    ) ??
    false;

/// A photo of a shelf against the library: what is on it, what is not in the
/// library, and what the room has there that the photo does not show. From
/// here a room can be made of it.
///
/// Nothing in the library or in a room changes on this page by itself; every
/// change is a button.
class ShelfPhotoPage extends StatefulWidget {
  const ShelfPhotoPage({
    super.key,
    required this.repository,
    required this.settings,
    this.environmentId,
    this.environmentName,
    this.shelfId,
    this.scopeLabel,
    this.arrange = false,
    this.source = const ShelfPhotoSource(),
  }) : assert(shelfId == null || environmentId != null);

  final LibraryRepository repository;
  final AppSettingsStore settings;

  /// The room the photo is of, if it is of one that is drawn already.
  final String? environmentId;
  final String? environmentName;

  /// One shelf of it; null for the whole room.
  final String? shelfId;

  /// What is being checked, for the title. Defaults to the room's name.
  final String? scopeLabel;

  /// Opened to rebuild the room rather than to check it: what the photo does
  /// not show is then of no interest.
  final bool arrange;
  final ShelfPhotoSource source;

  @override
  State<ShelfPhotoPage> createState() => _ShelfPhotoPageState();
}

class _ShelfPhotoPageState extends State<ShelfPhotoPage> {
  String? _path;

  /// The camera's own file, ours to delete.
  var _taken = false;
  ui.Image? _image;
  bool? _canRead;
  AiSettings? _ai;

  /// What is being waited for, or null.
  String? _busy;
  ShelfModel? _asking;

  /// Counts the readings begun, so a cancelled one that still ends is ignored.
  var _turn = 0;
  String? _error;
  ShelfCheck? _check;
  String? _readBy;

  List<PlacedBook> _placed = const [];
  Map<String, String> _elsewhere = const {};

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    final can = await widget.source.canReadHere();
    final ai = await widget.source.aiSettings();
    if (!mounted) return;
    setState(() {
      _canRead = can;
      _ai = ai;
    });
  }

  @override
  void dispose() {
    _asking?.close();
    _image?.dispose();
    _dropTaken();
    super.dispose();
  }

  void _dropTaken() {
    final path = _path;
    if (!_taken || path == null) return;
    _taken = false;
    File(path).delete().ignore();
  }

  Future<void> _pick({required bool camera}) async {
    final l10n = L10n.of(context);
    try {
      final path = await widget.source.pick(camera: camera);
      if (path == null || !mounted) return;
      final image = await loadShelfPhoto(path);
      if (!mounted) {
        image.dispose();
        return;
      }
      _dropTaken();
      setState(() {
        _path = path;
        _taken = camera;
        _image?.dispose();
        _image = image;
        _check = null;
        _error = null;
      });
    } on Exception catch (e) {
      // The codec's own words help nobody.
      if (mounted) {
        setState(() => _error = '$e'.contains('image')
            ? l10n.shelfPhotoNotPicture
            : l10n.shelfPhotoFailed('$e'));
      }
    }
  }

  void _again() => setState(() {
        _check = null;
        _error = null;
      });

  void _cancel() {
    _asking?.close();
    setState(() {
      _asking = null;
      _turn++;
      _busy = null;
    });
  }

  Future<void> _run(
    String busy,
    String readBy,
    Future<SeenPhoto> Function(String path) read,
  ) async {
    final l10n = L10n.of(context);
    final path = _path!;
    final turn = ++_turn;
    setState(() {
      _busy = busy;
      _error = null;
    });
    bool stale() => !mounted || turn != _turn;
    void fail(String message) {
      if (stale()) return;
      setState(() {
        _busy = null;
        _error = message;
      });
    }

    try {
      final photo = await read(path);
      if (stale()) return;
      if (photo.isEmpty) return fail(l10n.shelfPhotoNothing);
      final repo = widget.repository;
      final library = await repo.watchAllBooks().first;
      final authors = await repo.watchAuthorsByBook().first;
      final placed = await _scope();
      final check = ShelfCheck.of(photo, library, authors,
          expected: {for (final p in placed) p.book.id});
      if (stale()) return;
      setState(() {
        _busy = null;
        _check = check;
        _readBy = readBy;
        _placed = placed;
      });
      await _findElsewhere();
    } on UnreadablePhoto {
      fail(l10n.shelfPhotoNotPicture);
    } on AiException catch (e) {
      fail(e.messageOf(l10n));
    } on Exception catch (e) {
      fail(l10n.shelfPhotoFailed('$e'));
    }
  }

  Future<void> _readHere() {
    final l10n = L10n.of(context);
    return _run(l10n.shelfPhotoReading, l10n.shelfPhotoByDevice,
        widget.source.readHere);
  }

  Future<void> _askModel(AiSettings ai) {
    final l10n = L10n.of(context);
    return _run(
        l10n.shelfPhotoAsking(ai.model), l10n.shelfPhotoByModel(ai.model),
        (path) async {
      final model = _asking = widget.source.model(ai);
      try {
        return await model.read(await widget.source.prepare(path));
      } finally {
        model.close();
        if (_asking == model) _asking = null;
      }
    });
  }

  Future<void> _setUp(AiSettings ai) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => AiSetupSheet(settings: ai),
    );
    if (mounted) setState(() {});
  }

  /// The books the room has where the photo was taken.
  Future<List<PlacedBook>> _scope() async {
    final room = widget.environmentId;
    if (room == null) return const [];
    final layout = widget.repository.layout;
    final placed = await layout.watchPlacedBooks(room).first;
    final shelf = widget.shelfId;
    return shelf == null
        ? placed
        : onShelf(
            shelfId: shelf,
            placed: placed,
            shelves: await layout.watchShelves(room).first,
          );
  }

  /// Where the room list has the books that are not expected here.
  Future<void> _findElsewhere() async {
    final here = {for (final p in _placed) p.book.id};
    final out = <String, String>{};
    for (final book in _check!.known.values) {
      if (here.contains(book.id)) continue;
      final seen = await widget.repository.layout.sightingsOf(book.id);
      if (seen.isNotEmpty) out[book.id] = seen.first.display;
    }
    if (mounted) setState(() => _elsewhere = out);
  }

  void _settle(SeenBook seen, Book? book) {
    setState(() => _check!.settle(seen, book));
    unawaited(_findElsewhere());
  }

  Future<void> _choose(SeenBook seen) async {
    final book = await pickOneBook(context, widget.repository);
    if (book != null && mounted) _settle(seen, book);
  }

  Future<void> _add(SeenBook seen) async {
    String? added;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AddBookPage(
          repository: widget.repository,
          settings: widget.settings,
          initialCover: CoverText(
            title: seen.title.isEmpty ? seen.text : seen.title,
            author: seen.author,
            lines: [seen.text],
          ),
          onAdded: (id, _) => added = id,
        ),
      ),
    );
    if (added == null) return;
    final books = await widget.repository.watchAllBooks().first;
    final book = books.where((b) => b.id == added).firstOrNull;
    if (book != null && mounted) _settle(seen, book);
  }

  Future<void> _remove(PlacedBook entry) async {
    final l10n = L10n.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.stocktakeRemoveTitle(entry.book.title)),
        content: Text(l10n.stocktakeRemoveBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.stocktakeRemove),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await widget.repository.layout.removePlacement(entry.placement);
    final placed = await _scope();
    if (mounted) setState(() => _placed = placed);
  }

  Future<void> _makeRoom() async {
    final made = await Navigator.of(context).push(
      MaterialPageRoute<MadeRoom>(
        builder: (_) => PhotoRoomPage(
          repository: widget.repository,
          settings: widget.settings,
          check: _check!,
          image: _image!,
          photoPath: _path!,
          environmentId: widget.environmentId,
          environmentName: widget.environmentName,
        ),
      ),
    );
    if (!mounted) return;
    if (made != null) {
      final name = made.name;
      if (name == null) {
        Navigator.of(context).pop(true);
        return;
      }
      unawaited(Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => EnvironmentEditorPage(
            repository: widget.repository,
            settings: widget.settings,
            environmentId: made.id,
            environmentName: name,
          ),
        ),
        result: false,
      ));
    } else {
      // Books changed over there are changed here.
      setState(() {});
      unawaited(_findElsewhere());
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final scope = widget.scopeLabel ?? widget.environmentName;
    return Scaffold(
      appBar: AppBar(
        title: Text(switch (scope) {
          _ when widget.arrange => l10n.photoRoomTitle,
          final scope? => l10n.shelfPhotoTitleFor(scope),
          null => l10n.shelfPhotoTitle,
        }),
        actions: [
          if (_check != null)
            IconButton(
              tooltip: l10n.shelfPhotoAnother,
              onPressed: _again,
              icon: const Icon(Icons.replay),
            ),
        ],
      ),
      body: _check != null ? _result(context) : _start(context),
    );
  }

  // --- Before ----------------------------------------------------------------

  Widget _start(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final image = _image;
    final note = theme.textTheme.bodyMedium
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: ListView(
          padding: pageInsets(context, const EdgeInsets.fromLTRB(20, 16, 20, 24)),
          children: [
            if (image == null) ...[
              Icon(Icons.photo_camera_back_outlined,
                  size: 56, color: theme.colorScheme.primary),
              const SizedBox(height: 16),
              Text(l10n.shelfPhotoIntro, textAlign: TextAlign.center, style: note),
              const SizedBox(height: 20),
            ] else ...[
              ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.4),
                child: Center(
                  heightFactor: 1,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: RawImage(image: image, fit: BoxFit.contain),
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (_error case final error?) ...[
              Semantics(
                liveRegion: true,
                child: Text(error,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.colorScheme.error)),
              ),
              const SizedBox(height: 16),
            ],
            if (_busy case final busy?) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(busy, textAlign: TextAlign.center),
              ),
              const SizedBox(height: 8),
              Center(
                child: TextButton(onPressed: _cancel, child: Text(l10n.cancel)),
              ),
            ] else if (image == null)
              ..._pickButtons(l10n, first: true)
            else ...[
              ..._ways(context, note),
              const Divider(height: 32),
              ..._pickButtons(l10n, first: false),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _pickButtons(L10n l10n, {required bool first}) {
    Widget button(bool camera, {required bool filled}) {
      final icon = Icon(camera
          ? Icons.photo_camera_outlined
          : Icons.photo_library_outlined);
      final label = Text(camera
          ? l10n.copyPhotosTake
          : first
              ? l10n.shelfPhotoChoose
              : l10n.shelfPhotoAnother);
      void press() => _pick(camera: camera);
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: filled
            ? FilledButton.icon(onPressed: press, icon: icon, label: label)
            : TextButton.icon(onPressed: press, icon: icon, label: label),
      );
    }

    final camera = widget.source.hasCamera;
    return [
      if (camera) button(true, filled: first),
      button(false, filled: first && !camera),
    ];
  }

  /// The two ways to read the photo, each with where it goes.
  List<Widget> _ways(BuildContext context, TextStyle? note) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final ai = _ai;
    return [
      if (_canRead == false)
        Text(l10n.shelfPhotoNoReader, style: note)
      else ...[
        FilledButton.icon(
          onPressed: _canRead == null ? null : _readHere,
          icon: const Icon(Icons.document_scanner_outlined),
          label: Text(l10n.shelfPhotoReadHere),
        ),
        const SizedBox(height: 6),
        Text(l10n.shelfPhotoReadHereNote, style: note),
      ],
      const SizedBox(height: 20),
      if (ai != null && ai.isConfigured) ...[
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _askModel(ai),
                icon: const Icon(Icons.auto_awesome_outlined),
                label: Text(l10n.shelfPhotoAskModel),
              ),
            ),
            IconButton(
              tooltip: l10n.aiWhereTooltip,
              onPressed: () => _setUp(ai),
              icon: const Icon(Icons.settings_outlined),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          ai.isLocal
              ? l10n.shelfPhotoGoesLocal(ai.model)
              : l10n.shelfPhotoWillBeSent(ai.host),
          style: note?.copyWith(
              color: ai.isLocal ? null : theme.colorScheme.error),
        ),
      ] else if (ai != null) ...[
        OutlinedButton.icon(
          onPressed: () => _setUp(ai),
          icon: const Icon(Icons.auto_awesome_outlined),
          label: Text(l10n.aiNameModel),
        ),
        const SizedBox(height: 6),
        Text(l10n.shelfPhotoModelNote, style: note),
      ],
    ];
  }

  // --- After -----------------------------------------------------------------

  Widget _result(BuildContext context) => LayoutBuilder(
        builder: (context, box) {
          final list = ListView(
            padding: pageInsets(context, const EdgeInsets.only(bottom: 24)),
            children: _sections(context),
          );
          if (box.maxWidth < 900) return list;
          return Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 8, 20),
                  child: Center(child: _framed(context)),
                ),
              ),
              SizedBox(width: 520, child: list),
            ],
          );
        },
      );

  Widget _framed(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final check = _check!;
    return FramedPhoto(
      image: _image!,
      photo: check.photo,
      colorOf: (book) => switch (check.stateOf(book)) {
        SpineState.known => colors.primary,
        SpineState.unsure => colors.tertiary,
        SpineState.unknown => colors.error,
        SpineState.unread => null,
      },
    );
  }

  List<Widget> _sections(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final check = _check!;
    final unsure = check.inState(SpineState.unsure);
    final unknown = check.inState(SpineState.unknown);
    final unread = check.inState(SpineState.unread).length;
    final known = check.known;
    final result = check.against(_placed, locationOf: (id) => _elsewhere[id]);
    final scoped = widget.environmentId != null && !widget.arrange;
    final here = {for (final p in result.confirmed) p.book.id};

    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.shelfPhotoFoundCount(
                  {for (final b in known.values) b.id}.length),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              [_readBy!, if (unread > 0) l10n.shelfPhotoUnread(unread)].join(' '),
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            (widget.arrange ? FilledButton.icon : FilledButton.tonalIcon)(
              onPressed: _makeRoom,
              icon: const Icon(Icons.shelves),
              label: Text(l10n.shelfPhotoMakeRoom),
            ),
          ],
        ),
      ),
      if (unsure.isNotEmpty) ...[
        _Heading(l10n.shelfPhotoUnsureTitle(unsure.length),
            l10n.shelfPhotoUnsureNote),
        for (final seen in unsure) _question(context, seen),
      ],
      if (scoped && result.missing.isNotEmpty) ...[
        _Heading(l10n.shelfPhotoNotSeenTitle(result.missing.length),
            l10n.shelfPhotoNotSeenNote),
        for (final entry in result.missing)
          ListTile(
            leading: const Icon(Icons.visibility_off_outlined),
            // The button goes under a title that needs the whole line.
            title: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(entry.book.title),
                TextButton(
                  onPressed: () => _remove(entry),
                  child: Text(l10n.stocktakeRemoveFromMap),
                ),
              ],
            ),
          ),
      ],
      if (unknown.isNotEmpty) ...[
        _Heading(l10n.shelfPhotoUnknownTitle(unknown.length),
            l10n.shelfPhotoUnknownNote),
        for (final seen in unknown)
          _spine(
            seen,
            title: Text(seen.label, maxLines: 2, overflow: TextOverflow.ellipsis),
            trailing: Wrap(
              children: [
                TextButton(
                  onPressed: () => _add(seen),
                  child: Text(l10n.shelfPhotoAdd),
                ),
                TextButton(
                  onPressed: () => _choose(seen),
                  child: Text(l10n.shelfPhotoMine),
                ),
              ],
            ),
          ),
      ],
      if (known.isNotEmpty) ...[
        _Heading(l10n.shelfPhotoFoundTitle(known.length), ''),
        for (final MapEntry(key: seen, value: book) in known.entries)
          ListTile(
            leading: const Icon(Icons.check),
            title: Text(book.title),
            subtitle: !scoped || here.contains(book.id)
                ? null
                : Text(switch (_elsewhere[book.id]) {
                    final place? => l10n.stocktakePlacedIn(place),
                    _ => l10n.stocktakeUnplaced,
                  }),
            trailing: IconButton(
              tooltip: l10n.shelfPhotoChange,
              onPressed: () => _reconsider(seen, book),
              icon: const Icon(Icons.edit_outlined),
            ),
          ),
      ],
    ];
  }

  /// One spine: its piece of the photo, then what there is to say about it.
  Widget _spine(SeenBook seen, {Widget? title, required Widget trailing}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PhotoCrop(image: _image!, photo: _check!.photo, book: seen),
            if (title != null) ...[const SizedBox(height: 6), title],
            trailing,
          ],
        ),
      );

  Widget _question(BuildContext context, SeenBook seen) {
    final l10n = L10n.of(context);
    final expected = _check!.expectedFor(seen);
    final books = _check!.candidatesFor(seen);
    return _spine(
      seen,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (seen.isReadable)
            Text(l10n.shelfPhotoReads(seen.label),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall),
          if (expected != null) Text(l10n.shelfPhotoIsThis(expected.title)),
        ],
      ),
      trailing: _Choices(
        books: books,
        yesNo: expected != null && books.length == 1,
        onBook: (book) => _settle(seen, book),
        onNone: () => _settle(seen, null),
        onOther: () => _choose(seen),
      ),
    );
  }

  Future<void> _reconsider(SeenBook seen, Book now) async {
    final l10n = L10n.of(context);
    final others = [
      for (final b in _check!.candidatesFor(seen))
        if (b.id != now.id) b,
    ];
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, sheetBottomInset(sheet) + 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(now.title, style: Theme.of(sheet).textTheme.titleMedium),
            const SizedBox(height: 12),
            PhotoCrop(image: _image!, photo: _check!.photo, book: seen),
            if (seen.isReadable) ...[
              const SizedBox(height: 6),
              Text(l10n.shelfPhotoReads(seen.label),
                  style: Theme.of(sheet).textTheme.bodySmall),
            ],
            const SizedBox(height: 8),
            _Choices(
              books: others,
              onBook: (book) {
                Navigator.pop(sheet);
                _settle(seen, book);
              },
              onNone: () {
                Navigator.pop(sheet);
                _settle(seen, null);
              },
              onOther: () {
                Navigator.pop(sheet);
                _choose(seen);
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// The answers to "which book is this?".
class _Choices extends StatelessWidget {
  const _Choices({
    required this.books,
    required this.onBook,
    required this.onNone,
    required this.onOther,
    this.yesNo = false,
  });

  final List<Book> books;

  /// The one book was named in the question above.
  final bool yesNo;
  final void Function(Book book) onBook;
  final VoidCallback onNone;
  final VoidCallback onOther;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final book in books)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: OutlinedButton(
              onPressed: () => onBook(book),
              child: Text(yesNo ? l10n.shelfPhotoYes : book.title),
            ),
          ),
        Wrap(
          children: [
            TextButton(
              onPressed: onNone,
              child: Text(yesNo ? l10n.shelfPhotoNo : l10n.shelfPhotoNone),
            ),
            TextButton(onPressed: onOther, child: Text(l10n.shelfPhotoOther)),
          ],
        ),
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.note);

  final String title;
  final String note;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(title,
                style: theme.textTheme.titleSmall
                    ?.copyWith(color: theme.colorScheme.primary)),
          ),
          if (note.isNotEmpty)
            Text(note,
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}
