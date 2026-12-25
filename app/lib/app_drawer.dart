import 'package:material_ui/material_ui.dart';

import 'app_version.dart';
import 'l10n/gen/app_localizations.dart';
import 'widgets/page_bar.dart';
import 'widgets/page_insets.dart';

import 'account/account_page.dart';
import 'account/profile_avatar.dart';
import 'account/user_profile.dart';
import 'data/library_repository.dart';
import 'dedupe/duplicates_page.dart';
import 'import/folder_import_page.dart';
import 'stats/insights_page.dart';
import 'stats/library_stats_page.dart';
import 'loans/loans_page.dart';
import 'server/connection_store.dart';
import 'server/server_page.dart';
import 'server/sync_service.dart';
import 'settings/app_settings.dart';
import 'settings/preferences_page.dart';
import 'loans/due_dates.dart';
import 'reader/annotations/highlights_page.dart';
import 'shelf/series_page.dart';
import 'wishlist/wishlist_page.dart';

/// The app's menu: a drawer that opens over the shelf, or, with [onHide], a
/// panel standing beside it until it is hidden again.
class AppDrawer extends StatelessWidget {
  const AppDrawer({
    super.key,
    required this.profile,
    required this.settings,
    required this.connection,
    required this.repository,
    required this.sync,
    this.onHide,
    this.onShelf,
    this.onExport,
  });

  final UserProfileStore profile;
  final AppSettingsStore settings;
  final ServerConnection connection;
  final LibraryRepository repository;
  final SyncService sync;

  /// Hides the menu when it is standing beside the shelf; null for a drawer.
  final VoidCallback? onHide;

  /// Goes to the shelf from another section. Null when that is where you are.
  final VoidCallback? onShelf;

  /// Saves books as CSV. The library page owns it: it knows what is selected
  /// and shown.
  final VoidCallback? onExport;

  static const dockedWidth = 264.0;

  /// A drawer closes before its page opens; a docked menu stays.
  void _leave(BuildContext context) {
    if (onHide == null) Navigator.of(context).pop();
  }

