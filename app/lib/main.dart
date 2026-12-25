import 'dart:async';
import 'dart:io';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart' show pdfrxFlutterInitialize;
import 'l10n/delegates.dart';
import 'l10n/gen/app_localizations.dart';
import 'l10n/labels.dart';
import 'l10n/platform_l10n.dart';

import 'account/user_profile.dart';
import 'add_book/add_book_page.dart';
import 'add_book/scan_page.dart';
import 'app_drawer.dart';
import 'audio/audio_formats.dart';
import 'loans/loan_reminders.dart';
import 'loans/loans_page.dart';
import 'book_detail/book_detail_page.dart';
import 'data/database.dart';
import 'diagnostics/error_log.dart';
import 'data/local_text_index.dart';
import 'data/library_queries.dart';
import 'data/backup_schedule.dart';
import 'data/library_repository.dart';
import 'import/filename_metadata.dart';
import 'import/csv_export_dialog.dart';
import 'import/folder_import_page.dart';
import 'import/folder_import_service.dart';
import 'import/import_plan.dart';
import 'import/incoming_share.dart';
import 'navigation_history.dart';
import 'notifications/sync_tray.dart';
import 'onboarding/first_run_sheet.dart';
import 'onboarding/sample_library.dart';
import 'physical/physical_libraries_page.dart';
import 'server/auto_pusher.dart';
import 'server/background_sync.dart';
import 'server/connection_store.dart';
import 'server/continue_widget.dart';
import 'server/live_sync.dart';
import 'server/server_client.dart';
import 'server/server_page.dart';
import 'server/sync_service.dart';
import 'server/sync_foreground_service.dart';
import 'settings/app_settings.dart';
import 'settings/appearance.dart';
import 'settings/font_licences.dart';
import 'settings/book_face.dart';
import 'settings/preferences_page.dart';
import 'settings/wallpaper.dart';
import 'reader/annotations/highlights_page.dart';
import 'shelf/shelf_target_sheet.dart';
import 'shelf/book_list_view.dart';
import 'shelf/command_palette.dart';
import 'shelf/content_search.dart';
import 'shelf/library_bar.dart';
import 'shelf/library_header.dart';
import 'shelf/shelf_grouping.dart';
import 'shelf/shelf_view.dart';
import 'shortcuts.dart';
import 'snack_bars.dart';
import 'widgets/adaptive.dart';
import 'widgets/page_bar.dart';
import 'audio/now_playing_bar.dart';
import 'audio/playback_host.dart';
import 'audio/player_page.dart';
import 'up_next/up_next_actions.dart';
import 'up_next/up_next_page.dart';
import 'wishlist/wishlist_page.dart';
import 'data/shelf_service.dart';
import 'data/smart_rules.dart';
import 'notifications/notifications_button.dart';
import 'shelf/new_shelf_dialog.dart';
import 'shelf/smart_shelf_editor.dart';
import 'l10n/smart_shelf_labels.dart' show smartShelfIcon;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerFontLicences();
  // Remember the last few errors for "Copy diagnostics" (in memory only).
  ErrorLog.instance.install();
  // Edge to edge with the system bars showing, everywhere but the reader:
  // immersive mode on the shelf made Android 16 show its "Viewing full screen"
  // hint on every first launch. The Material scaffolding (AppBar,
  // NavigationBar, FAB, bottom sheets) insets itself for the bars; custom
  // bottom bars use SafeArea. The reader hides the bars while a book is open
  // (reader/reader_system_ui.dart).
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  // A phone's image budget. Flutter's default is 100 MB of *decoded* images,
  // which a shelf of covers reaches easily — a library of 88 books was
  // measured holding 300 MB of graphics memory and a 900 MB resident set on
  // Android before anything else asked for memory. The reader then wants
  // page bitmaps from PDFium on top of that, and a phone that cannot allocate
  // them renders nothing rather than complaining.
  //
  // Desktops keep the default: there the covers are the point of the window
  // and the memory is there.
  if (Platform.isAndroid || Platform.isIOS) {
    PaintingBinding.instance.imageCache.maximumSizeBytes = 48 << 20; // 48 MB
    PaintingBinding.instance.imageCache.maximumSize = 200;
  }
  final repository = await LibraryRepository.open(VellumDatabase());
  final profile = await UserProfileStore.load(dataDir: repository.dataDir);
  final settings = await AppSettingsStore.load();
  final connection = await ServerConnection.load();
  // The background-sync schedule (plan 5 #40). Re-applied on every launch so a
  // changed interval takes effect without leaving the old registration behind;
  // a no-op off Android and when the setting is off.
  unawaited(applySchedule(policyFrom(
    settings,
    hasServer: connection.isConnected,
  )));

  // Unattended backup (plan 5 #13). Deliberately *not* awaited: a backup of a
  // large library takes a while, and blocking the first frame on it would make
  // the app look broken once a day. It also never throws — see `runIfDue`.
  unawaited(BackupScheduler(repository: repository, settings: settings)
      .runIfDue());
  // Expire the trash (plan 5 #52). Not awaited, for the same reason as the
  // backup above: the books involved are already invisible, so nothing on the
  // first frame depends on the sweep having run. It swallows its own errors —
  // a file the OS won't release just waits for the next launch.
  unawaited(repository.trash.sweep());
  // Close the sittings a killed app left open, so they are counted and pushed.
  // Awaited, unlike the sweeps around it: it is a single small query, and it
  // must finish before any recorder opens a sitting of its own, which it would
  // otherwise close. Errors are swallowed; the next launch tries again.
  try {
    await SessionRecorder.closeAbandoned(repository.db);
  } catch (_) {}
  // Index a few books' text, if the user asked for local content search.
  // Not awaited, and bounded per launch rather than draining the queue: the
  // first pass over a large library is minutes of extraction, and the shelf
  // must not wait on it. A killed app resumes from the same queue next time.
  if (settings.indexBookText && textIndexSupportedHere) {
    unawaited(() async {
      final index = LocalTextIndex(repository.db, dataDir: repository.dataDir);
      if (!settings.epubTextRefreshed) {
        await index.reindexEpubs();
        await settings.setEpubTextRefreshed();
      }
      await index.enqueueMissing();
      await index.processPending(limit: 8);
    }()
        .catchError((_) {}));
  }
  // Not awaited: it reads a little of each EPUB whose language isn't known yet,
  // off this thread, and the shelf fills in as they are found.
  unawaited(
      repository.files.fillLanguagesFromEpubs().catchError((Object _) {}));
  runApp(VellumApp(
    repository: repository,
    profile: profile,
    settings: settings,
    connection: connection,
  ));
  // Warm the PDF engine up now, so the first book opened in a session does not
  // pay for it (a cache-directory lookup and the platform's PDFium set-up take
  // real time, and the reader's viewer waits on them before it starts loading).
  // Not awaited and never allowed to throw: if this fails, the viewer runs the
  // same initialisation itself and reports its own error. Every platform the
  // app builds for uses pdfrx, as `pdf_cover.dart` already assumes.
  unawaited(pdfrxFlutterInitialize().catchError((_) {}));
}

class VellumApp extends StatelessWidget {
  VellumApp({
    super.key,
    required this.repository,
    required this.profile,
    required this.settings,
    required this.connection,
  });

  final LibraryRepository repository;
  final UserProfileStore profile;
  final AppSettingsStore settings;
  final ServerConnection connection;

  /// Back/forward for the mouse's side buttons. Owned here because it is both a
  /// navigator observer and something the shell reports its tab changes to.
  final NavigationHistory _history = NavigationHistory();

  @override
  Widget build(BuildContext context) {
    // The whole app is rebuilt on an appearance change, which is the point:
    // seed, mode and material are meant to move everything at once, not just
    // the screen you happen to be on (plan 5 #39). DynamicColorBuilder hands
    // back nulls off Android, so the seed path is what runs everywhere else.
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => DynamicColorBuilder(
        builder: (lightDynamic, darkDynamic) {
          final themes = vellumThemes(
            seed: settings.seedColor,
            look: settings.look,
            title: settings.titleFace,
            dynamicLight: lightDynamic,
            dynamicDark: darkDynamic,
            useDynamic: settings.useDynamicColor,
          );
          return MaterialApp(
            title: 'Vellum', // i18n-ignore: a proper noun, never translated
            // Every language with a file in lib/l10n/. `locale` is the one
            // picked in Preferences; null follows the system, falling back to
            // English for a language Vellum has no file for.
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: settings.appLocale,
            theme: themes.light,
            darkTheme: themes.dark,
            themeMode: settings.themeMode,
            navigatorObservers: [_history],
            // Inside the app, so `Navigator.of` here is the one being driven,
            // and above every route, so the buttons work on any screen.
            //
            // The bridge is for two dependencies that still build with the
            // SDK's old package:flutter/material.dart, whose `Theme.of` cannot
            // see this app's (material_ui) theme: the EPUB reader's link colour
            // and loading spinners (flutter_widget_from_html_core 0.17) and the
            // barcode scanner's buttons (flutter_zxing 2.x). It copies the
            // theme and localizations across so they look as they did before
            // Flutter 3.50. It is itself deprecated, as a stopgap: remove it
            // (and the ignore) once both packages are on material_ui.
            // ignore: deprecated_member_use
            builder: (context, child) => MaterialUiCompatibilityBridge(
              child: MouseNavigation(
                history: _history,
                child: child ?? const SizedBox.shrink(),
              ),
            ),
            home: LibraryPage(
              repository: repository,
              profile: profile,
              settings: settings,
              connection: connection,
              history: _history,
            ),
          );
        },
      ),
    );
  }
}

