import 'package:drift/drift.dart';

import '../data/library_repository.dart';
import 'server_client.dart';

/// "Remove from server" for one resource of the sync switches: the server
/// deletes this account's rows, and this device keeps its own.
///
/// The server records each delete so the account's other devices follow. This
/// one asked for it, so its rows are marked as not sent yet: a pull leaves
/// those alone (see `SyncService`), and switching the resource back on sends
/// them again. Returns how many rows the server removed.
Future<int> forgetOnServer(
  LibraryRepository repository,
  VellumServerClient client,
  String resource,
) async {
  final removed = await client.forgetMine(resource);
  final db = repository.db;
  switch (resource) {
    // Yours alone, so everything here is what went.
    case 'annotations':
      await db.customUpdate('UPDATE annotations SET needs_push = 1',
          updates: {db.annotations});
      await db.customUpdate(
          'UPDATE books SET reader_notes_needs_push = 1 '
          'WHERE reader_notes IS NOT NULL',
          updates: {db.books});
    case 'sessions':
      await db.customUpdate('UPDATE reading_sessions SET needs_push = 1 - open',
          updates: {db.readingSessions});
    // On your books only: someone else's shared copies stay on the server, and
    // this account may not be allowed to send them. Its list of deletions says
    // which ones went.
    case 'copies':
      await _unsent(repository, client, 'copy', 'physical_copies');
      await _unsent(repository, client, 'loan', 'loans');
      await _unsent(repository, client, 'copy_photo', 'copy_photos');
    case 'loans':
      await _unsent(repository, client, 'loan', 'loans');
    case 'copy-photos':
      await _unsent(repository, client, 'copy_photo', 'copy_photos');
  }
  return removed;
}

Future<void> _unsent(
  LibraryRepository repository,
  VellumServerClient client,
  String kind,
  String table,
) async {
  final gone = await client.listDeletions(kind: kind);
  final db = repository.db;
  await db.transaction(() async {
    for (final id in gone) {
      await db.customUpdate(
        'UPDATE $table SET needs_push = 1 WHERE id = ?',
        variables: [Variable(id)],
        updates: {
          for (final t in db.allTables)
            if (t.actualTableName == table) t,
        },
      );
    }
  });
}
