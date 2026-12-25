import 'dart:async' show TimeoutException;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Raised when the server returns a non-2xx response; [message] is the server's
/// `{"error": ...}` text when present, otherwise a generic status line.
/// [statusCode] lets callers special-case e.g. a 401 (expired session).
class ServerException implements Exception {
  ServerException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;

  /// True when the session is no longer valid and the user must log in again.
  bool get isUnauthorized => statusCode == 401;

  @override
  String toString() => message;
}

/// Asks a running [VellumServerClient.downloadFileTo] to stop. One per
/// transfer; cancelling is final.
class TransferCancel {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// Thrown by a transfer stopped through its [TransferCancel].
class TransferCancelled implements Exception {
  const TransferCancelled();

  @override
  String toString() => 'Transfer cancelled';
}

/// The broad kinds of failure a request can end in, so the UI can word each in
/// the reader's language (`ServerErrorKindL10n` in labels.dart) instead of
/// showing an exception's English text. The raw text stays available as a
/// secondary line for diagnostics.
enum ServerErrorKind {
  unreachable,
  timeout,
  unauthorized,
  forbidden,
  notFound,
  serverError,
  tls,
  other,
}

/// Which [ServerErrorKind] [error] is. Reads the type and status code, never
/// the message text.
ServerErrorKind classifyServerError(Object error) {
  if (error is TlsException) return ServerErrorKind.tls;
  if (error is TimeoutException) return ServerErrorKind.timeout;
  if (error is ServerException) {
    final code = error.statusCode;
    if (code == 401) return ServerErrorKind.unauthorized;
    if (code == 403) return ServerErrorKind.forbidden;
    if (code == 404) return ServerErrorKind.notFound;
    if (code != null && code >= 500) return ServerErrorKind.serverError;
    return ServerErrorKind.other;
  }
  // `http` wraps a failed connection in a ClientException whose text names the
  // underlying SocketException; both mean "could not get there".
  if (error is SocketException || error is http.ClientException) {
    return ServerErrorKind.unreachable;
  }
  return ServerErrorKind.other;
}

/// The password was right, but the account has two-factor sign-in on: send a
/// code with [challenge] to `completeTwoFactor` to finish. A [ServerException]
/// (401) so anything that does not handle it still shows [message].
class TwoFactorRequired extends ServerException {
  TwoFactorRequired(this.challenge, String message)
    : super(message, statusCode: 401);
  final String challenge;
}

/// An account as returned by the server.
class ServerUser {
  ServerUser({
    required this.id,
    required this.email,
    required this.displayName,
    required this.isMaster,
  });

  final String id;
  final String email;
  final String displayName;
  final bool isMaster;

  factory ServerUser.fromJson(Map<String, dynamic> j) => ServerUser(
    id: j['id'] as String? ?? '',
    email: j['email'] as String? ?? '',
    displayName: j['display_name'] as String? ?? '',
    isMaster: j['is_master'] as bool? ?? false,
  );
}

/// A book row from the server library (subset the app cares about).
class ServerBook {
  ServerBook({
    required this.id,
    required this.title,
    this.subtitle,
    this.description,
    this.isbn,
    this.publisher,
    this.publishedYear,
    this.pageCount,
    this.spineStyle,
    this.coverPath,
    this.updatedAt,
    this.authors,
    this.genres,
    this.series,
    this.seriesIndex,
    this.ownerName,
    this.language,
    this.knowsLanguages = false,
    this.files = const [],
  });

  final String id;
  final String title;
  final String? subtitle;
  final String? description;
  final String? isbn;
  final String? publisher;
  final int? publishedYear;
  final int? pageCount;
  final String? spineStyle;

  /// Authors / genres from the `GET /api/books` list enrichment. Null (not just
  /// empty) when the server predates carrying them, so a pull can tell "the
  /// server has none" (apply, possibly clearing) from "the server didn't say"
  /// (leave local alone).
  final List<String>? authors;
  final List<String>? genres;

  /// The book's files from the list enrichment, so a pull/push needn't do a
  /// `GET .../files` per book. Empty when the server predates carrying them.
  final List<ServerFile> files;

  /// Server-relative cover path; non-null means a cover is available to fetch.
  final String? coverPath;

  /// When the server last modified this book, used to decide whether a pull
  /// should overwrite a local row. Null if the server sent no/blank timestamp.
  final DateTime? updatedAt;

  /// Series name and volume number (plan 5 #17), null when the book is in none.
  final String? series;
  final double? seriesIndex;

  /// Who added the book, as a name rather than an id. Null on a server older
  /// than this field, or where the owning account has since been removed.
  final String? ownerName;

  /// The book's language: null when nobody has said, '' for none on purpose.
  final String? language;

  /// Whether the server has languages at all (migration 0050). One that doesn't
  /// sends no `language`, which says nothing about the book.
  final bool knowsLanguages;

  bool get hasCover => coverPath != null && coverPath!.isNotEmpty;

  /// Server timestamps are `datetime('now')` UTC strings ("YYYY-MM-DD HH:MM:SS").
  static DateTime? _parseServerTime(String? s) => (s == null || s.isEmpty)
      ? null
      : DateTime.tryParse('${s.replaceFirst(' ', 'T')}Z');

  factory ServerBook.fromJson(Map<String, dynamic> j) => ServerBook(
    id: j['id'] as String,
    title: j['title'] as String? ?? '',
    subtitle: j['subtitle'] as String?,
    description: j['description'] as String?,
    isbn: j['isbn'] as String?,
    publisher: j['publisher'] as String?,
    publishedYear: j['published_year'] as int?,
    pageCount: j['page_count'] as int?,
    spineStyle: j['spine_style'] as String?,
    coverPath: j['cover_path'] as String?,
    updatedAt: _parseServerTime(j['updated_at'] as String?),
    series: j['series'] as String?,
    seriesIndex: (j['series_index'] as num?)?.toDouble(),
    ownerName: j['owner_name'] as String?,
    language: j['language'] as String?,
    knowsLanguages: j.containsKey('language'),
    authors: _stringList(j['authors']),
    genres: _stringList(j['genres']),
    files: j['files'] is List
        ? [
            for (final f in j['files'] as List)
              ServerFile.fromJson(f as Map<String, dynamic>),
          ]
        : const [],
  );

  static List<String>? _stringList(dynamic v) =>
      v is List ? [for (final e in v) e.toString()] : null;
}

/// Formats a local [DateTime] as the server's UTC `"YYYY-MM-DD HH:MM:SS"` wire
/// form — the inverse of [ServerBook._parseServerTime]. Null in, null out (the
/// caller then omits the field, preserving the old always-overwrite behavior
/// for servers/clients that predate timestamp-guarded push).
String? formatServerTime(DateTime? dt) {
  if (dt == null) return null;
  final u = dt.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)} '
      '${two(u.hour)}:${two(u.minute)}:${two(u.second)}';
}

/// One reader's status for one book as the server holds it (`/api/statuses`,
/// server migrations 0034 and 0038).
class RemoteBookStatus {
  const RemoteBookStatus({
    required this.bookId,
    required this.status,
    this.startedAt,
    this.finishedAt,
    this.readCount = 0,
    this.inferred = false,
    this.updatedAt,
    this.rating,
    this.ratingUpdatedAt,
    this.hasRating = false,
  });

  factory RemoteBookStatus.fromJson(Map<String, dynamic> e) => RemoteBookStatus(
        bookId: e['book_id'] as String,
        status: e['status'] as String? ?? 'unread',
        startedAt: ServerBook._parseServerTime(e['started_at'] as String?),
        finishedAt: ServerBook._parseServerTime(e['finished_at'] as String?),
        readCount: (e['read_count'] as num?)?.toInt() ?? 0,
        inferred: e['inferred'] == true || e['inferred'] == 1,
        updatedAt: ServerBook._parseServerTime(e['updated_at'] as String?),
        rating: (e['rating'] as num?)?.toInt(),
        ratingUpdatedAt:
            ServerBook._parseServerTime(e['rating_updated_at'] as String?),
        hasRating: e.containsKey('rating_updated_at'),
      );

  final String bookId;
  final String status;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final int readCount;
  final bool inferred;
  final DateTime? updatedAt;

  /// 1–5, or null for unrated — when [ratingUpdatedAt] says it was ever set.
  final int? rating;

  /// Null for *unknown*: no rating-aware app has written this row's rating.
  final DateTime? ratingUpdatedAt;

  /// Whether the server knows about ratings at all (migration 0038). One that
  /// predates it sends no rating keys, and its silence about the rating and
  /// the inferred flag is not a statement about this book.
  final bool hasRating;
}

/// One place in the account's "Up next" list as the server holds it
/// (`/api/up-next`, server migration 0048).
class RemoteUpNext {
  const RemoteUpNext({
    required this.bookId,
    required this.position,
    required this.removed,
    this.updatedAt,
  });

  factory RemoteUpNext.fromJson(Map<String, dynamic> e) => RemoteUpNext(
        bookId: e['book_id'] as String,
        position: e['position'] as String,
        removed: e['removed'] == true,
        updatedAt: ServerBook._parseServerTime(e['updated_at'] as String?),
      );

  final String bookId;

  /// See `UpNext.position`.
  final String position;
  final bool removed;
  final DateTime? updatedAt;
}

/// One book's push payload for [VellumServerClient.pushBooksBatch] — the same
/// fields [VellumServerClient.pushBook] takes, plus the id (a batch request
/// has no per-item URL to carry it).
class BookPushItem {
  BookPushItem({
    required this.id,
    required this.title,
    this.subtitle,
    this.description,
    this.isbn,
    this.publisher,
    this.publishedYear,
    this.pageCount,
    this.spineStyle,
    this.updatedAt,
    this.authors,
    this.genres,
    this.series,
    this.seriesIndex,
    this.language,
  });