  void _openServer(BuildContext context) {
    _leave(context);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ServerPage(
        connection: connection,
        repository: repository,
        sync: sync,
        settings: settings,
        profile: profile,
      ),
    ));
  }

  void _openPreferences(BuildContext context) {
    _leave(context);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            PreferencesPage(
              settings: settings,
              repository: repository,
              connection: connection,
              sync: sync,
            ),
      ),
    );
  }

  void _openLoans(BuildContext context) {
    _leave(context);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) =>
          LoansPage(repository: repository, connection: connection),
    ));
  }

  void _openHighlights(BuildContext context) {
    _leave(context);
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => HighlightsPage(
        repository: repository,
        settings: settings,
        connection: connection,
      ),
    ));
  }

  void _openFolderImport(BuildContext context) {
    _leave(context);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => FolderImportPage(
        repository: repository,
        settings: settings,
      ),
    ));
  }

  void _openDuplicates(BuildContext context) {
    _leave(context);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => DuplicatesPage(repository: repository),
    ));
  }

  void _openSeries(BuildContext context) {
    _leave(context);
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => SeriesPage(repository: repository),
    ));
  }

  void _openWishlist(BuildContext context) {
    _leave(context);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WishlistPage(
        repository: repository,
        settings: settings,
        connection: connection,
      ),
    ));
  }

  void _openInsights(BuildContext context) {
    _leave(context);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => InsightsPage(repository: repository, settings: settings),
    ));
  }

  void _openAccount(BuildContext context) {
    _leave(context);
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => AccountPage(profile: profile)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (onHide == null) {
      return Drawer(
        child: ListView(
          padding: pageInsets(context, EdgeInsets.zero),
          children: [_header(context), ..._entries(context)],
        ),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      shape: Border(right: BorderSide(color: scheme.outlineVariant)),
      child: SafeArea(
        right: false,
        bottom: false,
        child: Column(
          children: [
            _dockedHeader(context),
            Expanded(
              child: ListTileTheme.merge(
                visualDensity: VisualDensity.compact,
                child: ListView(
                  padding: pageInsets(context, EdgeInsets.zero),
                  children: _entries(context),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Who you are, and the button that hides the menu, in the bar's own height.
  Widget _dockedHeader(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: PageBar.height),
        child: Row(
          children: [
            const SizedBox(width: 8),
            BarAction(
              icon: Icons.menu_open,
              label: L10n.of(context).menuHide,
              compact: true,
              onPressed: onHide,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ListenableBuilder(
                listenable: profile,
                builder: (context, _) => InkWell(
                  onTap: () => _openAccount(context),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: Row(
                      children: [
                        ProfileAvatar(profile: profile, radius: 14),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            profile.isSet
                                ? profile.name
                                : L10n.of(context).drawerSetUpProfile,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );

  Widget _header(BuildContext context) => ListenableBuilder(
            // Both: the header shows the profile's name and photo *and* the
            // account it syncs as, so connecting has to repaint it too.
            listenable: Listenable.merge([profile, connection]),
            builder: (context, _) => UserAccountsDrawerHeader(
              currentAccountPicture: ProfileAvatar(profile: profile, radius: 30),
              accountName:
                  Text(profile.isSet
                      ? profile.name
                      : L10n.of(context).drawerSetUpProfile),
              // Your own email — the one the Account page edits. Connecting
              // used to replace it with the account's, which left the profile
              // email edited on one screen and shown nowhere; the account you
              // sync as is on the *Library server* tile below, so both are
              // still readable at once. Falls back to the account's when the
              // profile has no email, rather than leaving the line blank.
              accountEmail: Text(
                profile.email.isNotEmpty
                    ? profile.email
                    : (connection.isConnected
                        ? connection.email
                        : L10n.of(context).drawerLocalLibrary),
              ),
              onDetailsPressed: () => _openAccount(context),
            ),
          );

  List<Widget> _entries(BuildContext context) => [
          ListTile(
            leading: const Icon(Icons.shelves),
            title: Text(L10n.of(context).drawerMyShelf),
            selected: onShelf == null,
            onTap: () {
              _leave(context);
              onShelf?.call();
            },
          ),
          ListTile(
            leading: const Icon(Icons.swap_horiz),
            title: Text(L10n.of(context).drawerLoans),
            // The count of loans wanting attention, so an overdue book is
            // visible without opening the page. Everything else on this
            // screen you go looking for; an overdue loan is the one thing
            // that should come and find you.
            trailing: StreamBuilder<List<LoanEntry>>(
              stream: repository.watchAllLoans(),
              builder: (context, snapshot) {
                final needing = [
                  for (final e in snapshot.data ?? const <LoanEntry>[])
                    if (LoanDue.urgencyOf(e.loan).needsAttention) e,
                ].length;
                if (needing == 0) return const SizedBox.shrink();
                return Text(
                  '$needing',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                );
              },
            ),
            onTap: () => _openLoans(context),
          ),
          ListTile(
            leading: const Icon(Icons.format_color_text),
            title: Text(L10n.of(context).highlightsTitle),
            onTap: () => _openHighlights(context),
          ),
          ListTile(
            leading: const Icon(Icons.folder_open),
            title: Text(L10n.of(context).importFolder),
            onTap: () => _openFolderImport(context),
          ),
          if (onExport != null)
            ListTile(
              leading: const Icon(Icons.table_view_outlined),
              title: Text(L10n.of(context).exportMenu),
              onTap: () {
                _leave(context);
                onExport!();
              },
            ),
          StreamBuilder<int>(
            stream: repository.wishlist.watchCount(),
            builder: (context, snapshot) {
              final count = snapshot.data ?? 0;
              return ListTile(
                leading: const Icon(Icons.bookmark_border),
                title: Text(L10n.of(context).drawerWishlist),
                trailing: count == 0 ? null : Text('$count'), // i18n-ignore
                onTap: () => _openWishlist(context),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.format_list_numbered),
            title: Text(L10n.of(context).drawerSeries),
            onTap: () => _openSeries(context),
          ),
          ListTile(
            leading: const Icon(Icons.content_copy_outlined),
            title: Text(L10n.of(context).drawerFindDuplicates),
            onTap: () => _openDuplicates(context),
          ),
          ListTile(
            leading: const Icon(Icons.insights_outlined),
            title: Text(L10n.of(context).drawerInsights),
            onTap: () => _openInsights(context),
          ),
          ListTile(
            leading: const Icon(Icons.bar_chart_outlined),
            title: Text(L10n.of(context).libraryStatsTitle),
            onTap: () {
              _leave(context);
              Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => LibraryStatsPage(db: repository.db),
              ));
            },
          ),
          ListenableBuilder(
            listenable: connection,
            builder: (context, _) => ListTile(
              leading: Icon(connection.isConnected
                  ? Icons.cloud_done_outlined
                  : Icons.cloud_outlined),
              title: Text(L10n.of(context).drawerLibraryServer),
              subtitle: Text(connection.isConnected
                  ? L10n.of(context).drawerConnectedAs(connection.email)
                  : L10n.of(context).drawerNotConnected),
              onTap: () => _openServer(context),
            ),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.tune),
            title: Text(L10n.of(context).drawerPreferences),
            onTap: () => _openPreferences(context),
          ),
          ListTile(
            leading: const Icon(Icons.person_outline),
            title: Text(L10n.of(context).drawerAccount),
            onTap: () => _openAccount(context),
          ),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(L10n.of(context).drawerAbout),
            onTap: () async {
              _leave(context);
              // Read from the package itself rather than typed in here: this
              // line said 0.1.0 through eleven releases, because a number
              // written twice is a number that stops agreeing with itself.
              final version = await appVersion();
              if (!context.mounted) return;
              final l10n = L10n.of(context);
              showAboutDialog(
                context: context,
                applicationName: 'Vellum', // i18n-ignore: brand name
                applicationVersion: version,
                applicationIcon:
                    Image.asset('assets/logo.png', width: 48, height: 48),
                children: [Text(l10n.drawerAboutBlurb)],
              );
            },
          ),
        ];
}