class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.repository,
    required this.profile,
    required this.settings,
    required this.connection,
    this.history,
    this.libraryStreamForTesting,
  });

  final LibraryRepository repository;
  final UserProfileStore profile;
  final AppSettingsStore settings;
  final ServerConnection connection;

  /// Told about tab changes so the mouse's back button can undo one. Optional
  /// so tests can pump the shell without one.
  final NavigationHistory? history;

  /// Replaces the shelf's library stream, so a test can control when its first
  /// answer arrives.
  @visibleForTesting
  final Stream<LibraryView>? libraryStreamForTesting;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  String _query = '';

  /// Whether the search is looking inside book contents (plan 5 #32) rather
  /// than at titles and authors. Only reachable when the server advertises
  /// `content_search`; reset whenever the query is cleared, so a disconnect
  /// can't strand the shelf on a tab that can't answer.
  bool _searchInsideBooks = false;
  // The active genre facet, or null for "all genres". Kept separate from the
  // text query so a genre filter and a text search can be on at once, and so it
  // can be shown/cleared as a chip rather than hidden in the search box.
  String? _genreFilter;
  // The language facet, as a code, or null for any.
  String? _languageFilter;
  // The reading-status facet (plan 5 #18), or null for "any status".
  ReadingStatus? _statusFilter;
  // The Audiobooks facet (v1.5.2): only books with an audio part. A chip in the
  // shelf row, off for every launch like the other facets.
  bool _audioOnly = false;
  /// The smart shelf that was taken out of its own order with the sort menu, for
  /// this session. Opening another shelf forgets it.
  String? _otherOrderOn;

  /// The shelf the bar shows, for the palette.
  Shelf? _activeShelf;
  late final Stream<bool> _hasAudio = repository.queries.watchHasAudio();

  // What the bar's menus list. Kept here, not made in build, so that typing in
  // the search field doesn't start them again.
  late final Stream<List<Shelf>> _shelves = repository.watchShelves();
  late final Stream<List<Book>> _allBooks = repository.watchAllBooks();
  late final Stream<Map<String, List<String>>> _genresByBook =
      repository.watchGenresByBook();
  late final Stream<List<String>> _upNextIds = repository.upNext.watchIds();
  int _tab = 0; // 0 = digital shelf, 1 = physical libraries

  /// Book ids ticked in selection mode (next features #4). Empty means the mode
  /// is off — there is no separate flag, because a selection of nothing has
  /// nothing to act on and a bar counting to zero is just in the way.
  final Set<String> _selection = {};
  // The continue-reading / recently-added strip (plan 5 #25), hidden for this
  // session only: its value is reappearing when you come back mid-book, not
  // being a preference to manage.
  bool _headerDismissed = false;
  Timer? _searchDebounce;
  final _searchController = TextEditingController();

  /// Focus for the search box, so Ctrl+F can put the cursor in it (plan 5 #26).
  final _searchFocus = FocusNode();

  /// What holds the focus when nothing on the page does. The shortcuts only
  /// hear keys from a focused node below them.
  final _shellFocus = FocusNode(debugLabel: 'library');

  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// Whether a phone's search field is showing in place of the filters.
  bool _searchOpen = false;

  // One sync service for the whole app (launch auto-sync + the server page),
  // so its re-entrancy guard spans every way a sync can start.
  late final SyncService _sync =
      SyncService(widget.repository, profile: widget.profile);

  // Debounced background push of dirty books while connected, so a long editing
  // session keeps the server/console fresh without waiting for the next launch.
  late final AutoPusher _autoPusher = AutoPusher(
    repository: widget.repository,
    sync: _sync,
    client: () => widget.connection.client,
    enabled: () => widget.settings.autoPush,
    scope: () => widget.settings.syncScope,
  );

  /// Live change hints from the server (plan 5 #8). Only ever *triggers* the
  /// existing delta pull, so there is no second conflict model — and it stays
  /// silent when the server is old, unreachable, or simply not there.
  late final LiveSyncTrigger _live = LiveSyncTrigger(
    client: () => widget.connection.client,
    isConnected: () =>
        widget.connection.isConnected &&
        (widget.connection.capabilities?.hasFeature('live_events') ?? false),
    onHint: _pullFromHint,
  );

  /// Books opened or shared into Vellum from another app (plan 5 #20).
  late final IncomingShare _incoming = IncomingShare();
  StreamSubscription<List<String>>? _incomingSub;
  StreamSubscription<void>? _continueWidgetSub;
  StreamSubscription<ShortcutRequest>? _shortcutSub;

  /// Due-date notifications for lent books (roadmap v1.4.2).
  late final LocalReminderNotifier _reminderNotifier = LocalReminderNotifier();
  late final LoanReminderService _loanReminders = LoanReminderService(
    loans: widget.repository.watchAllLoans(),
    settings: widget.settings,
    notifier: _reminderNotifier,
  );
  StreamSubscription<String>? _reminderTapSub;
  StreamSubscription<List<Book>>? _selectionSub;

  LibraryRepository get repository => widget.repository;

  /// Switches section, remembering where we were so the mouse's back button can
  /// undo it. Every tab change goes through here — one that didn't would leave
  /// a hole in the history that back silently skips over.
  void _goToTab(int tab) {
    if (tab == _tab) return;
    widget.history?.recordSection(_tab);
    setState(() => _tab = tab);
  }

  @override
  void initState() {
    super.initState();
    // `PopScope.canPop` reads `_searchFocus.hasFocus`, and a focus change is
    // not a rebuild — without this the flag is whatever it was when the frame
    // was built, and Back would leave the page anyway.
    _searchFocus.addListener(_onSearchFocusChanged);
    FocusManager.instance.addListener(_keepFocusInside);
    final history = widget.history;
    if (history != null) {
      history.applySection = (section) => setState(() => _tab = section);
      history.currentSection = () => _tab;
    }
    _selectionSub = _allBooks.listen(_forgetGoneSelection);
    _autoSync();
    _autoPusher.start();
    _live.start();
    _offerWatchedFolder();
    _listenForSharedBooks();
    _startLoanReminders();
    _showFirstRun();
    // Catch up covers that predate dominant-colour extraction (no-op once done).
    widget.repository.backfillCoverColors();
    // Keep the home-screen widget (plan 5 #40) in step — a no-op off Android,
    // and silent everywhere. Pushed once the database answers at launch, and
    // again whenever what it would show changes (reading, a sync, a status).
    _continueWidgetSub = watchContinueWidget(widget.repository);
  }

  /// Records that a sync happened, so the background schedule's "is it due?"
  /// has something to measure from — including when the user synced by hand.
  Future<void> _noteBackgroundSyncRan() async {
    final policy = policyFrom(
      widget.settings,
      hasServer: widget.connection.isConnected,
    );
    if (policy.interval == BackgroundSyncInterval.off) return;
    await widget.settings.setLastBackgroundSyncAt(DateTime.now());
  }

  /// A delta pull provoked by a live hint (plan 5 #8).
  ///
  /// Quiet on purpose — no snackbar. The user didn't ask for this sync, and a
  /// toast every time someone edits a book in the console would be noise; the
  /// shelf's streams update on their own once the rows land.
  Future<void> _pullFromHint() async {
    final client = widget.connection.client;
    if (client == null || _sync.isRunning) return;
    try {
      await _sync.pull(
        client,
        cursor: widget.connection.syncCursor,
        onCursor: widget.connection.setSyncCursor,
        scope: widget.settings.syncScope,
      );
    } catch (_) {
      // Offline or racing another sync — the next launch or manual sync covers
      // it, exactly as before this feature existed.
    }
  }

  /// Best-effort sync on launch when a server is connected. Quiet by design:
  /// the app is local-first, so an unreachable server is normal — only a
  /// result worth knowing about (changes or issues) surfaces a snackbar.
  Future<void> _autoSync() async {
    final conn = widget.connection;
    final client = conn.client;
    if (client == null) return;
    // Background sync (plan 5 #40) shares this path rather than duplicating it:
    // "sync when the app comes up and enough time has passed" is the same work
    // as the launch sync, and a second implementation would be a second set of
    // cursor bugs. WorkManager only decides *when*; the policy decides whether.
    unawaited(_noteBackgroundSyncRan());
    // The status bar carries this one too, not only the Sync button's.
    //
    // A launch sync is quiet on screen by design — it starts before anything is
    // on screen to be quiet *on*. That silence is what made the Sync button
    // look broken: pressing it during a launch sync answered "a sync is already
    // in progress" for a sync nobody had seen. The notification is the honest
    // signal that Vellum is using the network, whoever started it, and the
    // foreground service keeps the request alive if the app is backgrounded
    // mid-sync. Both are no-ops off Android.
    await SyncForegroundService.start();
    final tray = SyncNotificationTray();
    await tray.start();
    try {
      final report = await _sync.sync(
        client,
        cursor: conn.syncCursor,
        onCursor: conn.setSyncCursor,
        scope: widget.settings.syncScope,
        onProgress: (done, total, phase) =>
            unawaited(tray.update(done, total, phase)),
      );
      // Reading position rides its own pass, after the sync guard is free and
      // only when the user opted in (plan 5 #5). Its own try/catch: a failure
      // here must not make a successful library sync look failed.
      await _syncReadingPosition(client);
      unawaited(updateContinueWidget(repository));
      if (!mounted) return;
      final changed = report.pulled +
          report.pushed +
          report.deletedLocally +
          report.deletedRemotely;
      if (changed == 0 && !report.hasIssues) return;
      final l10n = L10n.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            // ICU both ways (plan 5 #38): gluing a hand-built plural onto a
            // localized sentence with a ternary is the same bug in a better
            // disguise, and it is the exact pattern this item exists to remove.
            report.hasIssues
                ? l10n.syncResultWithIssues(
                    report.pulled,
                    report.pushed,
                    l10n.syncIssues(report.issues.length),
                  )
                : l10n.syncResult(report.pulled, report.pushed),
          ),
        ),
      );
    } on ServerException catch (e) {
      // A dead session drops the token so the server page shows sign-in.
      if (e.isUnauthorized) await conn.clearExpiredSession();
    } catch (_) {
      // Offline or unreachable — stay quiet, the local library works as is.
    } finally {
      // Paired like a lock: a notification left ongoing, or a service left
      // running, is a phone that says it is syncing forever.
      // After the awaits above `context` is usable, unlike in initState where
      // this was started; a disposed page has no locale, so it asks for the
      // app's language the way the notifications do rather than hanging.
      await tray.finish(
        (mounted ? L10n.of(context) : platformL10n())
            .syncFinished,
      );
      await SyncForegroundService.stop();
    }
  }

  /// Publishes this device's reading position and caches the other devices'
  /// (plan 5 #5). No-op unless the user turned the option on; silent on failure
  /// like the rest of the launch sync, since nothing local depends on it.
  Future<void> _syncReadingPosition(VellumServerClient client) async {
    if (!widget.settings.syncReadingPosition) return;
    final conn = widget.connection;
    try {
      await _sync.syncReadingProgress(
        client,
        deviceId: widget.settings.deviceId,
        deviceLabel: widget.settings.deviceLabel,
        cursor: conn.readingCursor,
        onCursor: conn.setReadingCursor,
      );
    } catch (_) {
      // Offline, or a server without the endpoint — the position simply stays
      // local until next time.
    }
  }

  /// Offers to import from the watched folder if it holds books this library
  /// doesn't (plan 5 #15).
  ///
  /// Launch-only and *offered*, never automatic: a folder can hold files the
  /// user deliberately didn't import, and silently adding books to someone's
  /// library because a download finished would be the wrong kind of helpful. The
  /// scan itself is the wizard's normal dry run, so the count here is a cheap
  /// hash-free pre-check — anything else waits for the user to say yes.
  Future<void> _offerWatchedFolder() async {
    final folder = widget.settings.watchedImportFolder;
    if (folder == null) return;
    final directory = Directory(folder);
    if (!await directory.exists()) return; // unplugged drive, moved folder
    final service = FolderImportService(repository);
    final List<File> found;
    try {
      found = await service.findImportableFiles(directory);
    } catch (_) {
      return; // unreadable folder — not worth a message
    }
    if (found.isEmpty || !mounted) return;
    // Cheap pre-check so a folder whose books are all imported doesn't nag on
    // every launch. Compared by *guessed title*, not by path: a stored file is
    // named after its uuid, so the original file name is no longer on disk to
    // compare with. Being approximate is fine in this direction — the worst case
    // is one extra prompt, and the dry run that follows compares by hash.
    final known = {
      for (final book in await repository.db.select(repository.db.books).get())
        normalizeForMatch(book.title),
    };
    final unseen = found.where((f) {
      final guess = parseFilename(filenameStem(f.path)).title;
      return guess == null || !known.contains(normalizeForMatch(guess));
    }).length;
    if (unseen == 0 || !mounted) return;

    final l10n = L10n.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      appSnackBar(
        duration: const Duration(seconds: 8),
        // ICU, not `'$n file${n == 1 ? '' : 's'}'` — the hand-built plural this
        // item exists to remove (plan 5 #38). No other language survives it.
        content: Text(l10n.newFilesInWatchedFolder(unseen)),
        action: SnackBarAction(
          label: l10n.review,
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => FolderImportPage(
                repository: repository,
                settings: widget.settings,
                initialFolder: folder,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Handles books arriving from another app's "open with" / share sheet.
  ///
  /// Both arrival shapes are handled here, because they are equally normal: the
  /// share may *be* what launched the app (the paths are waiting), or it may
  /// arrive while Vellum is already open (the stream). One file goes to the
  /// add-book form pre-filled, several to the import plan (#15) — the same
  /// review either way, since the alternative is silently adding books someone
  /// only meant to look at.
  void _listenForSharedBooks() {
    _incomingSub = _incoming.files.listen(_openSharedFiles);
    _incoming.takeInitialFiles().then((paths) {
      if (paths.isNotEmpty) _openSharedFiles(paths);
    });
    // Launcher shortcuts (plan 5 #40), on the same channel: both answer "what
    // did the user tap to get here?".
    _shortcutSub = _incoming.shortcuts.listen(_runShortcut);
    _incoming.takeInitialShortcut().then((shortcut) {
      if (shortcut != null) _runShortcut(shortcut);
    });
  }

  /// Schedules loan reminders (a no-op off Android) and makes a tap on one
  /// open the loans list, whether the app was running or started by the tap.
  void _startLoanReminders() {
    _loanReminders.start();
    if (!_reminderNotifier.supported) return;
    _reminderTapSub = LoanReminderTaps.stream.listen((_) => _openLoans());
    _reminderNotifier.launchedByReminder().then((launched) {
      if (launched) _openLoans();
    }).catchError((Object _) {});
  }

  void _openLoans() {
    if (!mounted) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => LoansPage(
        repository: repository,
        connection: widget.connection,
      ),
    ));
  }

  /// A launcher shortcut lands on the same destination the in-app action does,
  /// rather than a parallel entry point with its own state to get wrong.
  void _runShortcut(ShortcutRequest request) {
    if (!mounted) return;
    switch (request.shortcut) {
      case LauncherShortcut.scan:
        _openScan(context);
      case LauncherShortcut.add:
        _openAddBook(context);
      case LauncherShortcut.continueReading:
        // Whatever the shelf's own "continue reading" strip would open. Nothing
        // to continue is not an error — it opens the shelf, which is where you
        // would have started anyway.
        _openMostRecentlyRead();
      case LauncherShortcut.openBook:
        _openBookById(request.bookId, player: false);
      case LauncherShortcut.openPlayer:
        _openBookById(request.bookId, player: true);
    }
  }

  /// A home-widget row: the book it showed, or its player. A book that has
  /// since been deleted opens nothing (the shelf is where you land).
  Future<void> _openBookById(String? id, {required bool player}) async {
    if (id == null) return;
    final book = await repository.watchBook(id).first;
    if (!mounted || book == null) return;
    if (player) {
      _openPlayer(book);
    } else {
      _openBook(book);
    }
  }

  Future<void> _openMostRecentlyRead() async {
    final view = await repository.queries
        .watchLibrary(shelfId: null, query: '', sort: widget.settings.shelfSort)
        .first;
    final continuing = LibraryHighlights.from(view).continueReading;
    if (!mounted || continuing.isEmpty) return;
    _openBook(continuing.first);
  }

  Future<void> _openSharedFiles(List<String> paths) async {
    if (!mounted || paths.isEmpty) return;
    final navigator = Navigator.of(context);
    // A single audio file still goes through the import review: it becomes an
    // audiobook, which the add-book form has no notion of.
    if (paths.length == 1 && !isAudioFormat(extensionOf(paths.single))) {
      final added = await navigator.push<String>(MaterialPageRoute(
        builder: (_) => AddBookPage(
          repository: repository,
          settings: widget.settings,
          initialFilePath: paths.single,
        ),
      ));
      if (added != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).bookAdded(added))),
        );
      }
      return;
    }
    await navigator.push(MaterialPageRoute(
      builder: (_) => FolderImportPage(
        repository: repository,
        settings: widget.settings,
        initialFiles: paths,
      ),
    ));
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _searchFocus.removeListener(_onSearchFocusChanged);
    _searchFocus.dispose();
    FocusManager.instance.removeListener(_keepFocusInside);
    _shellFocus.dispose();
    _autoPusher.dispose();
    _live.dispose();
    _continueWidgetSub?.cancel();
    _incomingSub?.cancel();
    _shortcutSub?.cancel();
    _reminderTapSub?.cancel();
    _selectionSub?.cancel();
    _loanReminders.dispose();
    _incoming.dispose();
    super.dispose();
  }

  // Re-packing the shelf rows on every keystroke is expensive; wait for a
  // short pause in typing before filtering.
  void _onQueryChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 150), () {
      if (mounted) {
        setState(() {
          _query = value;
          // Clearing the box leaves the content tab behind, so the shelf is
          // never stranded on a tab with nothing to show.
          if (value.trim().isEmpty) _searchInsideBooks = false;
        });
      }
    });
  }

  /// Empties the box, and drops a search still waiting for a pause in typing:
  /// it would filter the shelf a moment later, with nothing in the box.
  void _emptySearchBox() {
    _searchDebounce?.cancel();
    _searchController.clear();
  }

  /// The shelf a newly added book should join: whichever chip is selected, or
  /// null on "All" — and on a smart shelf, which picks its own books. The name
  /// comes back too, because a book quietly joining a shelf is invisible unless
  /// the confirmation says which one.
  Future<Shelf?> _openShelf() async {
    final shelf = await _shelfOnScreen();
    return shelf == null || shelf.isSmart ? null : shelf;
  }

  /// The shelf being looked at, of either kind. Null on "All".
  Future<Shelf?> _shelfOnScreen() async {
    final id = widget.settings.selectedShelfId;
    if (id == null) return null;
    final shelves = await repository.watchShelves().first;
    return shelves.where((s) => s.id == id).firstOrNull;
  }

  /// What the main screen shows of [shelf], with the filters in use.
  Stream<LibraryView> _watchView(Shelf? shelf) {
    final rules = shelf?.smartRules;
    return repository.queries.watchLibrary(
      shelfId: shelf?.id,
      rules: rules,
      order: _otherOrderOn == shelf?.id ? null : rules?.sort,
      query: _query,
      genre: _genreFilter,
      language: _languageFilter,
      status: _statusFilter?.name,
      audioOnly: _audioOnly,
      sort: widget.settings.shelfSort,
    );
  }

  Future<void> _openAddBook(BuildContext context) async {
    final shelf = await _openShelf();
    if (!context.mounted) return;
    final addedTitle = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => AddBookPage(
          repository: repository,
          settings: widget.settings,
          shelfId: shelf?.id,
        ),
      ),
    );
    if (addedTitle != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(shelf == null
              ? L10n.of(context).bookAdded(addedTitle)
              : L10n.of(context).bookAddedToShelf(addedTitle, shelf.name)),
        ),
      );
    }
  }

  Future<void> _openScan(BuildContext context) async {
    final shelf = await _openShelf();
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ScanPage(
          repository: repository,
          settings: widget.settings,
          shelfId: shelf?.id,
        ),
      ),
    );
  }

  /// The first-run introduction (plan 5 #41), on the first launch only. It
  /// reports a choice rather than navigating itself, so the routes all stay here
  /// where the rest of the shelf's navigation lives.
  Future<void> _showFirstRun() async {
    // After the frame, so the sheet has a Scaffold to sit in.
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    // A library that already has books is not a first run (a restore, a sync
    // that landed before the first frame, an upgrade from before the flag).
    if (!widget.settings.hasSeenFirstRun && await repository.hasAnyBook()) {
      await widget.settings.setHasSeenFirstRun(true);
    }
    if (!mounted) return;
    final action = await FirstRunSheet.maybeShow(context, widget.settings);
    if (action == null || !mounted) return;
    switch (action) {
      case FirstRunAction.importFolder:
        await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => FolderImportPage(
            repository: repository,
            settings: widget.settings,
          ),
        ));
      case FirstRunAction.scan:
        if (mounted) await _openScan(context);
      case FirstRunAction.addOne:
        if (mounted) await _openAddBook(context);
      case FirstRunAction.trySamples:
        await _addSamples();
      case FirstRunAction.connectServer:
        if (!mounted) return;
        await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ServerPage(
            connection: widget.connection,
            repository: repository,
            sync: _sync,
            settings: widget.settings,
          ),
        ));
      case FirstRunAction.createRoom:
        if (!mounted) return;
        _goToTab(1);
        await promptCreateLibrary(context, repository, widget.settings);
    }
  }

  /// Adds the bundled sample books and says where they went. Safe to repeat:
  /// the import path skips what is already there.
  Future<void> _addSamples() =>
      addSamplesWithFeedback(
        ScaffoldMessenger.of(context),
        L10n.of(context),
        SampleLibrary(repository),
      );

  /// Opens a book's detail page — the same destination a spine tap reaches, so
  /// the header strip and the shelf can't drift apart.
  /// The player for [book], which resumes at the saved position.
  void _openPlayer(Book book) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayerPage(bookId: book.id, repository: repository),
    ));
  }

  void _openUpNext() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => UpNextPage(repository: repository, onOpen: _openBook),
    ));
  }

  void _openBook(Book book) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => BookDetailPage(
        book: book,
        repository: repository,
        settings: widget.settings,
        connection: widget.connection,
        onGenreTap: _applyGenreFilter,
      ),
    ));
  }

  /// Applies the genre facet from a tapped genre chip on a book's detail page.
  /// Whether this server can search inside book contents (plan 5 #32). Reads
  /// the capability handshake rather than probing: a tab that 400s on every
  /// keystroke is worse than no tab.
  bool get _contentSearchAvailable =>
      _localTextIndex != null ||
      (widget.connection.isConnected &&
          (widget.connection.capabilities?.hasFeature('content_search') ??
              false));

  /// The on-device content index, or null when it can't or shouldn't be used —
  /// off Android, and off unless the setting is on. Built per read rather than
  /// held: it is a thin wrapper over the database with no state of its own
  /// beyond the extraction guard, so a stale one cannot linger after the
  /// setting is switched off.
  LocalTextIndex? get _localTextIndex =>
      widget.settings.indexBookText && textIndexSupportedHere
          ? LocalTextIndex(repository.db, dataDir: repository.dataDir)
          : null;

  /// Sets the dedicated filter (shown as a removable chip near the search)
  /// rather than the search box, so any text search you had stays put.
  void _applyGenreFilter(String genre) {
    setState(() => _genreFilter = genre);
  }

  // ---- Keyboard shortcuts and the command palette (plan 5 #26) ------------

  /// Everything the shelf can do, in one list: the key bindings, the palette,
  /// and the tooltips all read from here, so an action can't be reachable one
  /// way and invisible the others.
  /// Everything the shelf can do, localized (plan 5 #38): the palette searches
  /// these by name, so they have to be in the reader's language or the search
  /// box is useless to them.
  /// [saveFilters] makes a shelf of the filters in use, if there are any.
  List<LibraryCommand> _commands({VoidCallback? saveFilters}) {
    final l10n = L10n.of(context);
    return [
        LibraryCommand(
          id: 'search',
          label: l10n.cmdSearch,
          icon: Icons.search,
          key: LogicalKeyboardKey.keyF,
          run: () {
            _goToTab(0);
            _openSearch();
            _searchController.selection = TextSelection(
              baseOffset: 0,
              extentOffset: _searchController.text.length,
            );
          },
        ),
        LibraryCommand(
          id: 'add',
          label: l10n.addABook,
          icon: Icons.add,
          key: LogicalKeyboardKey.keyN,
          run: () => _openAddBook(context),
        ),
        LibraryCommand(
          id: 'import',
          label: l10n.cmdImportFolder,
          icon: Icons.folder_open,
          key: LogicalKeyboardKey.keyI,
          run: () async {
            final shelf = await _openShelf();
            if (!mounted) return;
            await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => FolderImportPage(
                repository: repository,
                settings: widget.settings,
                shelfId: shelf?.id,
                shelfName: shelf?.name,
              ),
            ));
          },
        ),
        if (saveFilters != null)
          LibraryCommand(
            id: 'save-filters',
            label: l10n.smartShelfSaveFilters,
            icon: smartShelfIcon,
            run: saveFilters,
          ),
        LibraryCommand(
          id: 'scan',
          label: l10n.scanBarcode,
          icon: Icons.barcode_reader,
          run: () => _openScan(context),
        ),
        LibraryCommand(
          id: 'wishlist',
          label: l10n.cmdWishlist,
          icon: Icons.bookmark_border,
          run: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => WishlistPage(
              repository: repository,
              settings: widget.settings,
              connection: widget.connection,
            ),
          )),
        ),
        LibraryCommand(
          id: 'up-next',
          label: l10n.upNextTitle,
          icon: Icons.low_priority,
          run: _openUpNext,
        ),
        LibraryCommand(
          id: 'highlights',
          label: l10n.highlightsTitle,
          icon: Icons.format_color_text,
          run: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => HighlightsPage(
              repository: repository,
              settings: widget.settings,
              connection: widget.connection,
            ),
          )),
        ),
        LibraryCommand(
          id: 'export-csv',
          label: l10n.exportMenu,
          icon: Icons.table_view_outlined,
          run: _exportCsv,
        ),
        LibraryCommand(
          id: 'wish-add',
          label: l10n.cmdAddWish,
          icon: Icons.bookmark_add_outlined,
          run: () => promptAddToWishlist(context, repository),
        ),
        LibraryCommand(
          id: 'face',
          label: l10n.cmdToggleFace,
          icon: Icons.flip_to_front,
          key: LogicalKeyboardKey.keyB,
          // Cycles rather than flips: there are three views now, and a
          // shortcut that could only reach two of them would leave the list
          // only settable from Preferences.
          run: () => widget.settings.setBookFace(
            BookFace.values[
                (widget.settings.bookFace.index + 1) % BookFace.values.length],
          ),
        ),
        LibraryCommand(
          id: 'sync',
          label: l10n.cmdSync,
          icon: Icons.cloud_sync_outlined,
          key: LogicalKeyboardKey.f5,
          run: _syncNow,
        ),
        LibraryCommand(
          id: 'preferences',
          label: l10n.cmdPreferences,
          icon: Icons.tune,
          key: LogicalKeyboardKey.comma,
          run: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => PreferencesPage(
              settings: widget.settings,
              repository: repository,
              connection: widget.connection,
              sync: _sync,
            ),
          )),
        ),
        LibraryCommand(
          id: 'physical',
          label: l10n.physicalLibraries,
          icon: Icons.grid_view_rounded,
          run: () => _goToTab(1),
        ),
        // Not in the palette: opening the palette from inside it is a no-op,
        // and Escape is a contextual key rather than a command anyone hunts
        // for by name.
        LibraryCommand(
          id: 'palette',
          label: l10n.cmdShowCommands,
          icon: Icons.keyboard_command_key,
          key: LogicalKeyboardKey.keyK,
          inPalette: false,
          run: _openCommandPalette,
        ),
        LibraryCommand(
          id: 'clear',
          label: l10n.clearSearchAndFilters,
          icon: Icons.filter_alt_off_outlined,
          key: LogicalKeyboardKey.escape,
          inPalette: false,
          run: _escape,
        ),
    ];
  }

  /// The contextual bar shown while books are ticked (next features #4).
  ///
  /// Replaces the bar rather than sitting beside it: the actions here all
  /// operate on the selection, and leaving the search visible would invite a
  /// filter change that silently alters what "the selection" means.
  Widget _selectionBar(BuildContext context) {
    final l10n = L10n.of(context);
    final compact = MediaQuery.sizeOf(context).width < 600;
    return PageBar(
      trailing: [
        BarAction(
          icon: Icons.table_view_outlined,
          label: l10n.exportSelectionAction,
          tooltip: l10n.exportMenu,
          compact: compact,
          onPressed: _exportCsv,
        ),
        BarAction(
          icon: Icons.playlist_add,
          label: l10n.putOnShelf,
          compact: compact,
          onPressed: _moveSelectionToShelf,
        ),
        // Offers to take them off only when there is nothing left to add.
        StreamBuilder<List<String>>(
          stream: _upNextIds,
          builder: (context, snapshot) {
            final all = (snapshot.data ?? const []).toSet()
                .containsAll(_selection);
            return BarAction(
              icon: all ? Icons.playlist_remove : Icons.low_priority,
              label: all ? l10n.upNextRemove : l10n.upNextAdd,
              compact: compact,
              onPressed: () => _changeUpNext(add: !all),
            );
          },
        ),
        BarAction(
          icon: Icons.delete_outline,
          label: l10n.moveToTrash,
          compact: compact,
          destructive: true,
          onPressed: _trashSelection,
        ),
      ],
      children: [
        BarAction(
          icon: Icons.close,
          label: MaterialLocalizations.of(context).cancelButtonLabel,
          compact: true,
          onPressed: () => setState(_selection.clear),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            l10n.selectionCount(_selection.length),
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
      ],
    );
  }

  /// The books currently ticked, in shelf order.
  Future<List<Book>> _selectedBooks() async {
    final all = await repository.watchAllBooks().first;
    return [
      for (final b in all)
        if (_selection.contains(b.id)) b,
    ];
  }

  /// Offers the ticked books, or what the shelf is showing, beside the whole
  /// library.
  Future<void> _exportCsv() async {
    Set<String>? selected, shown;
    final shelf = await _shelfOnScreen();
    if (_selection.isNotEmpty) {
      selected = {..._selection};
    } else if (_tab == 0 &&
        (shelf != null ||
            _query.trim().isNotEmpty ||
            _genreFilter != null ||
            _languageFilter != null ||
            _statusFilter != null ||
            _audioOnly)) {
      final view = await _watchView(shelf).first;
      shown = {for (final e in view.entries) e.book.id};
    }
    if (!mounted) return;
    await exportCsv(
      context,
      repository,
      scope: CsvExportScope(selected: selected, shown: shown),
    );
  }

  Future<void> _trashSelection() async {
    final ids = _selection.toList();
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    for (final id in ids) {
      await repository.trashBook(id);
    }
    if (!mounted) return;
    setState(_selection.clear);
    messenger.showSnackBar(appSnackBar(
      content: Text(l10n.trashedBooks(ids.length)),
      action: SnackBarAction(
        label: l10n.undo,
        onPressed: () async {
          for (final id in ids) {
            await repository.trash.restore(id);
          }
        },
      ),
    ));
  }

  /// Adds the selection to "Up next" in the order the books were ticked, which
  /// is the closest thing to an order they have; or takes it off.
  Future<void> _changeUpNext({required bool add}) async {
    final ids = _selection.toList();
    setState(_selection.clear);
    if (add) {
      await addToUpNext(context, repository, ids);
    } else {
      await removeFromUpNext(context, repository, ids);
    }
  }

  /// Puts the selection on a shelf. The sheet asks *which* shelf and *what to
  /// do* — Move or Add — rather than guessing: "move" is only well defined when
  /// you are looking at a shelf, and from the whole library there is nothing to
  /// leave. Decided in next features #4.
  Future<void> _moveSelectionToShelf() async {
    final l10n = L10n.of(context);
    final shelves =
        shelvesByHand(_shown(await repository.watchShelves().first));
    // A smart shelf can't be left by hand, any more than joined.
    final fromShelfId = shelves
        .where((s) => s.id == widget.settings.selectedShelfId)
        .firstOrNull
        ?.id;
    if (!mounted) return;
    if (shelves.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(appSnackBar(
        content: Text(l10n.noShelvesYet),
      ));
      return;
    }
    final books = await _selectedBooks();
    if (!mounted) return;

    final choice = await showModalBottomSheet<({Shelf shelf, bool move})>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => ShelfTargetSheet(
        shelves: shelves,
        count: books.length,
        // Move is only offered when there is a shelf to leave, and is the
        // default there because that is what was asked for.
        canMove: fromShelfId != null,
      ),
    );
    if (choice == null || !mounted) return;

    for (final book in books) {
      if (choice.move && fromShelfId != null && fromShelfId != choice.shelf.id) {
        await repository.removeFromShelf(book.id, fromShelfId);
      }
      await repository.addToShelf(book.id, choice.shelf.id);
    }
    if (!mounted) return;
    setState(_selection.clear);
    ScaffoldMessenger.of(context).showSnackBar(appSnackBar(
      content: Text(choice.move
          ? l10n.movedToShelf(books.length, choice.shelf.name)
          : l10n.addedToShelf(books.length, choice.shelf.name)),
    ));
  }

  /// Escape and the system Back gesture: leave selection mode first, and only
  /// clear the search once nothing is ticked. Otherwise one key does two
  /// unrelated things at once and you lose a selection you were building.
  void _escape() {
    if (_selection.isNotEmpty) {
      setState(_selection.clear);
      return;
    }
    _clearSearchAndFilters();
  }

  /// Unticks the books that have left the library meanwhile, as a sync can
  /// make them. They would still be counted, and nothing on the shelf would
  /// show which they were.
  void _forgetGoneSelection(List<Book> books) {
    if (!mounted || _selection.isEmpty) return;
    final here = {for (final b in books) b.id};
    if (_selection.every(here.contains)) return;
    setState(() => _selection.retainAll(here));
  }

  void _toggleSelected(Book book) => setState(() {
        if (!_selection.remove(book.id)) _selection.add(book.id);
      });

  void _clearSearchAndFilters() {
    _emptySearchBox();
    _searchFocus.unfocus();
    setState(() {
      _searchOpen = false;
      _query = '';
      _genreFilter = null;
      _languageFilter = null;
      _statusFilter = null;
      _audioOnly = false;
      _searchInsideBooks = false;
    });
  }

  /// A sync the user asked for, so unlike the launch sync it reports what
  /// happened either way — including "no server connected", which is otherwise
  /// indistinguishable from a key that did nothing.
  Future<void> _syncNow() async {
    final messenger = ScaffoldMessenger.of(context);
    // Read before the first await: a BuildContext is not safe to touch after
    // one, and the lookup is a synchronous inherited-widget read.
    final l10n = L10n.of(context);
    final conn = widget.connection;
    final client = conn.client;
    if (client == null) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.noServerConnected)),
      );
      return;
    }
    try {
      final report = await _sync.sync(
        client,
        cursor: conn.syncCursor,
        onCursor: conn.setSyncCursor,
        scope: widget.settings.syncScope,
        bringBack: widget.settings.libraryCleared,
      );
      await widget.settings.setLibraryCleared(false);
      messenger.showSnackBar(SnackBar(
        content: Text(l10n.syncResult(report.pulled, report.pushed)),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.syncFailed('$e'))));
    }
  }

  void _openCommandPalette() {
    final rules = _filtersAsRules(_activeShelf);
    showDialog<void>(
      context: context,
      builder: (_) => CommandPalette(
        commands: _commands(
          saveFilters: rules == null ? null : () => _newSmartShelf(rules),
        ),
        books: repository.watchAllBooks(),
        onOpenBook: _openBook,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // CallbackShortcuts rather than a Shortcuts/Actions pair: the commands are
    // already a list of callbacks, and an Intent+Action class per binding would
    // be ceremony around nothing.
    //
    // The Focus goes *inside*, not outside: a key event walks up from whatever
    // is focused, so CallbackShortcuts only sees it if it is an ancestor of the
    // focused node. That nesting is also why a focused search box doesn't
    // swallow these — it gets the event first and passes on the keys it has no
    // use for, which is all of Ctrl+F/N/I/K/B, F5 and Escape.
    return CallbackShortcuts(
      bindings: shortcutsFor(_commands()),
      child: Focus(
        focusNode: _shellFocus,
        autofocus: true,
        // Android's Back unwinds what is on top of the shelf before leaving
        // it: a selection first, then the keyboard. Both are the only way out
        // on a phone, where there is no Escape key.
        //
        // The keyboard rung is the one that bites: searching the library fills
        // the screen with a keyboard you want gone to see more books, and Back
        // is what everyone reaches for. Without this it left the page instead
        // — losing the search along with it.
        child: PopScope(
          canPop: _selection.isEmpty && !_searchFocus.hasFocus,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (_selection.isNotEmpty) {
              setState(_selection.clear);
              return;
            }
            // Keeps the query — only the keyboard goes.
            _searchFocus.unfocus();
          },
          child: _scaffold(context),
        ),
      ),
    );
  }

  /// Leaving the search box (Escape, a click elsewhere, opening a book) hands
  /// the focus to the route's own scope. That is above [CallbackShortcuts], so
  /// every shortcut went dead until something was clicked. It goes to the page
  /// instead, never back to the box: that would raise a phone's keyboard.
  void _keepFocusInside() {
    if (!mounted) return;
    final scope = _shellFocus.enclosingScope;
    if (scope == null || !scope.hasPrimaryFocus) return;
    // Another page is opening over this one and is about to take the focus.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    _shellFocus.requestFocus();
  }

  /// Rebuilds so `PopScope` sees the current focus. Guarded on `mounted`
  /// because unfocusing during a pop can fire this after the state is gone.
  void _onSearchFocusChanged() {
    if (!mounted) return;
    setState(() {
      // An empty field that lost the cursor has nothing left to show.
      if (!_searchFocus.hasFocus && _searchController.text.isEmpty) {
        _searchOpen = false;
      }
    });
  }

  void _openSearch() {
    setState(() => _searchOpen = true);
    // On a phone the field only exists from the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _closeSearch() {
    _emptySearchBox();
    _searchFocus.unfocus();
    setState(() {
      _searchOpen = false;
      _query = '';
      _searchInsideBooks = false;
    });
  }

  /// A menu standing beside the shelf needs a window with room for both; a
  /// narrower one opens it over the shelf.
  bool _canDockMenu(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= wideFrom;

  bool _menuDocked(BuildContext context) =>
      _canDockMenu(context) && widget.settings.menuShown;

  /// The width left for the bar and the shelf.
  double _contentWidth(BuildContext context) =>
      MediaQuery.sizeOf(context).width -
      (_menuDocked(context) ? AppDrawer.dockedWidth : 0);

  void _showMenu() {
    if (_canDockMenu(context)) {
      widget.settings.setMenuShown(true);
    } else {
      _scaffoldKey.currentState?.openDrawer();
    }
  }

  AppDrawer _menu({required bool docked}) => AppDrawer(
        profile: widget.profile,
        settings: widget.settings,
        connection: widget.connection,
        repository: widget.repository,
        sync: _sync,
        onHide: docked ? () => widget.settings.setMenuShown(false) : null,
        onShelf: _tab == 0 ? null : () => _goToTab(0),
        onExport: _exportCsv,
      );

  /// The shell: one bar along the top, the shelf filling the rest, and the menu
  /// beside them if it is asked to stay.
  Widget _scaffold(BuildContext context) => ListenableBuilder(
        // The menu's setting, and whether anything is playing.
        listenable: Listenable.merge([widget.settings, PlaybackHost.instance]),
        builder: (context, _) {
          final media = MediaQuery.of(context);
          final docked = _menuDocked(context);
          return Scaffold(
            key: _scaffoldKey,
            drawer: _canDockMenu(context) ? null : _menu(docked: false),
            body: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (docked)
                  SizedBox(
                    width: AppDrawer.dockedWidth,
                    child: _menu(docked: true),
                  ),
                Expanded(
                  // Keyed so the shelf keeps its place when the menu comes
                  // and goes.
                  key: const ValueKey('content'),
                  // What is in here goes by the width it really has.
                  child: MediaQuery(
                    data: media
                        .copyWith(
                          size: Size(_contentWidth(context), media.size.height),
                        )
                        .removePadding(removeLeft: docked),
                    child: Builder(builder: _content),
                  ),
                ),
              ],
            ),
            // The now-playing strip (v1.5.1). Only there while something is
            // loaded: a Scaffold with a bottom bar, even an empty one, tells
            // the body it need not keep clear of the system's.
            bottomNavigationBar:
                PlaybackHost.instance.player == null ? null : NowPlayingBar(),
          );
        },
      );

  Widget _content(BuildContext context) => PageWithBar(
        bar: _tab == 0 && _selection.isNotEmpty
            ? _selectionBar(context)
            : _bar(),
        body: IndexedStack(
          index: _tab,
          children: [
            _shelfTab(context),
            PhysicalLibrariesTab(
              repository: repository,
              settings: widget.settings,
              connection: widget.connection,
            ),
          ],
        ),
      );

  Widget _bar() => ListenableBuilder(
        listenable: widget.settings,
        builder: (context, _) => StreamBuilder<List<Shelf>>(
          stream: _shelves,
          builder: (context, shelves) => StreamBuilder<bool>(
            stream: _hasAudio,
            builder: (context, hasAudio) => StreamBuilder<List<Book>>(
              stream: _allBooks,
              builder: (context, books) =>
                  StreamBuilder<Map<String, List<String>>>(
                stream: _genresByBook,
                builder: (context, genres) => _barFrom(
                  shelves: _shown(shelves.data ?? const []),
                  hasAudio: hasAudio.data ?? false,
                  genres: _genresOf(
                    books.data ?? const [],
                    genres.data ?? const {},
                  ),
                  languages: {
                    for (final b in books.data ?? const <Book>[])
                      if (b.language case final code? when code.isNotEmpty)
                        code,
                  }.toList(),
                ),
              ),
            ),
          ),
        ),
      );

  /// The genres of the books in the library, so the menu never lists one that
  /// would match nothing.
  List<String> _genresOf(List<Book> books, Map<String, List<String>> byBook) {
    return {
      for (final b in books) ...?byBook[b.id],
    }.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  Widget _barFrom({
    required List<Shelf> shelves,
    required bool hasAudio,
    required List<String> genres,
    required List<String> languages,
  }) {
    final l10n = L10n.of(context);
    final settings = widget.settings;
    // The stored choice can point at a shelf deleted since.
    final active = _activeShelf =
        shelves.where((s) => s.id == settings.selectedShelfId).firstOrNull;
    final asRules = _filtersAsRules(active);
    return LibraryBar(
      onMenu: _menuDocked(context) ? null : _showMenu,
      tab: _tab,
      onTab: _goToTab,
      shelves: shelves,
      activeShelf: active,
      onShelf: (shelf) {
        _otherOrderOn = null;
        settings.setSelectedShelfId(shelf?.id);
      },
      onShelfOptions: _shelfMenu,
      onNewShelf: _promptNewShelf,
      onSaveFilters: asRules == null ? null : () => _newSmartShelf(asRules),
      searchController: _searchController,
      searchFocus: _searchFocus,
      searchOpen: _searchOpen || _query.isNotEmpty,
      onOpenSearch: _openSearch,
      onCloseSearch: _closeSearch,
      onQueryChanged: _onQueryChanged,
      onPalette: _openCommandPalette,
      // The palette's own affordance. Without it the whole shortcut set is
      // invisible to anyone who never tries Ctrl+K — which is most people.
      paletteTooltip: l10n.commandsTooltip('${commandModifierLabel()}K'),
      status: _statusFilter,
      onStatus: (s) => setState(() => _statusFilter = s),
      genres: genres,
      genre: _genreFilter,
      onGenre: (g) => setState(() => _genreFilter = g),
      languages: languages,
      language: _languageFilter,
      onLanguage: (code) => setState(() => _languageFilter = code),
      hasAudio: hasAudio,
      audioOnly: _audioOnly,
      onAudioOnly: (v) => setState(() => _audioOnly = v),
      sort: settings.shelfSort,
      onSort: (sort) {
        setState(() => _otherOrderOn = active?.id);
        settings.setShelfSort(sort);
      },
      ownOrder: active == null || !active.isSmart
          ? null
          : _otherOrderOn != active.id,
      onOwnOrder: () => setState(() => _otherOrderOn = null),
      groupBy: settings.shelfGroupBy,
      onGroupBy: settings.setShelfGroupBy,
      notifications: NotificationsButton(connection: widget.connection),
      onScan: () => _openScan(context),
      onAdd: () => _openAddBook(context),
      onNewLibrary: () =>
          promptCreateLibrary(context, repository, widget.settings),
    );
  }

  final _groupMemo = GroupMemo();

  /// Removable chips shown above the shelf while a genre or language filter is
  /// active, so it is visible and can be cleared with one tap.
  Widget _activeFilterBar() {
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (_genreFilter case final genre?)
              InputChip(
                avatar: const Icon(Icons.filter_alt, size: 18),
                label: Text(genre),
                onDeleted: () => setState(() => _genreFilter = null),
              ),
            if (_languageFilter case final code?)
              InputChip(
                avatar: const Icon(Icons.language, size: 18),
                label: Text(languageName(L10n.of(context), code)),
                onDeleted: () => setState(() => _languageFilter = null),
              ),
          ],
        ),
      ),
    );
  }

  Widget _shelfTab(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.settings,
      builder: (context, _) => WallpaperBackground(
        wallpaper: widget.settings.wallpaper,
        // Shelves drive the chip row and decide which scope `watchLibrary`
        // reads (a stored shelf selection can point at a since-deleted
        // shelf); everything else — filtering, sorting, and the
        // authors/genres each book needs — is one further stream, done in
        // SQL rather than re-run in Dart on every rebuild (plan 5 §A1).
        // The bar above has kept clear of the status bar already.
        child: SafeArea(
          child: StreamBuilder<List<Shelf>>(
          stream: _shelves,
          builder: (context, shelvesSnap) {
            final shelves = _shown(shelvesSnap.data ?? const []);
            // The stored selection may point at a deleted shelf: fall back to
            // "All" when it no longer exists.
            final storedId = widget.settings.selectedShelfId;
            final active = shelves.where((s) => s.id == storedId).firstOrNull;
            final rules = active?.smartRules;
            return Column(
              children: [
                if (_genreFilter != null || _languageFilter != null)
                  _activeFilterBar(),
                if (_contentSearchAvailable && _query.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                    child: SegmentedButton<bool>(
                      segments: [
                        ButtonSegment(
                          value: false,
                          label: Text(L10n.of(context).searchTitles),
                          icon: const Icon(Icons.menu_book_outlined),
                        ),
                        ButtonSegment(
                          value: true,
                          label: Text(L10n.of(context).searchInContents),
                          icon: const Icon(Icons.find_in_page_outlined),
                        ),
                      ],
                      selected: {_searchInsideBooks},
                      onSelectionChanged: (selection) =>
                          setState(() => _searchInsideBooks = selection.first),
                    ),
                  ),
                if (_searchInsideBooks && _query.trim().isNotEmpty)
                  Expanded(
                    child: ContentSearchResults(
                      query: _query,
                      connection: widget.connection,
                      repository: repository,
                      localIndex: _localTextIndex,
                    ),
                  )
                else
                Expanded(
                  child: StreamBuilder<LibraryView>(
                    stream:
                        widget.libraryStreamForTesting ?? _watchView(active),
                    builder: (context, snapshot) {
                      // Until the stream's first answer the library is
                      // *unknown*, not empty: showing the empty-library page
                      // here flashed "add your first book" for ~0.2 s at every
                      // launch of a full library. Nothing at all, and no
                      // spinner (it would itself flash for so short a wait).
                      if (!snapshot.hasData) return const SizedBox.expand();
                      final view = snapshot.data!;
                      return Column(
                        children: [
                          // The list has no shelf to stand them on, so there
                          // they keep their own strip.
                          if (!_headerDismissed &&
                              widget.settings.bookFace == BookFace.list)
                            LibraryHeader(
                              highlights: _highlightsOf(view),
                              onOpen: _openBook,
                              onListen: _openPlayer,
                              onOpenUpNext: _openUpNext,
                              onDismiss: () =>
                                  setState(() => _headerDismissed = true),
                            ),
                          if (rules != null &&
                              rules.canFill &&
                              !rules.understood)
                            const _PartlyFilledNote(),
                          Expanded(child: _shelfBody(view, active)),
                        ],
                      );
                    },
                  ),
                ),
              ],
            );
          },
          ),
        ),
      ),
    );
  }

  LibraryView? _highlightsView;
  LibraryHighlights? _highlights;

  /// Derived from the same view the shelf draws — never a second query (plan 5
  /// #25) — and once per view, not once per build.
  LibraryHighlights _highlightsOf(LibraryView view) {
    if (!identical(view, _highlightsView)) {
      _highlightsView = view;
      final all = LibraryHighlights.from(view);
      // On a shelf you can take in at a glance, the newest books are already in
      // front of you; standing them there twice would only confuse.
      _highlights =
          view.entries.length >= 12 ? all : all.withoutRecentlyAdded();
    }
    return _highlights!;
  }

  /// The height the shelf is normally seen at. From the window and the bar at
  /// rest, not from the space there is right now, so the books keep their size
  /// while the keyboard or the now-playing strip is up.
  double _shelfHeight(BuildContext context) =>
      MediaQuery.sizeOf(context).height -
      MediaQuery.viewPaddingOf(context).vertical -
      LibraryBar.heightFor(context, width: _contentWidth(context));

  Widget _shelfBody(LibraryView view, Shelf? shelf) {
    final onCustomShelf = shelf != null;
    final theme = Theme.of(context);
    final entries = view.entries;
    if (entries.isEmpty) {
      // view.scopeEmpty is true only when the shelf/library itself has zero
      // books, independent of any active filter — so a search or genre facet
      // that merely matches nothing still gets the "no match" message below,
      // exactly like the shelf genuinely being empty gets its own message.
      if (!view.scopeEmpty) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _noMatchMessage(L10n.of(context)),
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              // A dead end otherwise: the filters that hid everything aren't
              // necessarily both visible from here (plan 5 #41).
              TextButton.icon(
                onPressed: () {
                  _emptySearchBox();
                  setState(() {
                    _query = '';
                    _genreFilter = null;
                    _languageFilter = null;
                    _statusFilter = null;
                    _audioOnly = false;
                  });
                },
                icon: const Icon(Icons.filter_alt_off_outlined),
                label: Text(L10n.of(context).clearSearchAndFilters),
              ),
            ],
          ),
        );
      }
      if (shelf?.smartRules case final rules?) {
        return _emptySmartShelf(shelf!, rules);
      }
      // Scrollable: at large text scales the extra sample-books button pushes
      // this past a small screen (test/widgets/large_text_test.dart).
      return Center(
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.auto_stories_outlined,
              size: 56,
              color: theme.colorScheme.primary.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 16),
            Text(
              onCustomShelf
                  ? L10n.of(context).customShelfEmptyTitle
                  : L10n.of(context).shelfEmptyTitle,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              onCustomShelf
                  ? L10n.of(context).customShelfEmptyBody
                  : L10n.of(context).shelfEmptyBody,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            if (!onCustomShelf) ...[
              const SizedBox(height: 16),
              // The two ways in that a bare FAB doesn't advertise (plan 5 #41).
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => _openAddBook(context),
                    icon: const Icon(Icons.add),
                    label: Text(L10n.of(context).addABook),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final shelf = await _openShelf();
                      if (!mounted) return;
                      await Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => FolderImportPage(
                            repository: repository,
                            settings: widget.settings,
                            shelfId: shelf?.id,
                            shelfName: shelf?.name,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.folder_open),
                    label: Text(L10n.of(context).importFolder),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // For someone who just wants to see what it does.
              TextButton.icon(
                onPressed: _addSamples,
                icon: const Icon(Icons.auto_awesome_outlined),
                label: Text(L10n.of(context).shelfEmptyTrySamples),
              ),
            ],
          ],
        ),
        ),
      );
    }
    // Memoised on the entry list, so this runs once per query result.
    final groups = _groupMemo.of(entries, widget.settings.shelfGroupBy);
    // The list is a different widget rather than a mode inside ShelfView: it
    // needs the whole entry (author, whether there is a file) where the shelf
    // needs only the book, and a shelf that drew no shelves would be a shelf
    // in name only.
    if (widget.settings.bookFace == BookFace.list) {
      return BookListView(
        groups: groups,
        selected: _selection,
        onToggleSelected: _toggleSelected,
        selectionMode: _selection.isNotEmpty,
        detailBuilder: (book) => BookDetailPage(
          book: book,
          repository: repository,
          settings: widget.settings,
          connection: widget.connection,
          onGenreTap: _applyGenreFilter,
        ),
      );
    }
    return ShelfView(
      groups: groups,
      selected: _selection,
      onToggleSelected: _toggleSelected,
      selectionMode: _selection.isNotEmpty,
      bookFace: widget.settings.bookFace,
      spineArt: widget.settings.spineArt,
      material: widget.settings.shelfMaterial,
      typography: widget.settings.spineTypography,
      coverFileOf: repository.coverFileOf,
      // Someone searching wants the matches, not some of them twice.
      highlights: _headerDismissed || _query.trim().isNotEmpty
          ? null
          : _highlightsOf(view),
      onListen: _openPlayer,
      onOpenUpNext: _openUpNext,
      onDismissHighlights: () => setState(() => _headerDismissed = true),
      title: shelf?.name ?? L10n.of(context).shelfAllBooks,
      fitHeight: _shelfHeight(context),
      detailBuilder: (book) => BookDetailPage(
        book: book,
        repository: repository,
        settings: widget.settings,
        connection: widget.connection,
        onGenreTap: _applyGenreFilter,
      ),
    );
  }

  /// A smart shelf with nothing on it: either nothing matches yet, or its
  /// rules come from a newer Vellum and nothing can be said to match.
  Widget _emptySmartShelf(Shelf shelf, SmartRules rules) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              rules.canFill ? smartShelfIcon : Icons.update,
              size: 56,
              color: theme.colorScheme.primary.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 16),
            Text(
              rules.canFill
                  ? l10n.smartShelfEmptyTitle
                  : l10n.smartShelfTooNewTitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              rules.canFill
                  ? l10n.smartShelfEmptyBody
                  : l10n.smartShelfTooNewBody,
              textAlign: TextAlign.center,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: () => editSmartShelf(context, repository, shelf),
              child: Text(l10n.smartShelfEditRules),
            ),
          ],
        ),
      ),
    );
  }

  /// Explains why the shelf is empty given the active filters and/or
  /// search text, so the message matches whichever controls are in effect.
  String _noMatchMessage(L10n l10n) {
    final q = _query.trim();
    final genre = _genreFilter;
    final language = _languageFilter;
    if (genre != null && q.isNotEmpty) {
      return l10n.noBooksInGenreMatch(genre, q);
    }
    if (q.isNotEmpty) return l10n.noBooksMatch(q);
    final status = _statusFilter;
    // One filter can be named; with several, any of them may be the reason.
    return switch ((genre, language, status, _audioOnly)) {
      (final genre?, null, null, false) => l10n.noBooksInGenre(genre),
      (null, final code?, null, false) =>
        l10n.noBooksInLanguage(languageName(l10n, code)),
      (null, null, final status?, false) =>
        l10n.noBooksWithStatus(status.labelOf(l10n)),
      (null, null, null, true) => l10n.noAudiobooksHere,
      _ => l10n.noBooksMatchFilters,
    };
  }

  /// The shelves this device shows: yours, plus the ones you have taken from
  /// other people on the server. See `shelfIsShown` for the rule.
  List<Shelf> _shown(List<Shelf> all) => [
        for (final s in all)
          if (shelfIsShown(
            s,
            myUserId: widget.connection.userId,
            acceptByDefault: widget.settings.acceptSharedShelves,
          ))
            s,
      ];

  Future<void> _promptNewShelf() async {
    final made = await showNewShelfDialog(
      context,
      hasServer: widget.connection.isConnected,
    );
    if (made == null || !mounted) return;
    if (made.byRules) {
      return _newSmartShelf(const SmartRules(), name: made.name);
    }
    final id = await repository.createShelf(made.name, personal: made.personal);
    await widget.settings.setSelectedShelfId(id);
  }

  /// The filters in use, as the rules of a smart shelf. Null when there are
  /// none, or when they are on top of a shelf whose rules can't take more.
  SmartRules? _filtersAsRules(Shelf? shelf) {
    final filtered = _statusFilter != null ||
        _genreFilter != null ||
        _languageFilter != null ||
        _audioOnly ||
        _query.trim().isNotEmpty;
    // What is inside books is another search, with no rule for it.
    if (!filtered || _searchInsideBooks) return null;
    final within = shelf?.smartRules;
    return SmartRules.fromFilters(
      status: _statusFilter,
      genre: _genreFilter,
      language: _languageFilter,
      audioOnly: _audioOnly,
      query: _query,
      shelfId: within == null ? shelf?.id : null,
      within: within,
      sort: within != null && _otherOrderOn != shelf?.id
          ? within.sort
          : SmartSort.values.byName(widget.settings.shelfSort.name),
    );
  }

  /// Opens the rules of a new smart shelf, and then the shelf. The filters it
  /// was made from are cleared: the shelf has them now.
  Future<void> _newSmartShelf(SmartRules rules, {String name = ''}) async {
    final id =
        await createSmartShelf(context, repository, name: name, rules: rules);
    if (id == null || !mounted) return;
    _otherOrderOn = null;
    _clearSearchAndFilters();
    await widget.settings.setSelectedShelfId(id);
  }

  Future<void> _shelfMenu(Shelf shelf) async {
    final l10n = L10n.of(context);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(L10n.of(context).renameShelf),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            if (shelf.isSmart)
              ListTile(
                leading: const Icon(smartShelfIcon),
                title: Text(L10n.of(context).smartShelfEditRules),
                onTap: () => Navigator.pop(context, 'rules'),
              ),
            // Only on a shared library, and only for a shelf that is yours:
            // there is nothing to withhold from nobody, and someone else's
            // shelf is not yours to reclassify. A smart shelf is never shared.
            if (widget.connection.isConnected &&
                !shelf.isSmart &&
                !shelfMadeByAnother(shelf, widget.connection.userId))
              ListTile(
                leading: Icon(shelf.isPersonal
                    ? Icons.group_outlined
                    : Icons.lock_outline),
                title: Text(shelf.isPersonal
                    ? L10n.of(context).shelfShare
                    : L10n.of(context).shelfMakePersonal),
                subtitle: Text(shelf.isPersonal
                    ? L10n.of(context).shelfShareSubtitle
                    : L10n.of(context).shelfMakePersonalSubtitle),
                onTap: () => Navigator.pop(context, 'visibility'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(L10n.of(context).deleteShelf),
              subtitle: Text(L10n.of(context).deleteShelfSubtitle),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (action == 'rename') {
      final name = await _promptShelfName(l10n.renameShelf, initial: shelf.name);
      if (name != null && name.isNotEmpty) {
        await repository.renameShelf(shelf.id, name);
      }
    } else if (action == 'rules') {
      if (mounted) await editSmartShelf(context, repository, shelf);
    } else if (action == 'visibility') {
      await repository.setShelfPersonal(shelf.id, !shelf.isPersonal);
    } else if (action == 'delete') {
      if (widget.settings.selectedShelfId == shelf.id) {
        await widget.settings.setSelectedShelfId(null);
      }
      await repository.deleteShelf(shelf.id);
    }
  }

  Future<String?> _promptShelfName(String title, {String initial = ''}) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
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
            child: Text(L10n.of(context).save),
          ),
        ],
      ),
    );
  }
}

/// Above a smart shelf that can only partly be filled, because some of its
/// rules come from a newer Vellum.
class _PartlyFilledNote extends StatelessWidget {
  const _PartlyFilledNote();

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Row(
          children: [
            const Icon(Icons.update, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(L10n.of(context).smartShelfPartly)),
          ],
        ),
      );
}