  final String id;
  final String title;
  final String? subtitle;
  final String? description;
  final String? isbn;
  final String? publisher;
  final int? publishedYear;
  final int? pageCount;
  final String? spineStyle;
  final String? language;
  final DateTime? updatedAt;
  final List<String>? authors;
  final List<String>? genres;
  final String? series;
  final double? seriesIndex;
}

/// One book's outcome from [VellumServerClient.pushBooksBatch] — mirrors the
/// server's per-item `status` (`'updated'`, `'skipped_older'`, or `'error'`).
class BatchPushResult {
  BatchPushResult({required this.status, this.message});

  final String status;
  final String? message;

  bool get isError => status == 'error';

  factory BatchPushResult.fromJson(Map<String, dynamic> j) => BatchPushResult(
    status: j['status'] as String? ?? 'error',
    message: j['message'] as String?,
  );
}

/// Thin REST client for a Vellum sync server. Stateless apart from [baseUrl] and
/// an optional bearer [token]; create a new one when either changes.
class VellumServerClient {
  VellumServerClient({
    required this.baseUrl,
    this.token,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  final String baseUrl;
  final String? token;
  final http.Client _http;

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  /// The bearer header value, or null when unauthenticated.
  String? get _bearer => token == null ? null : 'Bearer $token';

  Map<String, String> get _headers => {
    'content-type': 'application/json',
    'authorization': ?_bearer,
  };

  /// Decodes a JSON object response, throwing [ServerException] on error status.
  dynamic _body(http.Response res) {
    final decoded = res.body.isEmpty ? null : jsonDecode(res.body);
    if (res.statusCode >= 200 && res.statusCode < 300) return decoded;
    final message = decoded is Map && decoded['error'] is String
        ? decoded['error'] as String
        : 'Server error (HTTP ${res.statusCode})';
    throw ServerException(message, statusCode: res.statusCode);
  }

  Future<AuthResult> register({
    required String email,
    required String displayName,
    required String password,
  }) async {
    final res = await _http.post(
      _uri('/api/auth/register'),
      headers: _headers,
      body: jsonEncode({
        'email': email,
        'display_name': displayName,
        'password': password,
      }),
    );
    return AuthResult._(_body(res) as Map<String, dynamic>);
  }

  /// Signs in with a password. Throws [TwoFactorRequired] when the password
  /// was right but the account has two-factor sign-in on; finish with
  /// [completeTwoFactor].
  Future<AuthResult> login({
    required String email,
    required String password,
  }) async {
    final res = await _http.post(
      _uri('/api/auth/login'),
      headers: _headers,
      body: jsonEncode({'email': email, 'password': password}),
    );
    if (res.statusCode == 401) {
      // The server answers a two-factor account with a 401 that carries a
      // challenge, so an app too old to know this shows the message instead.
      final decoded = res.body.isEmpty ? null : jsonDecode(res.body);
      if (decoded is Map &&
          decoded['two_factor_required'] == true &&
          decoded['challenge'] is String) {
        throw TwoFactorRequired(
          decoded['challenge'] as String,
          decoded['error'] as String? ?? 'Two-factor code required',
        );
      }
    }
    return AuthResult._(_body(res) as Map<String, dynamic>);
  }

  /// The second half of a two-factor sign-in: the [challenge] from
  /// [TwoFactorRequired] and a code from the authenticator app (or a recovery
  /// code). A wrong code throws a 401 [ServerException].
  Future<AuthResult> completeTwoFactor({
    required String challenge,
    required String code,
  }) async {
    final res = await _http.post(
      _uri('/api/auth/login/2fa'),
      headers: _headers,
      body: jsonEncode({'challenge': challenge, 'code': code}),
    );
    return AuthResult._(_body(res) as Map<String, dynamic>);
  }

  Future<ServerUser> me() async {
    final res = await _http.get(_uri('/api/auth/me'), headers: _headers);
    return ServerUser.fromJson(_body(res) as Map<String, dynamic>);
  }

  /// Unauthenticated — a client needs to know what a server supports before
  /// it has (or instead of) a session. Throws [ServerException] on a server
  /// old enough to predate this endpoint (404); callers treat that as "no
  /// capability info available" rather than a hard failure.
  Future<Capabilities> capabilities() async {
    final res = await _http.get(_uri('/api/capabilities'));
    return Capabilities.fromJson(_body(res) as Map<String, dynamic>);
  }

  /// What has happened that this account should know about (server migration
  /// 0030): a request to answer, an answer to a request.
  ///
  /// Fetched rather than synced, like borrow requests — a notification is a
  /// message to an account on a server, and has no meaning on a device that
  /// isn't connected. Throws [ServerException] with a 404 on a server that
  /// predates this; callers treat that as "no notifications here", not an
  /// error, the same way `_serverLacksPersonal` does.
  Future<({int unread, List<AppNotification> items})> listNotifications({
    bool unreadOnly = false,
    int limit = 50,
  }) async {
    final uri = _uri('/api/notifications').replace(queryParameters: {
      if (unreadOnly) 'unread': '1',
      'limit': '$limit',
    });
    final map = _body(await _http.get(uri, headers: _headers))
        as Map<String, dynamic>;
    return (
      unread: (map['unread'] as num?)?.toInt() ?? 0,
      items: [
        for (final n in (map['notifications'] as List? ?? const []))
          AppNotification.fromJson(n as Map<String, dynamic>),
      ],
    );
  }

  Future<void> markNotificationRead(String id) async {
    _body(await _http.post(
      _uri('/api/notifications/$id/read'),
      headers: _headers,
    ));
  }

  Future<void> markAllNotificationsRead() async {
    _body(await _http.post(
      _uri('/api/notifications/read-all'),
      headers: _headers,
    ));
  }

  /// Asks a book's owner for permission to edit it.
  ///
  /// Grants nothing: it puts a message in the owner's notifications, and they
  /// answer it by making a share. Throws [ServerException] with a 400 when this
  /// account can already edit the book — which is the honest answer to a button
  /// the app offers without knowing the answer in advance.
  Future<void> requestWriteAccess(String bookId, {String? note}) async {
    _body(await _http.post(
      _uri('/api/shares/request'),
      headers: _headers,
      body: jsonEncode({
        'book_id': bookId,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      }),
    ));
  }

  /// Borrow requests (plan 5 #49). [direction] is 'incoming' (to answer) or
  /// 'outgoing' (asked for).
  Future<List<BorrowRequest>> listBorrowRequests({
    String direction = 'incoming',
    String? status,
  }) async {
    final query = {'direction': direction};
    if (status != null) query['status'] = status;
    final uri = _uri('/api/borrow-requests').replace(queryParameters: query);
    final res = await _http.get(uri, headers: _headers);
    final body = _body(res) as List? ?? const [];
    return [
      for (final r in body) BorrowRequest.fromJson(r as Map<String, dynamic>),
    ];
  }

  Future<BorrowRequest> requestToBorrow({
    required String bookId,
    String? copyId,
    String? note,
  }) async {
    final res = await _http.post(
      _uri('/api/borrow-requests'),
      headers: {..._headers, 'content-type': 'application/json'},
      body: jsonEncode({
        'book_id': bookId,
        'copy_id': ?copyId,
        if (note != null && note.isNotEmpty) 'note': note,
      }),
    );
    return BorrowRequest.fromJson(_body(res) as Map<String, dynamic>);
  }

  /// Approve, decline or cancel. An approval creates the loan server-side.
  Future<BorrowRequest> decideBorrowRequest(
    String id, {
    required String status,
    String? reply,
    DateTime? dueAt,
  }) async {
    final res = await _http.post(
      _uri('/api/borrow-requests/$id/decide'),
      headers: {..._headers, 'content-type': 'application/json'},
      body: jsonEncode({
        'status': status,
        if (reply != null && reply.isNotEmpty) 'reply': reply,
        if (dueAt != null)
          'due_at': '${dueAt.year}-${dueAt.month.toString().padLeft(2, '0')}-'
              '${dueAt.day.toString().padLeft(2, '0')} 00:00:00',
      }),
    );
    return BorrowRequest.fromJson(_body(res) as Map<String, dynamic>);
  }

  /// Rooms this account can see: its own, plus any shared with it (plan 5 #47).
  Future<List<ServerLayout>> listLayouts() async {
    final res = await _http.get(_uri('/api/layouts'), headers: _headers);
    final body = _body(res) as List? ?? const [];
    return [
      for (final l in body) ServerLayout.fromJson(l as Map<String, dynamic>),
    ];
  }

  /// One room, document included.
  Future<ServerLayout> fetchLayout(String id) async {
    final res = await _http.get(_uri('/api/layouts/$id'), headers: _headers);
    return ServerLayout.fromJson(_body(res) as Map<String, dynamic>);
  }

  /// Takes a resource back off the server (next features #8).
  ///
  /// `resource` is one of `copies`, `loans`, `copy-photos`, `annotations`,
  /// `sessions`. Scoped to this account server-side — see `unpublish.rs` — so
  /// it can never reach another member's rows. Returns how many were removed.
  Future<int> forgetMine(String resource) async {
    final res = await _http.delete(
      _uri('/api/mine/$resource'),
      headers: _headers,
    );
    final body = _body(res) as Map<String, dynamic>;
    return (body['deleted'] as num?)?.toInt() ?? 0;
  }

  /// Titles for the books a published room mentions (next features #9).
  ///
  /// The room document is geometry only — deliberately, so publishing a room
  /// doesn't publish your catalogue — so a viewer that wants to label the
  /// spines has to ask. Returns `{book_id: title}`; ids the caller can't see
  /// are simply absent, which the viewer draws as an unnamed book rather than
  /// a gap.
  Future<Map<String, String>> fetchLayoutBookTitles(String id) async {
    final res = await _http.get(
      _uri('/api/layouts/$id/books'),
      headers: _headers,
    );
    final body = _body(res) as List? ?? const [];
    return {
      for (final b in body)
        if (b is Map && b['book_id'] is String)
          b['book_id'] as String: (b['title'] as String?) ?? 'Untitled',
    };
  }

  /// Publishes a room whole.
  ///
  /// [baseRevision] is the revision this device last saw; the server answers
  /// **409** if someone else published since, which surfaces as a
  /// [ServerException] with `statusCode == 409` for the caller to turn into a
  /// question rather than an overwrite.
  Future<ServerLayout> publishLayout({
    required String id,
    required String name,
    required int baseRevision,
    required Map<String, dynamic> doc,
  }) async {
    final res = await _http.put(
      _uri('/api/layouts/$id'),
      headers: {..._headers, 'content-type': 'application/json'},
      body: jsonEncode({
        'name': name,
        'base_revision': baseRevision,
        'doc': doc,
      }),
    );
    return ServerLayout.fromJson(_body(res) as Map<String, dynamic>);
  }

  Future<void> deleteLayout(String id) async {
    final res = await _http.delete(_uri('/api/layouts/$id'), headers: _headers);
    _body(res);
  }

  /// Starts a password reset (plan 5 #31).
  ///
  /// Unauthenticated, and the server answers the same whether or not the
  /// address exists — so the app must not phrase the result as confirmation
  /// that an account was found.
  Future<void> forgotPassword(String email) async {
    final res = await _http.post(
      _uri('/api/auth/forgot'),
      headers: const {'content-type': 'application/json'},
      body: jsonEncode({'email': email}),
    );
    _body(res);
  }

  /// Searches inside book *contents* (plan 5 #32).
  ///
  /// Only meaningful when the server advertises `content_search`; without the
  /// index it answers 400, which surfaces as a [ServerException] the caller
  /// turns into "this server doesn't do that" rather than an error.
  Future<List<ContentHit>> searchContents(String query, {int limit = 30}) async {
    final uri = _uri('/api/search').replace(
      queryParameters: {'q': query, 'limit': '$limit'},
    );
    final res = await _http.get(uri, headers: _headers);
    final body = _body(res);
    final hits = (body is Map ? body['hits'] as List? : null) ?? const [];
    return [
      for (final h in hits) ContentHit.fromJson(h as Map<String, dynamic>),
    ];
  }

  /// Invalidates the current session server-side. Best-effort: the caller still
  /// clears local credentials even if this fails (e.g. offline).
  Future<void> logout() async {
    final res = await _http.post(_uri('/api/auth/logout'), headers: _headers);
    _body(res);
  }

  /// The visible library (owned + shared) plus the server's clock, as the
  /// delta-pull envelope `{ server_now, books }`. Always sends `cursor` (empty
  /// for a first/full pull) so the server includes `server_now`; a non-empty
  /// [cursor] asks for only rows changed since it. Falls back gracefully to a
  /// bare array (server_now null) from a server that predates the cursor.
  Future<({String? serverNow, List<ServerBook> books})> listBooks({
    String? cursor,
  }) async {
    // `audio=1`: this app plays audiobooks, so the server includes their
    // parts in `files`. A server from before 1.5 ignores the parameter.
    final uri = _uri(
      '/api/books',
    ).replace(queryParameters: {'cursor': cursor ?? '', 'audio': '1'});
    final res = await _http.get(uri, headers: _headers);
    final body = _body(res);
    final list = (body is Map ? body['books'] as List? : body as List?) ?? const [];
    return (
      serverNow: body is Map ? body['server_now'] as String? : null,
      books: [
        for (final b in list) ServerBook.fromJson(b as Map<String, dynamic>),
      ],
    );
  }

  /// The book's cover bytes and its ETag. Pass the previously stored [etag] to
  /// let the server answer `304 Not Modified` for an unchanged cover — then
  /// [bytes] is null and the caller keeps what it has. [bytes] is also null when
  /// the book has no cover (404). Throws on other errors.
  Future<({Uint8List? bytes, String? etag})> downloadCover(
    String bookId, {
    String? etag,
  }) async {
    final headers = {
      ..._headers,
      'if-none-match': ?etag,
    };
    final res = await _http.get(
      _uri('/api/books/$bookId/cover'),
      headers: headers,
    );
    if (res.statusCode == 304) return (bytes: null, etag: etag);
    if (res.statusCode == 404) return (bytes: null, etag: null);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return (bytes: res.bodyBytes, etag: res.headers['etag']);
    }
    throw ServerException(
      'Cover download failed (HTTP ${res.statusCode})',
      statusCode: res.statusCode,
    );
  }

  /// The JSON body [pushBook] and [pushBooksBatch] both send for one book —
  /// factored out so the two can't drift on field names/shape.
  Map<String, dynamic> _bookPushJson({
    required String title,
    String? subtitle,
    String? description,
    String? isbn,
    String? publisher,
    int? publishedYear,
    int? pageCount,
    String? spineStyle,
    DateTime? updatedAt,
    List<String>? authors,
    List<String>? genres,
    String? series,
    double? seriesIndex,
    String? language,
  }) => {
    'title': title,
    'subtitle': subtitle,
    'description': description,
    'isbn': isbn,
    'publisher': publisher,
    'published_year': publishedYear,
    'page_count': pageCount,
    'spine_style': spineStyle,
    'updated_at': ?formatServerTime(updatedAt),
    // Sent as arrays so the server replaces the joins; omitted (not null)
    // when the caller has nothing to say, to leave server joins untouched.
    'authors': ?authors,
    'genres': ?genres,
    // Series by *name* (plan 5 #17), same convention: omitted means "nothing to
    // say"; an empty string clears the membership.
    'series': ?series,
    'series_index': ?seriesIndex,
    // Left out when nobody has said; '' is "none, on purpose".
    'language': ?language,
  };

  /// Upsert a book at [id] (create or update). Used to push local books up.
  /// [updatedAt] is the local row's sync clock; the server only overwrites an
  /// existing row when this is strictly newer than its stored timestamp
  /// (last-write-wins), so a stale push can't clobber a fresher remote edit.
  Future<void> pushBook({
    required String id,
    required String title,
    String? subtitle,
    String? description,
    String? isbn,
    String? publisher,
    int? publishedYear,
    int? pageCount,
    String? spineStyle,
    DateTime? updatedAt,
    List<String>? authors,
    List<String>? genres,
    String? series,
    double? seriesIndex,
    String? language,
  }) async {
    final res = await _http.put(
      _uri('/api/books/$id'),
      headers: _headers,
      body: jsonEncode(_bookPushJson(
        title: title,
        subtitle: subtitle,
        description: description,
        isbn: isbn,
        publisher: publisher,
        publishedYear: publishedYear,
        pageCount: pageCount,
        spineStyle: spineStyle,
        updatedAt: updatedAt,
        authors: authors,
        genres: genres,
        series: series,
        seriesIndex: seriesIndex,
        language: language,
      )),
    );
    _body(res);
  }

  /// Batch sibling of [pushBook] (plan 5 #7): several books' metadata in one
  /// request, each with its own outcome, so a first sync of a large library
  /// isn't one HTTPS round trip per book. Only call this when the server
  /// advertises `batch_push` (see [Capabilities.hasFeature]) — an older
  /// server 404s on this route, and the caller should fall back to
  /// per-book [pushBook] instead of treating that as this batch's failure.
  Future<Map<String, BatchPushResult>> pushBooksBatch(
    List<BookPushItem> items,
  ) async {
    final res = await _http.post(
      _uri('/api/books:batch'),
      headers: _headers,
      body: jsonEncode({
        'books': [
          for (final it in items)
            {
              'id': it.id,
              ..._bookPushJson(
                title: it.title,
                subtitle: it.subtitle,
                description: it.description,
                isbn: it.isbn,
                publisher: it.publisher,
                publishedYear: it.publishedYear,
                pageCount: it.pageCount,
                spineStyle: it.spineStyle,
                updatedAt: it.updatedAt,
                authors: it.authors,
                genres: it.genres,
                series: it.series,
                seriesIndex: it.seriesIndex,
                language: it.language,
              ),
            },
        ],
      }),
    );
    final body = _body(res) as Map<String, dynamic>;
    return {
      for (final r in body['results'] as List)
        (r as Map<String, dynamic>)['id'] as String: BatchPushResult.fromJson(r),
    };
  }

  /// Ids the server has tombstoned, so a pull can delete them locally. A
  /// non-empty [since] cursor narrows to tombstones at or after it; [kind]
  /// ('book', 'shelf', ...) narrows to just that entity type — omitted, this
  /// returns every kind (what a server predating [kind] always did; this
  /// client just reads `book_id` regardless, see plan 5 #4's deletion.kind).
  Future<List<String>> listDeletions({String? since, String? kind}) async {
    final params = {
      if (since != null && since.isNotEmpty) 'since': since,
      'kind': ?kind,
    };
    final uri = params.isEmpty
        ? _uri('/api/deletions')
        : _uri('/api/deletions').replace(queryParameters: params);
    final res = await _http.get(uri, headers: _headers);
    return [
      for (final d in _body(res) as List) (d as Map<String, dynamic>)['book_id'] as String,
    ];
  }

  /// Opens the live change-hint stream (plan 5 #8), decoded to lines.
  ///
  /// Takes the [http.Client] rather than using the shared one: an SSE response
  /// is held open indefinitely, and closing it is how the caller cancels — a
  /// shared client would have to stay alive for every other request too.
  Future<Stream<String>> openEventStream(http.Client httpClient) async {
    final request = http.Request('GET', _uri('/api/events'))
      ..headers.addAll({..._headers, 'accept': 'text/event-stream'});
    final response = await httpClient.send(request);
    if (response.statusCode != 200) {
      throw ServerException(
        'event stream unavailable (${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
    return response.stream.transform(utf8.decoder).transform(const LineSplitter());
  }

  // ---- send to a device (plan 5 #53) --------------------------------------

  /// The caller's saved destination addresses.
  Future<List<SendTarget>> sendTargets() async {
    final res = await _http.get(_uri('/api/send-targets'), headers: _headers);
    return [
      for (final t in _body(res) as List)
        SendTarget.fromJson(t as Map<String, dynamic>),
    ];
  }

  /// Replaces the whole saved list.
  Future<List<SendTarget>> setSendTargets(List<SendTarget> targets) async {
    final res = await _http.put(
      _uri('/api/send-targets'),
      headers: {..._headers, 'content-type': 'application/json'},
      body: jsonEncode([for (final t in targets) t.toJson()]),
    );
    return [
      for (final t in _body(res) as List)
        SendTarget.fromJson(t as Map<String, dynamic>),
    ];
  }

  /// Emails one of a book's files to an e-reader. [to] is a literal address;
  /// [label] picks one of the saved targets instead.
  Future<String> sendBookToDevice(
    String bookId, {
    required String fileId,
    String? to,
    String? label,
  }) async {
    final res = await _http.post(
      _uri('/api/books/$bookId/send'),
      headers: {..._headers, 'content-type': 'application/json'},
      body: jsonEncode({
        'file_id': fileId,
        // Null-aware values: an absent field lets the server fall back to the
        // other way of naming the destination.
        'to': ?to,
        'label': ?label,
      }),
    );
    final body = _body(res) as Map<String, dynamic>;
    return body['sent_to'] as String? ?? '';
  }

  /// Delete a book on the server (used to propagate a local delete up).
  Future<void> deleteBook(String id) async {
    final res = await _http.delete(_uri('/api/books/$id'), headers: _headers);
    _body(res);
  }

  /// Upload (replace) a book's cover image.
  /// Uploads [bytes] as the book's cover. Returns the ETag a `GET` of the
  /// cover will now carry — the SHA-256 of the bytes, quoted — or null from a
  /// server that predates content-hash cover ETags (performance round #4).
  Future<String?> uploadCover(
    String bookId,
    Uint8List bytes, {
    String contentType = 'image/jpeg',
  }) async {
    final res = await _http.put(
      _uri('/api/books/$bookId/cover'),
      headers: {'content-type': contentType, 'authorization': ?_bearer},
      body: bytes,
    );
    final body = _body(res);
    return body is Map<String, dynamic> ? body['etag'] as String? : null;
  }

  // ---- book files ---------------------------------------------------------

  Future<List<ServerFile>> listFiles(String bookId) async {
    final res = await _http.get(
      _uri('/api/books/$bookId/files'),
      headers: _headers,
    );
    return [
      for (final f in _body(res) as List)
        ServerFile.fromJson(f as Map<String, dynamic>),
    ];
  }

  /// Streams a book file to [dest] by its server id, without holding the whole
  /// file in memory. If [dest] already holds a partial download, resumes from
  /// where it left off with a `Range` request; the server answers `206` (append)
  /// or `200` (start over). Book files are content-addressed and immutable, so a
  /// resume can't stitch together bytes from two different files.
  ///
  /// For on-demand audio (docs/AUDIOBOOKS.md §6), which can be hundreds of MB:
  ///
  /// - [sha256], when given, goes out as `If-Range`, so a partial file of some
  ///   other blob is answered with the whole file rather than glued to it.
  /// - [onProgress] is told the bytes now in [dest] and the file's full size
  ///   (null when the server does not say).
  /// - [cancel] stops the transfer between two chunks, keeping what has
  ///   arrived so the next call resumes it; the call then throws
  ///   [TransferCancelled].
  ///
  /// A `416` to a resume means [dest] already holds the whole file (or more);
  /// it is left as it is and the caller's hash check decides.
  Future<void> downloadFileTo(
    String fileId,
    File dest, {
    String? sha256,
    void Function(int received, int? total)? onProgress,
    TransferCancel? cancel,
  }) async {
    final existing = await dest.exists() ? await dest.length() : 0;
    final req = http.Request('GET', _uri('/api/files/$fileId'));
    final auth = _bearer;
    if (auth != null) req.headers['authorization'] = auth;
    if (existing > 0) {
      req.headers['range'] = 'bytes=$existing-';
      if (sha256 != null) req.headers['if-range'] = '"$sha256"';
    }
    final res = await _http.send(req);
    if (res.statusCode == 416 && existing > 0) {
      await res.stream.drain<void>();
      return;
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      await res.stream.drain<void>().catchError((_) {});
      throw ServerException(
        'File download failed (HTTP ${res.statusCode})',
        statusCode: res.statusCode,
      );
    }
    // 206 continues the existing file; anything else (200) is a full body, so
    // overwrite from the start.
    final resumed = res.statusCode == 206;
    var received = resumed ? existing : 0;
    final length = res.contentLength;
    final total = length == null ? null : received + length;
    onProgress?.call(received, total);
    final out = await dest.open(mode: resumed ? FileMode.append : FileMode.write);
    try {
      // `await for` holds the next chunk back until this one is on disk, so a
      // fast network cannot pile a whole file up in memory; leaving the loop
      // (cancelled, or an error) cancels the response stream.
      await for (final chunk in res.stream) {
        if (cancel?.isCancelled ?? false) throw const TransferCancelled();
        await out.writeFrom(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await out.flush();
    } finally {
      await out.close();
    }
  }

  /// Streams [source] up as a book file. [format] (e.g. 'pdf') sets the stored
  /// extension.
  ///
  /// An audio part also sends its [durationMs], [track], [label] and
  /// [narrator] (docs/AUDIOBOOKS.md §3): the server never parses audio, and
  /// once the blob is content-addressed the file name that ordered the parts
  /// is gone.
  Future<void> uploadFileFrom(
    String bookId,
    File source, {
    required String format,
    int? durationMs,
    int? track,
    String? label,
    String? narrator,
  }) async {
    final mime = switch (format) {
      'pdf' => 'application/pdf',
      'epub' => 'application/epub+zip',
      'm4b' || 'm4a' => 'audio/mp4',
      'mp3' => 'audio/mpeg',
      _ => 'application/octet-stream',
    };
    final uri = _uri('/api/books/$bookId/files').replace(queryParameters: {
      'filename': 'book.$format',
      'duration_ms': ?durationMs?.toString(),
      'track': ?track?.toString(),
      'label': ?label,
      'narrator': ?narrator,
    });
    final req =
        http.StreamedRequest('POST', uri)
          ..contentLength = await source.length()
          ..headers['content-type'] = mime;
    final auth = _bearer;
    if (auth != null) req.headers['authorization'] = auth;
    source.openRead().listen(
      req.sink.add,
      onError: req.sink.addError,
      onDone: req.sink.close,
      cancelOnError: true,
    );
    final res = await http.Response.fromStream(await _http.send(req));
    _body(res);
  }

  // ---- shelves (plan 5 #4) -------------------------------------------------

  /// The visible shelves (owned + all-scope shared) plus the server's clock,
  /// as the delta-pull envelope `{ server_now, shelves }` — same cursor
  /// convention as [listBooks], minus that method's bare-array fallback:
  /// `/api/shelves` has no pre-cursor history to be backward compatible with,
  /// so a server that has this endpoint at all always sends the envelope.
  ///
  /// `smart=1`: this app fills smart shelves, so the server includes yours.
  /// One from before migration 0049 has none and ignores the parameter.
  Future<({String? serverNow, List<ServerShelf> shelves})> listShelves({
    String? cursor,
  }) async {
    final uri = _uri(
      '/api/shelves',
    ).replace(queryParameters: {'cursor': cursor ?? '', 'smart': '1'});
    final res = await _http.get(uri, headers: _headers);
    final map = _body(res) as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      shelves: [
        for (final s in map['shelves'] as List)
          ServerShelf.fromJson(s as Map<String, dynamic>),
      ],
    );
  }

  /// Upsert a shelf at [id] (create or update), replacing its membership
  /// wholesale with [bookIds] in that exact order — same LWW convention as
  /// [pushBook].
  Future<void> pushShelf({
    required String id,
    required String name,
    required int sortOrder,
    required List<String> bookIds,
    DateTime? updatedAt,
    bool personal = false,
    String? rules,
  }) async {
    final res = await _http.put(
      _uri('/api/shelves/$id'),
      headers: _headers,
      body: jsonEncode({
        'name': name,
        'sort_order': sortOrder,
        'book_ids': bookIds,
        'updated_at': ?formatServerTime(updatedAt),
        // A server older than migration 0029 ignores this and keeps the shelf
        // public, which is the only thing it can do.
        'personal': personal,
        // Null is sent, not left out: it says the shelf is filled by hand,
        // where saying nothing says "I don't know about rules".
        'rules': rules,
      }),
    );
    _body(res);
  }

  /// Delete a shelf on the server (used to propagate a local delete up).
  Future<void> deleteShelf(String id) async {
    final res = await _http.delete(_uri('/api/shelves/$id'), headers: _headers);
    _body(res);
  }

  // ---- physical copies (plan 5 #4) -----------------------------------------

  /// The visible copies (of owned + shared books) plus the server's clock, as
  /// the delta-pull envelope `{ server_now, copies }` — same cursor
  /// convention as [listShelves]: no pre-cursor history, so always the
  /// envelope shape.
  Future<({String? serverNow, List<ServerCopy> copies})> listCopies({
    String? cursor,
  }) async {
    final uri = _uri(
      '/api/copies',
    ).replace(queryParameters: {'cursor': cursor ?? ''});
    final res = await _http.get(uri, headers: _headers);
    final map = _body(res) as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      copies: [
        for (final c in map['copies'] as List)
          ServerCopy.fromJson(c as Map<String, dynamic>),
      ],
    );
  }

  /// Upsert a copy at [id] (create or update) — same LWW convention as
  /// [pushBook]/[pushShelf]. [bookId] is only meaningful at creation; the
  /// server rejects a push that tries to move an existing copy to a
  /// different book.
  Future<void> pushCopy({
    required String id,
    required String bookId,
    String? location,
    String? condition,
    String? notes,
    DateTime? updatedAt,
  }) async {
    final res = await _http.put(
      _uri('/api/copies/$id'),
      headers: _headers,
      body: jsonEncode({
        'book_id': bookId,
        'location': location,
        'condition': condition,
        'notes': notes,
        'updated_at': ?formatServerTime(updatedAt),
      }),
    );
    _body(res);
  }

  /// Delete a copy on the server (used to propagate a local delete up).
  Future<void> deleteCopy(String id) async {
    final res = await _http.delete(_uri('/api/copies/$id'), headers: _headers);
    _body(res);
  }

  // ---- loans (plan 5 #4) ----------------------------------------------------

  /// The visible loans (of owned + shared copies) plus the server's clock, as
  /// the delta-pull envelope `{ server_now, loans }` — same cursor convention
  /// as [listCopies].
  Future<({String? serverNow, List<ServerLoan> loans})> listLoans({
    String? cursor,
  }) async {
    final uri = _uri(
      '/api/loans',
    ).replace(queryParameters: {'cursor': cursor ?? ''});
    final res = await _http.get(uri, headers: _headers);
    final map = _body(res) as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      loans: [
        for (final l in map['loans'] as List)
          ServerLoan.fromJson(l as Map<String, dynamic>),
      ],
    );
  }

  /// Upsert a loan at [id] (create or update) — same LWW convention as
  /// [pushCopy]. [copyId]/[loanedAt] are only meaningful at creation; the
  /// server rejects a push that tries to move an existing loan to a
  /// different copy.
  Future<void> pushLoan({
    required String id,
    required String copyId,
    required String borrower,
    required DateTime loanedAt,
    DateTime? returnedAt,
    DateTime? updatedAt,
    DateTime? dueAt,
    String? borrowerContact,
    String? notes,
    DateTime? reminderSentAt,
    bool remind = true,
  }) async {
    final res = await _http.put(
      _uri('/api/loans/$id'),
      headers: _headers,
      body: jsonEncode({
        'copy_id': copyId,
        'borrower': borrower,
        'loaned_at': formatServerTime(loanedAt),
        'returned_at': ?formatServerTime(returnedAt),
        'updated_at': ?formatServerTime(updatedAt),
        // Due dates, contacts and notes (plan 5 #27). Sent as explicit nulls,
        // not omitted: clearing a due date is a real edit, and omitting the
        // field would leave a stale date on the server forever.
        'due_at': formatServerTime(dueAt),
        'borrower_contact': borrowerContact,
        'notes': notes,
        'reminder_sent_at': formatServerTime(reminderSentAt),
        'remind': remind,
      }),
    );
    _body(res);
  }

  /// Delete a loan on the server. No app code path calls this today (a loan
  /// is removed only via its copy's cascade), but it's exposed for parity
  /// with the other synced entities' `delete*` methods.
  Future<void> deleteLoan(String id) async {
    final res = await _http.delete(_uri('/api/loans/$id'), headers: _headers);
    _body(res);
  }

  // ---- copy photos (plan 6 #4) --------------------------------------------
  //
  // Library data, so the split is the same as a book and its file: a row with
  // the caption, and the bytes separately. A metadata push then doesn't carry
  // megabytes, and a failed transfer doesn't lose the caption.

  Future<({String? serverNow, List<ServerCopyPhoto> entries})> listCopyPhotos({
    String? cursor,
  }) async {
    final uri = _uri('/api/copy-photos')
        .replace(queryParameters: {'cursor': cursor ?? ''});
    final map = _body(await _http.get(uri, headers: _headers))
        as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      entries: [
        for (final e in (map['photos'] as List? ?? []))
          ServerCopyPhoto.fromJson(e as Map<String, dynamic>),
      ],
    );
  }

  Future<void> pushCopyPhoto({
    required String id,
    required String copyId,
    String? caption,
    DateTime? takenAt,
    DateTime? updatedAt,
  }) async {
    _body(await _http.put(
      _uri('/api/copy-photos/$id'),
      headers: _headers,
      body: jsonEncode({
        'copy_id': copyId,
        'caption': caption,
        'taken_at': formatServerTime(takenAt),
        'updated_at': formatServerTime(updatedAt),
      }),
    ));
  }

  Future<void> deleteCopyPhoto(String id) async {
    _body(await _http.delete(_uri('/api/copy-photos/$id'), headers: _headers));
  }

  Future<void> uploadCopyPhotoImage(String id, Uint8List bytes) async {
    _body(await _http.put(
      _uri('/api/copy-photos/$id/image'),
      headers: {..._headers, 'content-type': 'application/octet-stream'},
      body: bytes,
    ));
  }

  /// The photo's bytes, or null when the server has the row but not the image
  /// yet — the two are uploaded separately, so that gap is normal.
  Future<Uint8List?> downloadCopyPhotoImage(String id) async {
    final res =
        await _http.get(_uri('/api/copy-photos/$id/image'), headers: _headers);
    if (res.statusCode == 404) return null;
    if (res.statusCode >= 400) _body(res);
    return res.bodyBytes;
  }

  // ---- personal data ------------------------------------------------------
  //
  // Annotations, sittings, private notes and the profile. Every one of these is
  // scoped server-side to the caller's account, so none of them takes a user
  // id: asking for someone else's is not something the API allows a client to
  // express.

  Future<({String? serverNow, List<ServerAnnotation> entries})> listAnnotations({
    String? cursor,
  }) async {
    final uri = _uri('/api/annotations')
        .replace(queryParameters: {'cursor': cursor ?? ''});
    final map = _body(await _http.get(uri, headers: _headers))
        as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      entries: [
        for (final e in (map['entries'] as List? ?? []))
          ServerAnnotation.fromJson(e as Map<String, dynamic>),
      ],
    );
  }

