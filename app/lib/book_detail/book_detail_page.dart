import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/attach_audio.dart';
import '../audio/audio_formats.dart';
import '../data/book_file_validation.dart';
import '../data/catalogue_enrich.dart';
import '../data/database.dart';
import '../data/library_repository.dart';
import '../data/shelf_service.dart';
import '../l10n/gen/app_localizations.dart';
import '../l10n/labels.dart';
import '../loans/borrow_requests.dart';
import '../navigation_history.dart';
import '../physical/find_copy.dart';
import '../server/connection_store.dart';
import '../server/write_access_request.dart';
import '../settings/app_settings.dart';
import '../settings/appearance.dart';
import '../settings/wallpaper.dart';
import '../snack_bars.dart';
import '../up_next/up_next_actions.dart';
import '../widgets/adaptive.dart';
import '../widgets/page_bar.dart';
import '../widgets/page_insets.dart';
import 'annotations_section.dart';
import 'book_actions_bar.dart';
import 'book_heading.dart';
import 'book_jacket.dart';
import 'detail_parts.dart';
import 'edit_book_sheet.dart';
import 'formats_section.dart';
import 'lend_sheet.dart';
import 'physical_copies_section.dart';
import 'reader_notes_section.dart';
import 'reading_stats_section.dart';
import 'send_to_device_sheet.dart';
import 'series_section.dart';

/// A book's own page: the book standing on a shelf with who it is beside it,
/// everything recorded about it below the board, and what you can do with it
/// along the top.
class BookDetailPage extends StatelessWidget {
  const BookDetailPage({
    super.key,
    required this.book,
    required this.repository,
    this.settings,
    this.connection,
    this.onGenreTap,
  });

  /// Snapshot used before the first stream event arrives.
  final Book book;
  final LibraryRepository repository;

  /// Needed only to ask to borrow a book someone else owns (plan 5 #49).
  final ServerConnection? connection;

  /// Needed only to open the room editor for *Find my copy* (plan 5 #28); the
  /// action is hidden when a caller has no settings store to hand.
  final AppSettingsStore? settings;

  /// Tapping a genre chip closes this page and filters the shelf by that genre.
  final void Function(String genre)? onGenreTap;

  @override
  Widget build(BuildContext context) {
    // Watch the row so reading progress / edits update live.
    return StreamBuilder<Book?>(
      stream: repository.watchBook(book.id),
      initialData: book,
      builder: (context, snapshot) {
        final current = snapshot.data;
        if (current == null) {
          // Deleted while this page was open: by a sync, or a merge.
          return _BookGone(fromShelf: onGenreTap != null);
        }
        return _BookDetailBody(
          book: current,
          repository: repository,
          settings: settings,
          connection: connection,
          onGenreTap: onGenreTap,
        );
      },
    );
  }
}

/// The button that leaves the page. Only the shelf hands over a genre filter,
/// so having one means the shelf is what is underneath. From anywhere else (an
/// author, a room) the button can't promise that and just says Back.
BookAction _backAction(BuildContext context, {required bool fromShelf}) {
  final l10n = L10n.of(context);
  return BookAction(
    icon: Icons.arrow_back,
    label: fromShelf
        ? l10n.shelfTab
        : MaterialLocalizations.of(context).backButtonTooltip,
    tooltip: fromShelf ? l10n.detailBackToShelf : null,
    onPressed: () => Navigator.of(context).maybePop(),
  );
}

/// What is left of the page when its book is deleted under it: says so, and
/// keeps the way back.
class _BookGone extends StatelessWidget {
  const _BookGone({required this.fromShelf});

  final bool fromShelf;

