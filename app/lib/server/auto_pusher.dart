import 'dart:async';

import '../data/library_repository.dart';
import 'server_client.dart';
import 'sync_scope.dart';
import 'sync_service.dart';

/// Pushes unsent changes to the server in the background, shortly after edits
/// settle. Pulls stay launch/manual so a timer never overwrites local state;
/// this only sends what `needsPush` already tracks. Failures are swallowed —
/// the flag keeps the work queued for the next attempt or the next launch sync.
class AutoPusher {
  AutoPusher({
    required this.repository,
    required this.sync,
    required this.client,
    required this.enabled,
    this.scope,
    this.debounce = const Duration(seconds: 60),
  });

  final LibraryRepository repository;
  final SyncService sync;

  /// The current server client, or null when not connected.
  final VellumServerClient? Function() client;

  /// Whether background auto-push is switched on (a user preference).
  final bool Function() enabled;

  /// Which resources may go, asked each time so a switch flipped since counts.
  /// Null sends everything.
  final SyncScope Function()? scope;

  final Duration debounce;

  StreamSubscription<Map<String, String>>? _sub;
  Timer? _timer;

  /// What is waiting and switched on, as [LibraryQueries.watchUnsent] puts it,
  /// now and when it was last given to a push.
  String _waiting = '';
  String? _tried;

  /// Begins watching for outstanding work. Idempotent-ish: call once.
  void start() {
    _sub = repository.watchUnsent().listen((unsent) {
      final scoped = scope?.call() ?? SyncScope.everything;
      final sends = {
        'books': scoped.books,
        'copies': scoped.copies,
        'loans': scoped.loans,
        'annotations': scoped.annotations,
        'sessions': scoped.sessions,
        'copyPhotos': scoped.copyPhotos,
      };
      _waiting = [
        for (final MapEntry(:key, :value) in sends.entries)
          if (value && unsent.containsKey(key)) '$key:${unsent[key]}',
      ].join(' ');
      if (_waiting.isEmpty) {
        _tried = null;
        _timer?.cancel();
        return;
      }
      // Already tried, and still here: an old server, a book shared read-only.
      // Pushing it again for every other write would never end.
      if (_waiting == _tried) return;
      _schedule();
    });
  }

  /// Coalesces a burst of edits into one push once things go quiet.
  void _schedule() {
    _timer?.cancel();
    _timer = Timer(debounce, _pushIfIdle);
  }

  Future<void> _pushIfIdle() async {
    if (!enabled()) return;
    final c = client();
    if (c == null) return;
    if (sync.isRunning) return _schedule();
    final sending = _waiting;
    try {
      final report =
          await sync.push(c, scope: scope?.call() ?? SyncScope.everything);
      // A server that answered has had its say. Anything else (no network) is
      // tried again with the next write.
      if (report.issues.every((i) => i.error is ServerException)) {
        _tried = sending;
      }
    } catch (_) {
      // Offline, rejected, or a concurrent sync — needsPush keeps it queued.
    }
  }

  void dispose() {
    _timer?.cancel();
    _sub?.cancel();
  }
}