  /// Annotation ids this account deleted, so a device stops showing them
  /// instead of pushing them back. Its own endpoint rather than the shared
  /// `/deletions` list — see `personal.rs`.
  Future<({String? serverNow, List<({String id, DateTime? deletedAt})> entries})>
      listAnnotationDeletions({String? cursor}) async {
    final uri = _uri('/api/annotations/deletions')
        .replace(queryParameters: {'cursor': cursor ?? ''});
    final map = _body(await _http.get(uri, headers: _headers))
        as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      entries: [
        for (final e in (map['entries'] as List? ?? []))
          (
            id: (e as Map<String, dynamic>)['id'] as String,
            deletedAt: ServerBook._parseServerTime(e['deleted_at'] as String?),
          ),
      ],
    );
  }

  Future<void> pushAnnotation({
    required String id,
    required String bookId,
    required String kind,
    int? page,
    int? chapter,
    String? locator,
    String? quotedText,
    String? note,
    int? color,
    String? ink,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) async {
    final res = await _http.put(
      _uri('/api/annotations/$id'),
      headers: _headers,
      body: jsonEncode({
        'book_id': bookId,
        'kind': kind,
        // Explicit nulls, not omissions: clearing a note or a colour is a real
        // edit, and an omitted field would leave the old value on the server.
        'page': page,
        'chapter': chapter,
        'locator': locator,
        'quoted_text': quotedText,
        'note': note,
        'color': color,
        'ink': ink,
        'created_at': formatServerTime(createdAt),
        'updated_at': formatServerTime(updatedAt),
      }),
    );
    _body(res);
  }

  Future<void> deleteAnnotation(String id) async {
    _body(await _http.delete(_uri('/api/annotations/$id'), headers: _headers));
  }

  Future<({String? serverNow, List<ServerSession> entries})> listSessions({
    String? cursor,
  }) async {
    final uri =
        _uri('/api/sessions').replace(queryParameters: {
      'cursor': cursor ?? '',
      // This app knows listening sittings. A server before migration 0044
      // ignores the parameter and sends reading sittings only.
      'kinds': 'read,listen',
    });
    final map = _body(await _http.get(uri, headers: _headers))
        as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      entries: [
        for (final e in (map['entries'] as List? ?? []))
          ServerSession.fromJson(e as Map<String, dynamic>),
      ],
    );
  }

  Future<void> pushSession({
    required String id,
    required String bookId,
    required DateTime startedAt,
    required DateTime endedAt,
    int? startPage,
    int? endPage,
    String? deviceId,
    String? deviceLabel,
    String kind = 'read',
    int? startSecond,
    int? endSecond,
  }) async {
    final res = await _http.put(
      _uri('/api/sessions/$id'),
      headers: _headers,
      body: jsonEncode({
        'book_id': bookId,
        'started_at': formatServerTime(startedAt),
        'ended_at': formatServerTime(endedAt),
        'start_page': startPage,
        'end_page': endPage,
        'device_id': deviceId,
        'device_label': deviceLabel,
        'kind': kind,
        'start_second': startSecond,
        'end_second': endSecond,
      }),
    );
    _body(res);
  }

  Future<({String? serverNow, List<({String bookId, String note, DateTime? updatedAt})> entries})>
      listBookNotes({String? cursor}) async {
    final uri =
        _uri('/api/notes').replace(queryParameters: {'cursor': cursor ?? ''});
    final map = _body(await _http.get(uri, headers: _headers))
        as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      entries: [
        for (final e in (map['entries'] as List? ?? []))
          (
            bookId: (e as Map<String, dynamic>)['book_id'] as String,
            note: e['note'] as String? ?? '',
            updatedAt: ServerBook._parseServerTime(e['updated_at'] as String?),
          ),
      ],
    );
  }

  Future<void> pushBookNote({
    required String bookId,
    required String note,
    DateTime? updatedAt,
  }) async {
    final res = await _http.put(
      _uri('/api/notes/$bookId'),
      headers: _headers,
      body: jsonEncode({
        'note': note,
        'updated_at': formatServerTime(updatedAt),
      }),
    );
    _body(res);
  }

  // ---- reading status ------------------------------------------------------
  //
  // Personal, like the note above: a shared library holds each reader's own
  // "finished". Server migration 0034 and `Books.statusUpdatedAt` say why it is
  // here rather than on the book.

  Future<({String? serverNow, List<RemoteBookStatus> entries})>
      listBookStatuses({String? cursor}) async {
    final uri =
        _uri('/api/statuses').replace(queryParameters: {'cursor': cursor ?? ''});
    final map =
        _body(await _http.get(uri, headers: _headers)) as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      entries: [
        for (final e in (map['entries'] as List? ?? []))
          RemoteBookStatus.fromJson(e as Map<String, dynamic>),
      ],
    );
  }

  /// Sends this device's status for [bookId] and returns what the server holds
  /// afterwards — its merge of this push with what it had, which is not always
  /// what was sent (see `mergeStatus`). Null when the answer carries no row,
  /// as a server's error-free but empty reply might.
  ///
  /// Each half carries its own clock. A null [ratingUpdatedAt] means this
  /// device has never rated the book, and the push says nothing about the
  /// rating — so it cannot clear one set elsewhere. A null [updatedAt] (only a
  /// rating ever changed here) is sent as the epoch, the oldest clock there
  /// is: the server would otherwise stamp it "now" and this device's "unread"
  /// would become the newest status there is.
  Future<RemoteBookStatus?> pushBookStatus({
    required String bookId,
    required String status,
    DateTime? startedAt,
    DateTime? finishedAt,
    int readCount = 0,
    bool inferred = false,
    DateTime? updatedAt,
    int? rating,
    DateTime? ratingUpdatedAt,
  }) async {
    final res = await _http.put(
      _uri('/api/statuses/$bookId'),
      headers: _headers,
      body: jsonEncode({
        'status': status,
        'started_at': formatServerTime(startedAt),
        'finished_at': formatServerTime(finishedAt),
        'read_count': readCount,
        'inferred': inferred,
        'updated_at': formatServerTime(updatedAt) ?? '1970-01-01 00:00:00',
        'rating': rating,
        'rating_updated_at': formatServerTime(ratingUpdatedAt),
      }),
    );
    final body = _body(res);
    return body is Map<String, dynamic> && body['book_id'] is String
        ? RemoteBookStatus.fromJson(body)
        : null;
  }

  // ---- up next -------------------------------------------------------------

  Future<({String? serverNow, List<RemoteUpNext> entries})> listUpNext({
    String? cursor,
  }) async {
    final uri =
        _uri('/api/up-next').replace(queryParameters: {'cursor': cursor ?? ''});
    final map =
        _body(await _http.get(uri, headers: _headers)) as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      entries: [
        for (final e in (map['entries'] as List? ?? []))
          RemoteUpNext.fromJson(e as Map<String, dynamic>),
      ],
    );
  }

  /// Sends one place in the list and returns the row as it stands on the
  /// server, which is another device's if that one was changed later.
  Future<RemoteUpNext?> pushUpNext({
    required String bookId,
    required String position,
    required bool removed,
    required DateTime updatedAt,
  }) async {
    final body = _body(await _http.put(
      _uri('/api/up-next/$bookId'),
      headers: _headers,
      body: jsonEncode({
        'position': position,
        'removed': removed,
        'updated_at': formatServerTime(updatedAt),
      }),
    ));
    return body is Map<String, dynamic> && body['book_id'] is String
        ? RemoteUpNext.fromJson(body)
        : null;
  }

  // ---- profile -------------------------------------------------------------

  Future<({String displayName, bool hasAvatar, DateTime? updatedAt})>
      fetchProfile() async {
    final map = _body(await _http.get(_uri('/api/profile'), headers: _headers))
        as Map<String, dynamic>;
    return (
      displayName: map['display_name'] as String? ?? '',
      hasAvatar: map['has_avatar'] == true || map['has_avatar'] == 1,
      updatedAt: ServerBook._parseServerTime(map['profile_updated_at'] as String?),
    );
  }

  Future<void> pushDisplayName(String displayName) async {
    _body(await _http.put(
      _uri('/api/profile'),
      headers: _headers,
      body: jsonEncode({'display_name': displayName}),
    ));
  }

  /// The avatar bytes, or null when the account has none.
  Future<Uint8List?> fetchAvatar() async {
    final res = await _http.get(_uri('/api/profile/avatar'), headers: _headers);
    if (res.statusCode == 404) return null;
    if (res.statusCode >= 400) _body(res);
    return res.bodyBytes;
  }

  Future<void> pushAvatar(Uint8List bytes) async {
    final res = await _http.put(
      _uri('/api/profile/avatar'),
      headers: {..._headers, 'content-type': 'application/octet-stream'},
      body: bytes,
    );
    _body(res);
  }

  Future<void> deleteAvatar() async {
    _body(await _http.delete(_uri('/api/profile/avatar'), headers: _headers));
  }

  // ---- reading position (plan 5 #5) ----------------------------------------

  /// This account's reading positions across all its devices, as the delta-pull
  /// envelope `{ server_now, entries }` — same cursor convention as
  /// [listShelves]. The server only ever returns the caller's own rows.
  Future<({String? serverNow, List<ServerReadingPosition> entries})>
      listReadingPositions({String? cursor}) async {
    final uri = _uri(
      '/api/reading-progress',
    ).replace(queryParameters: {'cursor': cursor ?? ''});
    final res = await _http.get(uri, headers: _headers);
    final map = _body(res) as Map<String, dynamic>;
    return (
      serverNow: map['server_now'] as String?,
      entries: [
        for (final e in map['entries'] as List)
          ServerReadingPosition.fromJson(e as Map<String, dynamic>),
      ],
    );
  }

  /// Publish this device's position in [bookId]. Not an LWW push: the row is
  /// keyed by device, so this only ever overwrites what *this* device last
  /// said. [unit] must be `'page'` or `'chapter'` — what [page] counts.
  Future<void> pushReadingPosition(
    String bookId, {
    required String deviceId,
    String? deviceLabel,
    double? progress,
    int? page,
    String? unit,
    double? scroll,
    double? audioPosition,
    double? audioDuration,
    DateTime? updatedAt,
  }) async {
    final res = await _http.put(
      _uri('/api/reading-progress/$bookId'),
      headers: _headers,
      body: jsonEncode({
        'device_id': deviceId,
        'device_label': deviceLabel,
        'progress': progress,
        'page': page,
        'unit': unit,
        'scroll': scroll,
        // Seconds into the audio and its total (server migration 0043).
        // Omitted rather than null when there is none, so a server keeps the
        // last audio position this device sent; an older server ignores both.
        'audio_position': ?audioPosition,
        'audio_duration': ?audioDuration,
        'updated_at': ?formatServerTime(updatedAt),
      }),
    );
    _body(res);
  }

  /// Un-publish every position this device ever sent, for this account only.
  /// What the "Sync reading position" switch calls on its way off, so turning
  /// the feature off removes what turning it on published.
  Future<void> forgetReadingPositions(String deviceId) async {
    final uri = _uri(
      '/api/reading-progress',
    ).replace(queryParameters: {'device_id': deviceId});
    final res = await _http.delete(uri, headers: _headers);
    _body(res);
  }

  // ---- groups -------------------------------------------------------------

  Future<List<ServerGroup>> listGroups() async {
    final res = await _http.get(_uri('/api/groups'), headers: _headers);
    return [
      for (final g in _body(res) as List)
        ServerGroup.fromJson(g as Map<String, dynamic>),
    ];
  }

  Future<ServerGroup> createGroup(String name) async {
    final res = await _http.post(
      _uri('/api/groups'),
      headers: _headers,
      body: jsonEncode({'name': name}),
    );
    return ServerGroup.fromJson(_body(res) as Map<String, dynamic>);
  }

  Future<void> addBookToGroup(String groupId, String bookId) async {
    final res = await _http.post(
      _uri('/api/groups/$groupId/books'),
      headers: _headers,
      body: jsonEncode({'book_id': bookId}),
    );
    _body(res);
  }

  // ---- shares -------------------------------------------------------------

  Future<List<ServerShare>> listShares() async {
    final res = await _http.get(_uri('/api/shares'), headers: _headers);
    return [
      for (final s in _body(res) as List)
        ServerShare.fromJson(s as Map<String, dynamic>),
    ];
  }

  /// Grant [granteeEmail] access at [scope] ('all' | 'group' | 'book'); pass
  /// [scopeId] for group/book scopes.
  Future<void> createShare({
    required String scope,
    String? scopeId,
    required String granteeEmail,
    String permission = 'viewer',
  }) async {
    final res = await _http.post(
      _uri('/api/shares'),
      headers: _headers,
      body: jsonEncode({
        'scope': scope,
        'scope_id': ?scopeId,
        'grantee_email': granteeEmail,
        'permission': permission,
      }),
    );
    _body(res);
  }

  Future<void> deleteShare(String id) async {
    final res = await _http.delete(_uri('/api/shares/$id'), headers: _headers);
    _body(res);
  }

  // ---- public links -------------------------------------------------------

  Future<List<ServerLink>> listLinks() async {
    final res = await _http.get(_uri('/api/share-links'), headers: _headers);
    return [
      for (final l in _body(res) as List)
        ServerLink.fromJson(l as Map<String, dynamic>),
    ];
  }

  /// Mint a public link for [bookId]; returns the shareable URL (shown once).
  Future<String> createShareLink(String bookId, {int? expiresInDays}) async {
    final res = await _http.post(
      _uri('/api/share-links'),
      headers: _headers,
      body: jsonEncode({'book_id': bookId, 'expires_in_days': ?expiresInDays}),
    );
    return (_body(res) as Map<String, dynamic>)['url'] as String;
  }

  Future<void> deleteLink(String id) async {
    final res = await _http.delete(
      _uri('/api/share-links/$id'),
      headers: _headers,
    );
    _body(res);
  }
}