  @override
  Widget build(BuildContext context) {
    final back = _backAction(context, fromShelf: fromShelf);
    return Scaffold(
      body: PageWithBar(
        bar: PageBar(
          children: [
            BarAction(
              icon: back.icon,
              label: back.label,
              tooltip: back.tooltip,
              onPressed: back.onPressed,
            ),
          ],
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              L10n.of(context).detailBookRemoved,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    );
  }
}

class _BookDetailBody extends StatefulWidget {
  const _BookDetailBody({
    required this.book,
    required this.repository,
    this.settings,
    this.connection,
    this.onGenreTap,
  });

  final Book book;
  final LibraryRepository repository;
  final AppSettingsStore? settings;
  final ServerConnection? connection;
  final void Function(String genre)? onGenreTap;

  @override
  State<_BookDetailBody> createState() => _BookDetailBodyState();
}

class _BookDetailBodyState extends State<_BookDetailBody> {
  bool _dragging = false;

  /// Counts cover changes made here. It is the jacket's key, so a new cover
  /// gets a new jacket: the file keeps its path, and the old one would go on
  /// showing the picture it already loaded.
  int _coverChanges = 0;

  /// Turning a phone, or resizing the window, moves the notes to another place
  /// in the layout. A GlobalKey lets the field move there with what has been
  /// typed and not saved yet, instead of starting again empty.
  final _notesKey = GlobalKey();

  late final _sittings =
      ReadingStatsSection.watchSittings(repository, book.id);
  late final _inUpNext = repository.upNext.watchContains(book.id);
  late final _annotations = repository.annotations.watchForBook(book.id);

  Book get book => widget.book;
  LibraryRepository get repository => widget.repository;

  /// Whether to offer "Ask to borrow" (plan 5 #49). Needs a connected server
  /// that supports it; the server itself refuses a request for a book you own,
  /// which is the authoritative check — this only keeps the button honest.
  bool get _canRequestBorrow {
    final connection = widget.connection;
    return connection != null &&
        connection.isConnected &&
        (connection.capabilities?.hasFeature('borrow_requests') ?? false);
  }

  /// Handles files dropped anywhere on the page: images become the cover,
  /// PDFs/EPUBs are attached, anything else is rejected.
  Future<void> _handleDrop(List<XFile> files) async {
    final l10n = L10n.of(context);
    var attached = 0;
    var coverChanged = false;
    String? message;
    final audio = <String>[];
    for (final file in files) {
      if (isAudioFormat(extensionOf(file.path))) {
        audio.add(file.path); // one audiobook from all of them, below
        continue;
      }
      final kind = await classifyBookFile(file.path);
      if (kind == BookFileKind.image) {
        await repository.setCoverFromFile(book.id, file.path);
        coverChanged = true;
        message = l10n.detailCoverUpdated;
      } else if (kind.isBook) {
        await repository.attachFile(book.id, file.path);
        attached++;
      } else {
        message = l10n.detailOnlyPdfEpubImage;
      }
    }
    if (coverChanged) _coverChanged();
    if (attached > 0) {
      message = l10n.detailAttachedFiles(attached);
    }
    if (mounted && message != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
    if (audio.isNotEmpty && mounted) {
      await attachAudioToBook(context,
          repository: repository, bookId: book.id, paths: audio);
    }
  }

  Future<void> _pickCover() async {
    // Read before the awaits: the group name shows in the system file dialog.
    final l10n = L10n.of(context);
    final group = XTypeGroup(
      label: l10n.detailImagesTypeGroup,
      extensions: const ['jpg', 'jpeg', 'png', 'gif', 'webp'],
    );
    final picked = await openFile(acceptedTypeGroups: [group]);
    if (picked == null) return;
    if (await classifyBookFile(picked.path) != BookFileKind.image) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.detailNotAnImage)),
        );
      }
      return;
    }
    await repository.setCoverFromFile(book.id, picked.path);
    _coverChanged();
  }

  void _coverChanged() {
    if (mounted) setState(() => _coverChanges++);
  }

  Future<void> _coverFromFirstPage() async {
    final l10n = L10n.of(context);
    final ok = await repository.setCoverFromFirstPage(book.id);
    if (ok) _coverChanged();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? l10n.detailCoverFromFirstPage
                : l10n.detailCoverNeedsPdf,
          ),
        ),
      );
    }
  }

  /// Flips the per-book sync opt-out, and says what that means — including the
  /// part people get wrong: excluding a book that has already been pushed does
  /// not recall it, because taking it off the server would remove it for
  /// everyone the library is shared with.
  Future<void> _toggleSync(Book book) async {
    final excluded = !book.syncExcluded;
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    await repository.setSyncExcluded(book.id, excluded);
    if (!mounted) return;
    messenger.showSnackBar(
      appSnackBar(
        content: Text(excluded
            ? l10n.detailSyncOffSnack
            : l10n.detailSyncOnSnack),
      ),
    );
  }

  /// Asks the catalogues about this book — the only way a book with no file
  /// gets a cover, since there is no first page to take one from.
  Future<void> _lookUpOnline() async {
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    messenger.showSnackBar(SnackBar(
      content: Text(l10n.detailLookingUp),
      duration: const Duration(seconds: 2),
    ));
    try {
      final outcome = await repository.enrich.fill(book);
      messenger.showSnackBar(SnackBar(
        content: Text(switch (outcome) {
          EnrichOutcome.filled => l10n.detailEnrichFilled,
          EnrichOutcome.alreadyComplete => l10n.detailEnrichComplete,
          EnrichOutcome.notFound => l10n.detailEnrichNotFound,
        }),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.detailLookupFailed('$e'))));
    }
  }

  void _openEditSheet() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => EditBookSheet(
      book: book,
      repository: repository,
      onPickCover: _pickCover,
      onCoverFromFirstPage: _coverFromFirstPage,
      onLookUpOnline: _lookUpOnline,
    ),
  );

  /// The lend "mini menu": pick a physical copy to lend out or mark returned,
  /// without hunting through the page. See [LendSheet].
  void _openLendSheet() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => LendSheet(book: book, repository: repository),
  );

  /// A sheet listing custom shelves with checkmarks; tapping one toggles this
  /// book's membership. Live via the shelves + membership streams.
  void _openShelfPicker() => showModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: StreamBuilder<List<Shelf>>(
        stream: repository.watchShelves(),
        builder: (context, shelvesSnap) {
          // Same rule as the library's chip row: a shelf you declined is not
          // one you can add a book to. Nor is one that fills itself.
          final settings = widget.settings;
          final shelves = [
            for (final s in shelvesByHand(shelvesSnap.data ?? const []))
              if (shelfIsShown(
                s,
                myUserId: widget.connection?.userId ?? '',
                acceptByDefault: settings?.acceptSharedShelves ?? true,
              ))
                s,
          ];
          return StreamBuilder<Set<String>>(
            stream: repository.watchShelfIdsFor(book.id),
            builder: (context, memberSnap) {
              final member = memberSnap.data ?? const <String>{};
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(L10n.of(context).detailAddToShelf),
                    ),
                  ),
                  if (shelves.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(L10n.of(context).detailNoShelvesYet),
                    ),
                  // Only the shelves scroll, so "New shelf" is always there.
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final shelf in shelves)
                          CheckboxListTile(
                            title: Text(shelf.name),
                            value: member.contains(shelf.id),
                            onChanged: (on) => (on ?? false)
                                ? repository.addToShelf(book.id, shelf.id)
                                : repository.removeFromShelf(book.id, shelf.id),
                          ),
                      ],
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.add),
                    title: Text(L10n.of(context).detailNewShelfItem),
                    onTap: () async {
                      final name = await _promptNewShelfName();
                      if (name != null && name.isNotEmpty) {
                        final id = await repository.createShelf(name);
                        await repository.addToShelf(book.id, id);
                      }
                    },
                  ),
                ],
              );
            },
          );
        },
      ),
    ),
  );

  Future<String?> _promptNewShelfName() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(L10n.of(context).shelfNew),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration:
              InputDecoration(hintText: L10n.of(context).shelfNameHint),
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(L10n.of(context).cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: Text(L10n.of(context).create),
          ),
        ],
      ),
    );
  }

  Future<void> _revert() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(L10n.of(dialogContext).detailRevertTitle),
        content: Text(L10n.of(dialogContext).detailRevertBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(L10n.of(dialogContext).cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(L10n.of(dialogContext).detailRevertConfirm),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await repository.revertToDefault(book);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).detailReverted)),
      );
    }
  }

  Future<void> _trash() async {
    // Capture these now: trashing the book makes the parent StreamBuilder emit
    // null and unmount this widget, so `context` would no longer be mounted to
    // pop or to show the undo snackbar with.
    final l10n = L10n.of(context);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.detailTrashTitle(book.title)),
        content: Text(l10n.detailTrashBody(TrashService.graceperiod.inDays)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.moveToTrash),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await repository.trashBook(book.id);
    navigator.pop(NavigationHistory.gone);
    // The grace period makes an in-place undo cheap and honest: restoring is
    // one column write, not a restore from backup.
    messenger.showSnackBar(
      appSnackBar(
        content: Text(l10n.detailMovedToTrash(book.title)),
        action: SnackBarAction(
          label: l10n.undo,
          onPressed: () => repository.restoreBook(book.id),
        ),
      ),
    );
  }

  void _openSendSheet() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => SendToDeviceSheet(
      book: book,
      repository: repository,
      connection: widget.connection!,
    ),
  );

  /// Adds the book to "Up next", or takes it off when it is there.
  Future<void> _toggleUpNext(bool listed) => listed
      ? removeFromUpNext(context, repository, [book.id])
      : addToUpNext(context, repository, [book.id]);

  Widget _bar(L10n l10n, {required bool upNext}) {
    final settings = widget.settings;
    final connection = widget.connection;
    return BookActionsBar(
      book: book,
      repository: repository,
      back: _backAction(context, fromShelf: widget.onGenreTap != null),
      main: [
        BookAction(
          icon: Icons.handshake_outlined,
          label: l10n.detailLendOrReturn,
          onPressed: _openLendSheet,
        ),
        BookAction(
          icon: Icons.bookmark_add_outlined,
          label: l10n.detailAddToShelf,
          onPressed: _openShelfPicker,
        ),
      ],
      others: [
        // Not for a book you only want: there is nothing to read yet, and the
        // wishlist is its list.
        if (!WishlistService.isWanted(book))
          BookAction(
            icon: upNext ? Icons.playlist_remove : Icons.low_priority,
            label: l10n.upNextTitle,
            tooltip: upNext ? l10n.upNextRemove : l10n.upNextAdd,
            selected: upNext,
            onPressed: () => _toggleUpNext(upNext),
          ),
        if (settings != null)
          BookAction(
            icon: Icons.travel_explore_outlined,
            label: l10n.detailFindMyCopy,
            onPressed: () => findMyCopy(context, repository, settings, book),
          ),
        // Whether this book travels to the server, and the switch for it.
        // Shown whatever the connection state: it is a standing decision
        // about the book, and hiding it until you happen to be connected
        // would make it undiscoverable on the device you set up offline.
        BookAction(
          icon: book.syncExcluded
              ? Icons.cloud_off_outlined
              : Icons.cloud_done_outlined,
          label: book.syncExcluded
              ? l10n.detailSyncOffLabel
              : l10n.detailSyncOnLabel,
          tooltip: book.syncExcluded
              ? l10n.detailSyncOffTooltip
              : l10n.detailSyncOnTooltip,
          onPressed: () => _toggleSync(book),
        ),
        BookAction(
          icon: Icons.edit_outlined,
          label: l10n.detailEditDetails,
          onPressed: _openEditSheet,
        ),
      ],
      more: [
        // Only for a book you don't own: asking to borrow your own book is a
        // button that can only produce an error.
        if (_canRequestBorrow)
          BookAction(
            icon: Icons.front_hand_outlined,
            label: l10n.detailAskToBorrow,
            onPressed: () => promptBorrowRequest(
              context,
              connection!,
              book.id,
              book.title,
              // Whoever added it is who owns it — the same name the page shows
              // under "Added by".
              owner: book.addedBy,
            ),
          ),
        // Offered on a synced library only — `addedBy` is set by a pull, so it
        // is the app's one signal that this book came from a server with an
        // owner to ask. Whether *this* account can already edit it is the
        // server's to answer, and it does, in a sentence.
        if (connection?.isConnected == true && book.addedBy != null)
          BookAction(
            icon: Icons.edit_note,
            label: l10n.detailAskToEdit,
            onPressed: () => promptWriteAccessRequest(
              context,
              connection!,
              book.id,
              book.title,
            ),
          ),
        // Only when the server has a mailer (plan 5 #53) — the file and the
        // outbound email both live there.
        if (SendToDeviceSheet.availableOn(connection))
          BookAction(
            icon: Icons.send_to_mobile,
            label: l10n.detailSendToDevice,
            onPressed: _openSendSheet,
          ),
        if (repository.canRevert(book))
          BookAction(
            icon: Icons.settings_backup_restore,
            label: l10n.detailRevertButton,
            onPressed: _revert,
          ),
      ],
      trash: BookAction(
        icon: Icons.delete_outline,
        label: l10n.moveToTrash,
        onPressed: _trash,
        destructive: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Theme(
      // Desktop themes pull buttons in to 40 pixels; here they stay as tall
      // as on a phone.
      data: theme.copyWith(visualDensity: VisualDensity.standard),
      child: Scaffold(
        body: DropTarget(
          onDragEntered: (_) => setState(() => _dragging = true),
          onDragExited: (_) => setState(() => _dragging = false),
          onDragDone: (details) {
            setState(() => _dragging = false);
            _handleDrop(details.files);
          },
          child: Container(
            foregroundDecoration: _dragging
                ? BoxDecoration(
                    border: Border.all(color: scheme.primary, width: 3),
                    color: scheme.primary.withValues(alpha: 0.06),
                  )
                : null,
            child: PageWithBar(
              bar: StreamBuilder<bool>(
                stream: _inUpNext,
                builder: (context, listed) => _bar(
                  L10n.of(context),
                  upNext: listed.data ?? false,
                ),
              ),
              body: _content(),
            ),
          ),
        ),
      ),
    );
  }

  /// The scrolling part. The two streams are read out here because they decide
  /// which columns there are: a book never read has no "Your reading" at all.
  Widget _content() => StreamBuilder<List<ReadingSession>>(
    stream: _sittings,
    builder: (context, sittings) => StreamBuilder<List<Annotation>>(
      stream: _annotations,
      // The wall and the board run to the side edges; [_sidePadding] keeps
      // their contents clear of a camera notch.
      builder: (context, annotations) => LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final sections = _Sections(
            // Twice the text size needs twice the room to stay in columns.
            columns: width / _textScale >= _fourColumnsFrom
                ? 4
                : width >= wideFrom
                    ? 2
                    : 1,
            textScale: _textScale,
            library: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DigitalFormatsSection(book: book, repository: repository),
                const SizedBox(height: 8),
                PhysicalCopiesSection(book: book, repository: repository),
                const SizedBox(height: 8),
                SeriesSection(book: book, repository: repository),
              ],
            ),
            reading: (sittings.data ?? const []).isEmpty
                ? null
                : ReadingStatsSection(book: book, repository: repository),
            annotations: (annotations.data ?? const []).isEmpty
                ? null
                : AnnotationsSection(
                    book: book,
                    repository: repository,
                    annotations: annotations.data!,
                  ),
            notes: ReaderNotesSection(
              key: _notesKey,
              book: book,
              repository: repository,
            ),
          );
          return SingleChildScrollView(
            padding: pageInsets(context, EdgeInsets.zero),
            child: width >= wideFrom
                ? _wide(width, sections)
                : _narrow(width, sections),
          );
        },
      ),
    ),
  );

  /// From here the four sections stand side by side and the publishing facts
  /// get a column of their own beside the title.
  static const _fourColumnsFrom = 1200.0;

  double get _textScale => MediaQuery.textScalerOf(context).scale(16) / 16;

  /// The book beside its title on the wall, the sections below the board.
  Widget _wide(double width, Widget sections) {
    final roomy = width / _textScale >= _fourColumnsFrom;
    final gap = roomy ? 48.0 : 32.0;
    final padding = _sidePadding(width, gap, 1440);
    // Half the window is wall. From the window's height, not the page's, so
    // the book doesn't shrink when a keyboard opens.
    final windowHeight = MediaQuery.sizeOf(context).height;
    final jacketHeight = math.min(
      (windowHeight * 0.45).clamp(150.0, 440.0),
      (width - padding.horizontal) * 0.35,
    );
    final above = (windowHeight * 0.07).clamp(24.0, 62.0);
    final jacketWidth = BookJacket.widthAt(jacketHeight);
    final facts = _facts(L10n.of(context));
    // A phone on its side: the wall has to fit above the bar with the book in
    // sight, so the facts move below the board.
    final short = windowHeight < 600;
    final heading = _heading(
      titleSize: roomy ? 48 : 38,
      descriptionLines: short ? 3 : 6,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _wall(
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: above + jacketHeight),
            child: Padding(
              padding: padding,
              // A Stack rather than a Row: the text starts at the top and may
              // make the wall taller, and the book stands on the board
              // whatever that height turns out to be.
              child: Stack(
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                        jacketWidth + gap, above, 0, 24),
                    child: roomy
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: heading),
                              if (facts.isNotEmpty) ...[
                                SizedBox(width: gap),
                                SizedBox(
                                  width: 250 * _textScale,
                                  child: FactRows(facts),
                                ),
                              ],
                            ],
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              heading,
                              if (facts.isNotEmpty && !short) ...[
                                const SizedBox(height: 12),
                                FactStrip(facts),
                              ],
                            ],
                          ),
                  ),
                  Positioned(left: 0, bottom: 0, child: _jacket(jacketHeight)),
                ],
              ),
            ),
          ),
        ),
        if (short && !roomy && facts.isNotEmpty)
          Padding(
            padding: padding + const EdgeInsets.only(top: 20),
            child: FactStrip(facts),
          ),
        Padding(
          padding: padding + const EdgeInsets.only(top: 14, bottom: 32),
          child: sections,
        ),
      ],
    );
  }

  /// One column: the book on its board, then who it is, then the sections.
  Widget _narrow(double width, Widget sections) {
    final padding = _sidePadding(width, 20, readableWidth);
    final jacketHeight = math.min(
      (MediaQuery.sizeOf(context).height * 0.3).clamp(140.0, 300.0),
      (width - padding.horizontal) * 0.9,
    );
    final facts = _facts(L10n.of(context));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _wall(
          Padding(
            padding: padding + const EdgeInsets.only(top: 24),
            child: Align(
              alignment: Alignment.bottomLeft,
              child: _jacket(jacketHeight),
            ),
          ),
        ),
        Padding(
          padding: padding + const EdgeInsets.only(top: 24, bottom: 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _heading(titleSize: 32),
              if (facts.isNotEmpty) ...[
                const SizedBox(height: 16),
                FactRows(facts),
              ],
              const SizedBox(height: 16),
              const Divider(height: 1),
              const SizedBox(height: 8),
              sections,
            ],
          ),
        ),
      ],
    );
  }

  /// [child] against the shelf's wallpaper, with the shelf's board under it.
  Widget _wall(Widget child) {
    final settings = widget.settings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WallpaperBackground(
          wallpaper: settings?.wallpaper ?? Wallpaper.matched,
          // The fern wallpaper puts its child in a Stack, which would let it
          // be narrower than the wall.
          child: SizedBox(width: double.infinity, child: child),
        ),
        Container(
          height: 16,
          decoration: shelfBoardDecoration(
            settings?.shelfMaterial ?? ShelfMaterial.fallback,
            Theme.of(context).brightness,
            // It runs from edge to edge, so it has no ends to round.
          ).copyWith(borderRadius: BorderRadius.zero),
        ),
      ],
    );
  }

  Widget _jacket(double height) => BookJacket(
    key: ValueKey(_coverChanges),
    book: book,
    cover: repository.coverFileOf(book),
    height: height,
    onChangeCover: _pickCover,
  );

  Widget _heading({required double titleSize, int? descriptionLines}) =>
      BookHeading(
        book: book,
        repository: repository,
        settings: widget.settings,
        connection: widget.connection,
        onGenreTap: widget.onGenreTap,
        titleSize: titleSize,
        descriptionLines: descriptionLines,
      );

  /// The publishing facts the book has, as (label, value).
  List<(String, String)> _facts(L10n l10n) => [
    if (book.publishedYear != null)
      (l10n.detailPublishedLabel, '${book.publishedYear}'),
    if (book.publisher != null) (l10n.detailPublisherLabel, book.publisher!),
    if (book.pageCount != null)
      (l10n.detailPagesLabel, '${book.pageCount}'),
    if (book.language case final code? when code.isNotEmpty)
      (l10n.bookLanguage, languageName(l10n, code)),
    if (book.isbn != null) (l10n.detailIsbnLabel, book.isbn!),
    // Known only once a server has said so, so this is absent on a library
    // that has never synced — where the answer would be "you" for every book
    // anyway.
    if (book.addedBy != null) (l10n.detailAddedByLabel, book.addedBy!),
  ];

  /// At least [margin] on each side, more to centre the content once it would
  /// be wider than [maxWidth], and clear of a camera notch either way.
  EdgeInsets _sidePadding(double width, double margin, double maxWidth) {
    final safe = MediaQuery.paddingOf(context);
    final side = math.max(margin, (width - maxWidth) / 2 + margin);
    return EdgeInsets.only(left: side + safe.left, right: side + safe.right);
  }
}

