import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/database.dart';
import '../settings/app_settings.dart';
import 'session_recorder.dart';

/// One reader page's sitting: how long the book in it was being *read*, as
/// opposed to how long the page existed.
///
/// A reader is left open: the phone is locked with the book on it, the desktop
/// window stands there overnight. So the sitting ends when the app leaves the
/// screen and begins again when it comes back, and while it is on screen it
/// ends [maxIdle] after the last sign of reading — a page turned, a scroll,
/// the page scrolling itself or being read aloud.
///
/// Reading only. The audiobook player records through [SessionRecorder]
/// itself: audio goes on with the screen off, and that is still listening.
class ReadingSitting with WidgetsBindingObserver {
  ReadingSitting(
    VellumDatabase db,
    this.bookId, {
    SessionRecorder? recorder,
    DateTime Function()? clock,
  })  : _recorder = recorder ??
            SessionRecorder(db, device: AppSettingsStore.thisDevice),
        _clock = clock ?? DateTime.now;

  /// How long a page can go without a sign of reading and still be read.
  static const maxIdle = Duration(minutes: 10);

  /// A scroll reports itself at every frame; it is written down this often.
  static const _writeEvery = Duration(seconds: 30);

  final String bookId;
  final SessionRecorder _recorder;
  final DateTime Function() _clock;

  bool _open = false;

  /// Whether the app is off the screen.
  bool _away = false;
  int? _page;
  late DateTime _lastActivity;
  late DateTime _lastWrite;

  /// Writes run one after another, each with the time it was asked for, so
  /// closing the book right after a page turn finds the sitting open.
  Future<void> _writes = Future.value();

  /// Completes when everything asked for so far is written; for tests.
  @visibleForTesting
  Future<void> get settled => _writes;

  /// The book is open at [page]. Does nothing the second time.
  void open({int? page}) {
    if (_open) return;
    _open = true;
    _page = page;
    WidgetsBinding.instance.addObserver(this);
    _away = _offScreen(WidgetsBinding.instance.lifecycleState);
    if (!_away) _begin(_clock());
  }

  /// Something was read: the page turned to [page], or moved, or was spoken.
  /// Cheap enough for every frame of a scroll.
  void active({int? page}) {
    if (!_open) return;
    final at = _clock();
    final before = _page;
    _page = page ?? before;
    if (_away) return;
    if (at.difference(_lastActivity) > maxIdle) {
      // Nobody was reading in between: that sitting is over, this is the next.
      _end(at, page: before);
      _begin(at, page: before);
    }
    _lastActivity = at;
    if (_page == before && at.difference(_lastWrite) < _writeEvery) return;
    _lastWrite = at;
    final now = _page;
    _queue(() => _recorder.touch(page: now, now: at));
  }

  /// The book is closed, at [page].
  void close({int? page}) {
    if (!_open) return;
    WidgetsBinding.instance.removeObserver(this);
    _page = page ?? _page;
    if (!_away) _end(_clock(), page: _page);
    _open = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_offScreen(state) && !_away) {
      _away = true;
      _end(_clock(), page: _page);
    } else if (state == AppLifecycleState.resumed && _away) {
      _away = false;
      _begin(_clock(), page: _page);
    }
  }

  /// Not `inactive`: that is a desktop window behind another, or a phone's
  /// notification shade, with the page still in view.
  static bool _offScreen(AppLifecycleState? state) =>
      state == AppLifecycleState.paused || state == AppLifecycleState.hidden;

  void _begin(DateTime at, {int? page}) {
    _lastActivity = _lastWrite = at;
    final from = page ?? _page;
    _queue(() => _recorder.begin(bookId, page: from, now: at));
  }

  void _end(DateTime at, {int? page}) {
    final latest = _lastActivity.add(maxIdle);
    final until = at.isAfter(latest) ? latest : at;
    _queue(() => _recorder.end(page: page, now: until));
  }

  void _queue(Future<void> Function() write) {
    _writes = _writes.then((_) => write()).catchError((_) {
      // A sitting that cannot be written costs one row of statistics, never
      // the book on the screen.
    });
  }
}