/// A shareable book group on the server.
class ServerGroup {
  ServerGroup({required this.id, required this.name, required this.bookCount});
  final String id;
  final String name;
  final int bookCount;
  factory ServerGroup.fromJson(Map<String, dynamic> j) => ServerGroup(
    id: j['id'] as String,
    name: j['name'] as String? ?? '',
    bookCount: j['book_count'] as int? ?? 0,
  );
}

/// A custom shelf from the server (plan 5 #4): metadata plus its membership
/// in explicit order.
class ServerShelf {
  ServerShelf({
    required this.id,
    required this.name,
    required this.sortOrder,
    required this.bookIds,
    this.updatedAt,
    this.ownerId,
    this.personal = false,
    this.rules,
    this.knowsRules = false,
  });

  final String id;
  final String name;
  final int sortOrder;
  final List<String> bookIds;
  final DateTime? updatedAt;

  /// Who made it. A server older than migration 0029 sends this already; it is
  /// what lets the app tell "someone else's shelf" from its own.
  final String? ownerId;

  /// The owner keeps this one to themselves. Only ever true for shelves this
  /// account owns — the server does not send other people's personal shelves
  /// at all — but it round-trips so the flag survives a pull and a push back.
  final bool personal;

  /// What fills a smart shelf (`SmartRules`), or null for one filled by hand —
  /// but only when [knowsRules]. A server older than migration 0049 has no such
  /// column, and its silence says nothing about the shelf.
  final String? rules;
  final bool knowsRules;