/// The page below the board: what you have of the book, your reading, your
/// annotations and your notes, in four, two or one [columns].
class _Sections extends StatelessWidget {
  const _Sections({
    required this.columns,
    required this.textScale,
    required this.library,
    required this.reading,
    required this.annotations,
    required this.notes,
  });

  final int columns;
  final double textScale;

  /// Formats, copies and series.
  final Widget library;

  /// Null when there is nothing to show; the others then share the room.
  final Widget? reading;
  final Widget? annotations;
  final Widget notes;

  @override
  Widget build(BuildContext context) {
    // Dart: these copies let the null checks below hold.
    final reading = this.reading;
    final annotations = this.annotations;
    if (columns == 1) {
      return _stack([library, ?reading, ?annotations, notes], ruled: true);
    }
    if (columns == 2) {
      return annotations == null
          ? _table([library, _stack([?reading, notes])], const {})
          : _table([
              _stack([library, ?reading]),
              _stack([annotations, notes]),
            ], const {});
    }
    // The annotations are the text among them, so they take what is left; in
    // a book without any, the notes do.
    final cells = [
      library,
      ?reading,
      ?annotations,
      if (annotations != null)
        notes
      else
        Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 520 * textScale),
            child: notes,
          ),
        ),
    ];
    return _table(cells, {
      0: FixedColumnWidth(260 * textScale),
      if (reading != null) 1: FixedColumnWidth(270 * textScale),
      if (annotations != null)
        cells.length - 1: FixedColumnWidth(300 * textScale),
    });
  }

  static Widget _stack(List<Widget> children, {bool ruled = false}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (i, child) in children.indexed) ...[
        if (i > 0) const SizedBox(height: 12),
        if (i > 0 && ruled) ...[
          const Divider(height: 1),
          const SizedBox(height: 8),
        ],
        child,
      ],
    ],
  );

  /// A one-row Table, because a Table can rule a line between its columns as
  /// tall as the tallest of them. Columns not in [widths] share the rest.
  Widget _table(List<Widget> cells, Map<int, TableColumnWidth> widths) =>
      Builder(
        builder: (context) => Table(
          columnWidths: widths,
          border: TableBorder(
            verticalInside: BorderSide(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
          children: [
            TableRow(
              children: [
                for (final (i, cell) in cells.indexed)
                  Padding(
                    padding: EdgeInsets.only(
                      left: i == 0 ? 0 : 28,
                      right: i == cells.length - 1 ? 0 : 28,
                    ),
                    child: cell,
                  ),
              ],
            ),
          ],
        ),
      );
}
