import 'package:material_ui/material_ui.dart';

import 'app_version.dart';
import 'l10n/gen/app_localizations.dart';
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
import 'shelf/series_page.dart';
import 'wishlist/wishlist_page.dart';

class AppDrawer extends StatelessWidget {
  const AppDrawer({
    super.key,
    required this.profile,
    required this.settings,
    required this.connection,
    required this.repository,
    required this.sync,
  });

  final UserProfileStore profile;
  final AppSettingsStore settings;
  final ServerConnection connection;
  final LibraryRepository repository;
  final SyncService sync;

  void _openServer(BuildContext context) {
    Navigator.of(context).pop(); // close the drawer first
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
    Navigator.of(context).pop(); // close the drawer first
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
    Navigator.of(context).pop(); // close the drawer first
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) =>
          LoansPage(repository: repository, connection: connection),
    ));
  }

  void _openFolderImport(BuildContext context) {
    Navigator.of(context).pop(); // close the drawer first
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => FolderImportPage(
        repository: repository,
        settings: settings,
      ),
    ));
  }

  void _openDuplicates(BuildContext context) {
    Navigator.of(context).pop(); // close the drawer first
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => DuplicatesPage(repository: repository),
    ));
  }

  void _openSeries(BuildContext context) {
    Navigator.of(context).pop();
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => SeriesPage(repository: repository),
    ));
  }

  void _openWishlist(BuildContext context) {
    Navigator.of(context).pop(); // close the drawer first
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WishlistPage(
        repository: repository,
        settings: settings,
        connection: connection,
      ),
    ));
  }

  void _openInsights(BuildContext context) {
    Navigator.of(context).pop(); // close the drawer first
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => InsightsPage(repository: repository, settings: settings),
    ));
  }

  void _openAccount(BuildContext context) {
    Navigator.of(context).pop(); // close the drawer first
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => AccountPage(profile: profile)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Drawer(
      child: ListView(
        padding: pageInsets(context, EdgeInsets.zero),
        children: [
          ListenableBuilder(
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
          ),
          ListTile(
            leading: const Icon(Icons.shelves),
            title: Text(L10n.of(context).drawerMyShelf),
            selected: true,
            onTap: () => Navigator.of(context).pop(),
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
            leading: const Icon(Icons.folder_open),
            title: Text(L10n.of(context).importFolder),
            onTap: () => _openFolderImport(context),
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
              Navigator.of(context).pop(); // close the drawer first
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
              Navigator.of(context).pop();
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
        ],
      ),
    );
  }
}