  factory ServerShelf.fromJson(Map<String, dynamic> j) => ServerShelf(
    id: j['id'] as String,
    name: j['name'] as String? ?? '',
    sortOrder: j['sort_order'] as int? ?? 0,
    bookIds: [for (final id in (j['book_ids'] as List? ?? const [])) id as String],
    updatedAt: ServerBook._parseServerTime(j['updated_at'] as String?),
    ownerId: j['owner_id'] as String?,
    // Absent on a server older than 0029, where every shelf is public.
    personal: j['personal'] as bool? ?? false,
    rules: j['rules'] as String?,
    knowsRules: j.containsKey('rules'),
  );
}

/// One thing that happened, addressed to this account.
class AppNotification {
  AppNotification({
    required this.id,
    required this.kind,
    required this.title,
    this.body,
    this.bookId,
    this.createdAt,
    this.readAt,
  });

  final String id;

  /// 'borrow.requested', 'borrow.approved', … An unrecognised kind is not an
  /// error: the server sends a title and body that already read as sentences,
  /// so a client that has never heard of a kind can still show it.
  final String kind;
  final String title;
  final String? body;

  /// The book it is about, when there is one — a way to get there from the
  /// message. Null once that book is deleted; the sentence outlives the link.
  final String? bookId;
  final DateTime? createdAt;
  final DateTime? readAt;

  bool get isRead => readAt != null;

  factory AppNotification.fromJson(Map<String, dynamic> j) => AppNotification(
        id: j['id'] as String,
        kind: j['kind'] as String? ?? '',
        title: j['title'] as String? ?? '',
        body: j['body'] as String?,
        bookId: j['book_id'] as String?,
        createdAt: ServerBook._parseServerTime(j['created_at'] as String?),
        readAt: ServerBook._parseServerTime(j['read_at'] as String?),
      );
}

/// One device's reading position in one book (plan 5 #5). Always this
/// account's own — the server never returns another user's row, so there is no
/// user field to carry.
/// A photo of a physical copy, as the server holds it.
class ServerCopyPhoto {
  ServerCopyPhoto({
    required this.id,
    required this.copyId,
    this.caption,
    this.takenAt,
    this.updatedAt,
  });

  factory ServerCopyPhoto.fromJson(Map<String, dynamic> json) => ServerCopyPhoto(
        id: json['id'] as String,
        copyId: json['copy_id'] as String,
        caption: json['caption'] as String?,
        takenAt: ServerBook._parseServerTime(json['taken_at'] as String?),
        updatedAt: ServerBook._parseServerTime(json['updated_at'] as String?),
      );

  final String id;
  final String copyId;
  final String? caption;
  final DateTime? takenAt;
  final DateTime? updatedAt;
}

/// One of the caller's annotations as the server holds it.
class ServerAnnotation {
  ServerAnnotation({
    required this.id,
    required this.bookId,
    required this.kind,
    this.page,
    this.chapter,
    this.locator,
    this.quotedText,
    this.note,
    this.color,
    this.ink,
    this.createdAt,
    this.updatedAt,
  });

  factory ServerAnnotation.fromJson(Map<String, dynamic> json) =>
      ServerAnnotation(
        id: json['id'] as String,
        bookId: json['book_id'] as String,
        kind: json['kind'] as String,
        page: (json['page'] as num?)?.toInt(),
        chapter: (json['chapter'] as num?)?.toInt(),
        locator: json['locator'] as String?,
        quotedText: json['quoted_text'] as String?,
        note: json['note'] as String?,
        color: (json['color'] as num?)?.toInt(),
        ink: json['ink'] as String?,
        createdAt: ServerBook._parseServerTime(json['created_at'] as String?),
        updatedAt: ServerBook._parseServerTime(json['updated_at'] as String?),
      );

  final String id;
  final String bookId;
  final String kind;
  final int? page;
  final int? chapter;
  final String? locator;
  final String? quotedText;
  final String? note;
  final int? color;

  /// The marks on the page, for `kind == 'ink'` — versioned JSON the server
  /// keeps verbatim (server migration 0036).
  final String? ink;

  final DateTime? createdAt;
  final DateTime? updatedAt;
}

/// One reading sitting as the server holds it. Immutable, so there is no
/// `updatedAt` to compare — only the id decides whether it is already known.
class ServerSession {
  ServerSession({
    required this.id,
    required this.bookId,
    required this.startedAt,
    required this.endedAt,
    this.startPage,
    this.endPage,
    this.deviceId,
    this.deviceLabel,
    this.kind = 'read',
    this.startSecond,
    this.endSecond,
  });

  factory ServerSession.fromJson(Map<String, dynamic> json) => ServerSession(
        id: json['id'] as String,
        bookId: json['book_id'] as String,
        startedAt: ServerBook._parseServerTime(json['started_at'] as String?) ?? DateTime.now(),
        endedAt: ServerBook._parseServerTime(json['ended_at'] as String?) ?? DateTime.now(),
        startPage: (json['start_page'] as num?)?.toInt(),
        endPage: (json['end_page'] as num?)?.toInt(),
        deviceId: json['device_id'] as String?,
        deviceLabel: json['device_label'] as String?,
        // A server from before migration 0044 sends none: a reading sitting.
        kind: (json['kind'] as String?) ?? 'read',
        startSecond: (json['start_second'] as num?)?.toInt(),
        endSecond: (json['end_second'] as num?)?.toInt(),
      );

  final String id;
  final String bookId;
  final DateTime startedAt;
  final DateTime endedAt;
  final int? startPage;
  final int? endPage;
  final String? deviceId;
  final String? deviceLabel;

  /// 'read' or 'listen'; `startSecond`/`endSecond` are the audio covered.
  final String kind;
  final int? startSecond;
  final int? endSecond;
}

class ServerReadingPosition {
  ServerReadingPosition({
    required this.bookId,
    required this.deviceId,
    this.deviceLabel,
    this.progress,
    this.page,
    this.unit,
    this.scroll,
    this.audioPosition,
    this.audioDuration,
    this.updatedAt,
  });

  final String bookId;
  final String deviceId;
  final String? deviceLabel;
  final double? progress;
  final int? page;

  /// What [page] counts: `'page'` (PDF) or `'chapter'` (EPUB). Travels with the
  /// row because another device may have read a different format.
  final String? unit;
  final double? scroll;

  /// Seconds into the book's audio on that device, and how long it makes the
  /// whole audiobook; null from a device that has not listened, or a server
  /// from before 1.5.
  final double? audioPosition;
  final double? audioDuration;
  final DateTime? updatedAt;

  factory ServerReadingPosition.fromJson(Map<String, dynamic> j) =>
      ServerReadingPosition(
        bookId: j['book_id'] as String,
        deviceId: j['device_id'] as String,
        deviceLabel: j['device_label'] as String?,
        progress: (j['progress'] as num?)?.toDouble(),
        page: (j['page'] as num?)?.toInt(),
        unit: j['unit'] as String?,
        scroll: (j['scroll'] as num?)?.toDouble(),
        audioPosition: (j['audio_position'] as num?)?.toDouble(),
        audioDuration: (j['audio_duration'] as num?)?.toDouble(),
        updatedAt: ServerBook._parseServerTime(j['updated_at'] as String?),
      );
}

/// A physical copy from the server (plan 5 #4). No owner of its own — access
/// derives from [bookId]'s book.
class ServerCopy {
  ServerCopy({
    required this.id,
    required this.bookId,
    this.location,
    this.condition,
    this.notes,
    this.updatedAt,
  });

  final String id;
  final String bookId;
  final String? location;
  final String? condition;
  final String? notes;
  final DateTime? updatedAt;

  factory ServerCopy.fromJson(Map<String, dynamic> j) => ServerCopy(
    id: j['id'] as String,
    bookId: j['book_id'] as String,
    location: j['location'] as String?,
    condition: j['condition'] as String?,
    notes: j['notes'] as String?,
    updatedAt: ServerBook._parseServerTime(j['updated_at'] as String?),
  );
}

/// A loan from the server (plan 5 #4). No owner of its own — access derives
/// from its copy's book.
class ServerLoan {
  ServerLoan({
    required this.id,
    required this.copyId,
    required this.borrower,
    required this.loanedAt,
    this.returnedAt,
    this.updatedAt,
    this.dueAt,
    this.borrowerContact,
    this.notes,
    this.reminderSentAt,
    this.remind = true,
  });

  final String id;
  final String copyId;
  final String borrower;
  final DateTime loanedAt;
  final DateTime? returnedAt;
  final DateTime? updatedAt;

  /// Due date, contact and notes (plan 5 #27).
  final DateTime? dueAt;
  final String? borrowerContact;
  final String? notes;
  final DateTime? reminderSentAt;

  /// Whether this loan sends due-date reminders. An older server sends nothing
  /// and means yes — reminders are off server-wide until switched on, so the
  /// default cannot surprise anybody.
  final bool remind;

  factory ServerLoan.fromJson(Map<String, dynamic> j) => ServerLoan(
    id: j['id'] as String,
    copyId: j['copy_id'] as String,
    borrower: j['borrower'] as String? ?? '',
    loanedAt: ServerBook._parseServerTime(j['loaned_at'] as String?) ?? DateTime.now(),
    returnedAt: ServerBook._parseServerTime(j['returned_at'] as String?),
    dueAt: ServerBook._parseServerTime(j['due_at'] as String?),
    borrowerContact: j['borrower_contact'] as String?,
    notes: j['notes'] as String?,
    reminderSentAt: ServerBook._parseServerTime(j['reminder_sent_at'] as String?),
    remind: j['remind'] != false && j['remind'] != 0,
    updatedAt: ServerBook._parseServerTime(j['updated_at'] as String?),
  );
}

/// A grant of access from one account to another.
class ServerShare {
  ServerShare({
    required this.id,
    required this.scope,
    required this.permission,
    required this.granteeEmail,
    this.scopeLabel,
  });
  final String id;
  final String scope;
  final String permission;
  final String granteeEmail;
  final String? scopeLabel;
  factory ServerShare.fromJson(Map<String, dynamic> j) => ServerShare(
    id: j['id'] as String,
    scope: j['scope'] as String? ?? '',
    permission: j['permission'] as String? ?? 'viewer',
    granteeEmail: j['grantee_email'] as String? ?? '',
    scopeLabel: j['scope_label'] as String?,
  );
}

/// A digital file attached to a book on the server.
class ServerFile {
  ServerFile({
    required this.id,
    required this.bookId,
    required this.format,
    required this.sizeBytes,
    required this.sha256,
    this.durationMs,
    this.track,
    this.label,
    this.narrator,
  });

  final String id;
  final String bookId;
  final String format;
  final int sizeBytes;
  final String sha256;

  /// An audio part's fields (server migration 0043); null for text, and from
  /// a server that predates them.
  final int? durationMs;
  final int? track;
  final String? label;
  final String? narrator;

  factory ServerFile.fromJson(Map<String, dynamic> j) => ServerFile(
    id: j['id'] as String,
    bookId: j['book_id'] as String,
    format: j['format'] as String? ?? 'bin',
    sizeBytes: j['size_bytes'] as int? ?? 0,
    sha256: j['sha256'] as String? ?? '',
    durationMs: (j['duration_ms'] as num?)?.toInt(),
    track: (j['track'] as num?)?.toInt(),
    label: j['label'] as String?,
    narrator: j['narrator'] as String?,
  );
}

/// The `sync_protocol` this app build understands (plan 5 #6). Bump only when
/// adopting a breaking server response-shape change; compared against
/// [Capabilities.syncProtocol] to show "this server is newer than the app"
/// instead of failing sync opaquely partway through.
const kKnownSyncProtocol = 1;

/// Someone asking to borrow a book (plan 5 #49).
class BorrowRequest {
  const BorrowRequest({
    required this.id,
    required this.bookId,
    required this.bookTitle,
    required this.requesterEmail,
    required this.status,
    required this.createdAt,
    this.note,
    this.reply,
    this.copyId,
    this.ownerName,
  });

  final String id;
  final String bookId;
  final String bookTitle;
  final String requesterEmail;

  /// Whose book it is, as a name. Null on a server older than this field —
  /// then the screens say "the owner" rather than inventing one.
  final String? ownerName;

  /// 'pending' | 'approved' | 'declined' | 'cancelled'.
  final String status;
  final String createdAt;
  final String? note;
  final String? reply;
  final String? copyId;

  bool get isPending => status == 'pending';

  factory BorrowRequest.fromJson(Map<String, dynamic> j) => BorrowRequest(
        id: j['id'] as String,
        bookId: j['book_id'] as String,
        bookTitle: (j['book_title'] as String?) ?? 'A book',
        requesterEmail: (j['requester_email'] as String?) ?? 'someone',
        status: (j['status'] as String?) ?? 'pending',
        createdAt: (j['created_at'] as String?) ?? '',
        note: j['note'] as String?,
        reply: j['reply'] as String?,
        copyId: j['copy_id'] as String?,
        ownerName: j['owner_name'] as String?,
      );
}

/// A published room (plan 5 #47), with its document when fetched singly.
class ServerLayout {
  const ServerLayout({
    required this.id,
    required this.name,
    required this.revision,
    required this.publishedAt,
    required this.mine,
    this.doc,
  });

  final String id;
  final String name;
  final int revision;
  final String publishedAt;

  /// Whether this account owns it — a shared room can be fetched but not
  /// published over.
  final bool mine;

  /// The `layout_doc` JSON. Null in a list response, which carries only the
  /// summary.
  final Map<String, dynamic>? doc;

  factory ServerLayout.fromJson(Map<String, dynamic> j) => ServerLayout(
        id: j['id'] as String,
        name: (j['name'] as String?) ?? 'Room',
        revision: (j['revision'] as num?)?.toInt() ?? 0,
        publishedAt: (j['published_at'] as String?) ?? '',
        mine: j['mine'] == true,
        doc: j['doc'] is Map ? (j['doc'] as Map).cast<String, dynamic>() : null,
      );
}

/// One hit from `GET /api/search` (plan 5 #32): where in which book, and the
/// surrounding text with the match marked.
class ContentHit {
  const ContentHit({
    required this.bookId,
    required this.title,
    required this.fileId,
    required this.page,
    required this.snippet,
  });

  final String bookId;
  final String title;
  final String fileId;

  /// The PDF page, or — for an EPUB, which has no pages — the 1-based spine
  /// section. The app labels it accordingly rather than claiming a page number
  /// a reflowable book doesn't have.
  final int page;

  /// Text around the match, with the matched words wrapped in `[` and `]` by
  /// FTS5's `snippet()`.
  final String snippet;

  factory ContentHit.fromJson(Map<String, dynamic> j) => ContentHit(
        bookId: j['book_id'] as String,
        title: (j['title'] as String?) ?? 'Untitled',
        fileId: (j['file_id'] as String?) ?? '',
        page: (j['page'] as num?)?.toInt() ?? 1,
        snippet: (j['snippet'] as String?) ?? '',
      );
}

/// The server's `GET /api/capabilities` response: version info plus which
/// optional sync features it actually supports. Fetched once per connect and
/// cached on [ServerConnection] — see `connection_store.dart`.
class Capabilities {
  Capabilities({
    required this.serverVersion,
    required this.syncProtocol,
    required this.features,
  });

  final String serverVersion;
  final int syncProtocol;
  final List<String> features;

  bool hasFeature(String name) => features.contains(name);

  /// Whether this server speaks a newer sync protocol than this app build
  /// understands — the one case the app should say something about, rather
  /// than silently missing whatever changed.
  bool get isNewerThanApp => syncProtocol > kKnownSyncProtocol;

  factory Capabilities.fromJson(Map<String, dynamic> j) => Capabilities(
    serverVersion: j['server_version'] as String? ?? '',
    syncProtocol: j['sync_protocol'] as int? ?? 1,
    features: [
      for (final f in (j['features'] as List? ?? const [])) f.toString(),
    ],
  );
}

/// A saved send-to-device address (plan 5 #53) — "My Kindle".
class SendTarget {
  const SendTarget({required this.label, required this.address});

  factory SendTarget.fromJson(Map<String, dynamic> json) => SendTarget(
        label: json['label'] as String? ?? '',
        address: json['address'] as String? ?? '',
      );

  final String label;
  final String address;

  Map<String, dynamic> toJson() => {'label': label, 'address': address};
}

/// A public per-book link.
class ServerLink {
  ServerLink({
    required this.id,
    required this.bookTitle,
    required this.revoked,
    this.expiresAt,
  });
  final String id;
  final String bookTitle;
  final bool revoked;
  final String? expiresAt;
  factory ServerLink.fromJson(Map<String, dynamic> j) => ServerLink(
    id: j['id'] as String,
    bookTitle: j['book_title'] as String? ?? '',
    revoked: j['revoked'] as bool? ?? false,
    expiresAt: j['expires_at'] as String?,
  );
}

/// Token + user returned by register/login.
class AuthResult {
  AuthResult._(Map<String, dynamic> json)
    : token = json['token'] as String,
      user = ServerUser.fromJson(json['user'] as Map<String, dynamic>);

  final String token;
  final ServerUser user;
}
