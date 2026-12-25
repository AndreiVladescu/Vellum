/// Reading a photo of a bookcase with a model that can see, over the connection
/// the reader already has (`reader/ai/`).
///
/// The photo leaves the app here, so this runs only after somebody has named a
/// model themselves and pressed the button that says where the photo goes. What
/// is sent is a smaller copy with nothing but the picture in it: no place, no
/// date, no camera, and no word about the library. Matching happens afterwards,
/// on the device.
///
/// What comes back is text written by a machine that may be guessing, or by
/// whoever runs the address. It is read as data: shapes are checked, numbers are
/// clamped, lengths and counts are capped, and anything else is dropped.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import '../../add_book/cover/cover_picture.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../reader/ai/ai_client.dart';
import '../room_prop.dart';
import 'seen_shelf.dart';
import 'shelf_reader.dart' show UnreadablePhoto;

/// A copy of a photo fit to be sent: a JPEG, how wide it is, and the size of
/// the upright original.
typedef PhotoToSend = ({Uint8List jpeg, int jpegWidth, int width, int height});

/// The longest side of what is sent. Models shrink larger pictures anyway, and
/// below this the lettering on thin spines goes.
const _side = 2048;

/// The photo at [path], upright, at most [_side] long, with everything the
/// camera wrote into the file left behind.
Future<PhotoToSend> photoToSend(String path) => Isolate.run(() {
      final photo = decodeUpright(path);
      if (photo == null) throw const UnreadablePhoto();
      final scale = math.min(1.0, _side / math.max(photo.width, photo.height));
      final small = img.copyResize(
        photo,
        width: math.max(1, (photo.width * scale).round()),
        height: math.max(1, (photo.height * scale).round()),
        interpolation: img.Interpolation.average,
      );
      // `encodeJpg` writes the EXIF block it finds, GPS position included.
      small
        ..exif = img.ExifData()
        ..iccProfile = null
        ..textData = null;
      return (
        jpeg: img.encodeJpg(small, quality: 88),
        jpegWidth: small.width,
        width: photo.width,
        height: photo.height,
      );
    });

class ShelfModel {
  ShelfModel({
    required this.baseUrl,
    required this.model,
    this.apiKey,
    this.timeout = const Duration(minutes: 6),
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String baseUrl;
  final String model;
  final String? apiKey;

  /// A model on somebody's own machine takes minutes over a full bookcase.
  final Duration timeout;
  final http.Client _client;
  var _closed = false;

  /// No answer is this long; what is, is not an answer.
  static const _mostBytes = 4 * 1024 * 1024;

  static final prompt = '''
This is a photo of a bookcase. List every book you can see, shelf by shelf.

Answer with JSON only, in exactly this form:
{"shelves":[{"box":[x0,y0,x1,y1],"books":[{"title":"","author":"","pose":"upright","box":[x0,y0,x1,y1]}],"dividers":[x],"ornaments":[{"kind":"","box":[x0,y0,x1,y1]}]}],"around":[{"kind":"","box":[x0,y0,x1,y1]}]}

- Shelves from top to bottom. Books from left to right; in a pile, from the bottom up.
- "title" and "author" are what is printed on the spine, in its own language. Copy what you can read and leave the rest out. If you cannot read a spine, still list the book, with an empty title. Never guess a title.
- "pose" is "upright", "leaning" or "flat".
- Boxes are left, top, right, bottom on a scale from 0 to 1000 across the photo and 0 to 1000 down it.
- "dividers" are the positions of upright boards inside a shelf.
- "ornaments" are the things on a shelf that are not books. "around" is what hangs on the wall or stands on the floor beside the bookcase. Leave out what fits none of the kinds.
- "kind" of an ornament is one of these words:
${_kinds([PropPlace.shelf])}
- "kind" of something around is one of these words:
${_kinds([PropPlace.wall, PropPlace.floor])}
''';

  static String _kinds(List<PropPlace> places) => [
        for (final kind in PropKind.values)
          if (places.contains(kind.place)) '  ${kind.name}: ${kind.about}',
      ].join('\n');

  /// The shelves in [photo]. Throws an [AiException] that can be shown.
  Future<SeenPhoto> read(PhotoToSend photo) async {
    final body = jsonEncode({
      'model': model,
      'stream': false,
      'messages': [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': prompt},
            {
              'type': 'image_url',
              'image_url': {
                'url': 'data:image/jpeg;base64,${base64Encode(photo.jpeg)}',
              },
            },
          ],
        },
      ],
    });
    AiException? first;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final answer = await _ask(body);
        return seenPhotoFromAnswer(answer.text,
            width: photo.width, height: photo.height, cutOff: answer.cutOff);
      } on _WorthAnotherTry catch (e) {
        // Asked the same thing twice, a model often gets the form right once.
        first ??= e.why;
        if (_closed) break;
      }
    }
    throw first!;
  }

  /// Also stops a question that is under way.
  void close() {
    _closed = true;
    _client.close();
  }

  Future<({String text, bool cutOff})> _ask(String body) async {
    late final int status;
    late final String text;
    try {
      final request = http.Request('POST', chatCompletionsUri(baseUrl))
        // The photo goes to the address on the screen and to no other.
        ..followRedirects = false
        ..headers['content-type'] = 'application/json'
        ..body = body;
      if (apiKey case final key? when key.isNotEmpty) {
        request.headers['authorization'] = 'Bearer $key';
      }
      (status, text) = await () async {
        final response = await _client.send(request);
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.stream) {
          bytes.add(chunk);
          if (bytes.length > _mostBytes) throw _unreadable;
        }
        return (
          response.statusCode,
          utf8.decode(bytes.takeBytes(), allowMalformed: true),
        );
      }()
          .timeout(timeout);
    } on AiException {
      rethrow;
    } on TimeoutException {
      throw AiException('No answer in ${timeout.inMinutes} minutes.',
          localized: (l10n) => l10n.shelfModelTooSlow(timeout.inMinutes));
    } catch (e) {
      if (await _keyRefused()) throw _refusal(401, '');
      throw AiException('Could not reach $baseUrl — $e',
          localized: (l10n) => l10n.aiErrorUnreachable(baseUrl, '$e'));
    }

    if (status != 200) throw _refusal(status, text);
    final answer = _content(text);
    if (answer == null) throw _WorthAnotherTry(_unreadable);
    return answer;
  }

  /// Whether a photo that could not be sent failed because of the key. A server
  /// that checks the key first may refuse and hang up while the photo is still
  /// on its way, and then its answer is lost. A question this small gets one.
  Future<bool> _keyRefused() async {
    if (_closed) return false;
    try {
      final request = http.Request(
          'GET', chatCompletionsUri(baseUrl).resolve('../models'))
        ..followRedirects = false;
      if (apiKey case final key? when key.isNotEmpty) {
        request.headers['authorization'] = 'Bearer $key';
      }
      final response =
          await _client.send(request).timeout(const Duration(seconds: 5));
      unawaited(response.stream.drain<void>().catchError((Object _) {}));
      return response.statusCode == 401 || response.statusCode == 403;
    } catch (_) {
      return false;
    }
  }

  static ({String text, bool cutOff})? _content(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final choices = decoded['choices'];
      if (choices is! List || choices.isEmpty) return null;
      final choice = choices.first;
      if (choice is! Map) return null;
      final message = choice['message'];
      final content = message is Map ? message['content'] : choice['text'];
      final text = switch (content) {
        final String s => s,
        // The answer in parts, as some servers give it.
        final List<Object?> parts => [
            for (final part in parts)
              if (part is Map && part['text'] is String) part['text'] as String,
          ].join(),
        _ => null,
      };
      if (text == null) return null;
      return (text: text, cutOff: choice['finish_reason'] == 'length');
    } on FormatException {
      return null;
    }
  }

  static AiException _refusal(int status, String body) {
    String? said;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final error = decoded['error'];
        final message = error is Map ? error['message'] : error;
        if (message is String && message.trim().isNotEmpty) {
          said = _clean(message, 300);
        }
      }
    } on FormatException {
      // Not JSON; the status says enough.
    }
    if (said != null && status != 401 && status != 403 && _aboutPictures(said)) {
      return _blind;
    }
    if (said != null) return AiException(said);
    return switch (status) {
      401 || 403 => AiException('The server refused the key.',
          localized: (l10n) => l10n.aiErrorRefusedKey),
      404 => AiException('No model endpoint at that address.',
          localized: (l10n) => l10n.aiErrorNoEndpoint),
      413 => AiException('The photo is too large for the server.',
          localized: (l10n) => l10n.shelfModelTooLarge),
      _ => AiException('The server answered $status.',
          localized: (l10n) => l10n.aiErrorStatus(status)),
    };
  }
}

/// An answer that could not be used, though the next one may be.
class _WorthAnotherTry implements Exception {
  const _WorthAnotherTry(this.why);
  final AiException why;
}

final _blind = AiException('This model cannot look at pictures.',
    localized: (L10n l10n) => l10n.shelfModelBlind);
final _unreadable = AiException('The answer could not be understood.',
    localized: (L10n l10n) => l10n.shelfModelUnreadable);
final _cut = AiException('The answer was cut off.',
    localized: (L10n l10n) => l10n.shelfModelCutOff);

bool _aboutPictures(String text) => RegExp(
        r'image|vision|multimodal|multi-modal|picture|photo|mmproj',
        caseSensitive: false)
    .hasMatch(text);

const _mostShelves = 40;
const _mostOnShelf = 150;
const _mostBooks = 1000;
const _mostText = 200;
const _mostAround = 20;

/// The shelves in what a model answered, for a photo of [width] by [height].
///
/// Throws when there is nothing to use in it: an [AiException] when asking
/// again will not help. [cutOff] says the server stopped the answer short; the
/// whole books before that point are still good.
SeenPhoto seenPhotoFromAnswer(
  String answer, {
  required int width,
  required int height,
  bool cutOff = false,
}) {
  // Models that think aloud do so before they answer.
  var text = answer;
  final thought = text.lastIndexOf('</think>');
  if (thought >= 0) text = text.substring(thought + '</think>'.length);

  final found = _shelvesIn(text);
  if (found == null) {
    if (cutOff) throw _WorthAnotherTry(_cut);
    if (!text.contains('{') &&
        _aboutPictures(text) &&
        RegExp(r"\b(can't|cannot|can not|unable|not able|don't|no)\b",
                caseSensitive: false)
            .hasMatch(text.replaceAll('’', "'"))) {
      throw _blind;
    }
    throw _WorthAnotherTry(_unreadable);
  }

  final (shelves: raws, :around) = found;
  final scale = _scaleOf(raws, around);
  final shelves = <SeenShelf>[];
  var total = 0;
  for (final raw in raws.take(_mostShelves)) {
    if (raw is! Map) continue;
    final shelf = _shelf(raw, scale, width.toDouble(), height.toDouble(),
        math.min(_mostOnShelf, _mostBooks - total));
    if (shelf == null) continue;
    total += shelf.books.length;
    shelves.add(shelf);
  }
  if (total == 0 && cutOff) throw _WorthAnotherTry(_cut);
  return SeenPhoto(
    width: width,
    height: height,
    shelves: shelves,
    by: SeenBy.model,
    around: _ornaments(around, scale, width.toDouble(), height.toDouble()),
  );
}

/// The list of shelves somewhere in [text]: bare, in a code fence, after a
/// sentence, or broken off halfway. With it, what was said to be around them.
({List<Object?> shelves, Object? around})? _shelvesIn(String text) {
  List<Object?>? shelvesOf(Object? json) {
    final list = json is Map ? json['shelves'] : json;
    if (list is! List) return null;
    if (list.isEmpty) return json is Map ? list : null;
    if (list.every((e) => e is Map && e['books'] is List)) return list;
    // One shelf's books, without the shelf.
    if (json is List && list.every((e) => e is Map && e['title'] is String)) {
      return [
        {'books': list},
      ];
    }
    return json is Map ? list : null;
  }

  // Every place where it could start; the example in a preamble comes first,
  // so the last that works wins.
  final starts = <int>[
    for (final m in RegExp(r'\{\s*"(?:shelves|around)"|\[\s*\{').allMatches(text)) m.start,
  ];
  if (starts.isEmpty) return null;
  ({List<Object?> shelves, Object? around})? best;
  var from = 0;
  for (final start in starts.take(50)) {
    if (start < from) continue;
    final (json, end) = _jsonAt(text, start);
    final shelves = shelvesOf(json);
    if (shelves == null) continue;
    if (best == null || shelves.isNotEmpty) {
      best = (shelves: shelves, around: json is Map ? json['around'] : null);
    }
    from = end;
  }
  return best;
}

/// The JSON value that starts at [start], and where it ends. One that breaks
/// off is closed after its last complete entry.
(Object?, int) _jsonAt(String text, int start) {
  final open = <String>[];
  var quoted = false, escaped = false;
  // After every closed `}`: how to finish from there.
  final whole = <(int, String)>[];
  var i = start;
  for (; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (escaped) {
        escaped = false;
      } else if (c == r'\') {
        escaped = true;
      } else if (c == '"') {
        quoted = false;
      }
      continue;
    }
    switch (c) {
      case '"':
        quoted = true;
      case '{':
        open.add('}');
      case '[':
        open.add(']');
      case '}' || ']':
        if (open.isEmpty || open.last != c) return (null, i);
        open.removeLast();
        if (c == '}') whole.add((i + 1, open.reversed.join()));
    }
    // Deeper than any answer: somebody is trying something.
    if (open.length > 30) return (null, i);
    if (open.isEmpty) break;
  }
  Object? parse(String json) {
    try {
      return jsonDecode(json);
    } on FormatException {
      try {
        // A comma after the last entry is the usual slip.
        return jsonDecode(json.replaceAllMapped(
            RegExp(r',(\s*[}\]])'), (m) => m.group(1)!));
      } on FormatException {
        return null;
      }
    }
  }

  if (open.isEmpty && i < text.length) {
    return (parse(text.substring(start, i + 1)), i + 1);
  }
  for (final (end, rest) in whole.reversed.take(3)) {
    final json = parse(text.substring(start, end) + rest);
    if (json != null) return (json, text.length);
  }
  return (null, text.length);
}

/// What the numbers count: thousandths as asked, or shares of one, or pixels of
/// some copy of the picture.
({double x, double y}) _scaleOf(List<Object?> shelves, Object? around) {
  var mostX = 0.0, mostY = 0.0;
  void look(Object? raw) {
    final box = _numbers(raw);
    if (box == null) return;
    mostX = math.max(mostX, math.max(box.$1, box.$3));
    mostY = math.max(mostY, math.max(box.$2, box.$4));
  }

  for (final s in shelves.take(_mostShelves)) {
    if (s is! Map) continue;
    look(s);
    if (s['books'] case final List<Object?> books) {
      books.take(_mostOnShelf).forEach(look);
    }
  }
  if (around is List) around.take(_mostAround).forEach(look);
  final most = math.max(mostX, mostY);
  if (most <= 0) return (x: 1000, y: 1000);
  if (most <= 1.5) return (x: 1, y: 1);
  if (most <= 1010) return (x: 1000, y: 1000);
  return (x: mostX, y: mostY);
}

/// A box under any of the names models give it, as left, top, right, bottom.
(double, double, double, double)? _numbers(Object? of) {
  if (of is! Map) return null;
  for (final (key, yFirst) in const [
    ('box', false),
    ('bbox', false),
    ('bbox_2d', false),
    // Gemini's own form has top and left the other way about.
    ('box_2d', true),
  ]) {
    final raw = of[key];
    if (raw is! List || raw.length != 4) continue;
    final n = [
      for (final v in raw)
        if (v is num && v.isFinite) v.toDouble(),
    ];
    if (n.length != 4) continue;
    return yFirst ? (n[1], n[0], n[3], n[2]) : (n[0], n[1], n[2], n[3]);
  }
  return null;
}

PhotoBox? _box(
    Object? of, ({double x, double y}) scale, double width, double height) {
  final n = _numbers(of);
  if (n == null) return null;
  double x(double v) => (v / scale.x).clamp(0.0, 1.0) * width;
  double y(double v) => (v / scale.y).clamp(0.0, 1.0) * height;
  final (a, b, c, d) = n;
  final box = PhotoBox(math.min(x(a), x(c)), math.min(y(b), y(d)),
      math.max(x(a), x(c)), math.max(y(b), y(d)));
  return box.width < 1 || box.height < 1 ? null : box;
}

List<SeenOrnament> _ornaments(Object? raw, ({double x, double y}) scale,
        double width, double height) =>
    [
      if (raw is List)
        for (final o in raw.take(_mostAround))
          if (o is Map)
            if (_box(o, scale, width, height) case final box?)
              if (_clean(o['kind'], 40).toLowerCase() case final kind
                  when kind.isNotEmpty)
                SeenOrnament(kind: kind, box: box),
    ];

SeenShelf? _shelf(Map<Object?, Object?> raw, ({double x, double y}) scale,
    double width, double height, int room) {
  final list = raw['books'];
  final entries = [
    if (list is List)
      for (final b in list.take(math.max(0, room)))
        if (b is Map) b,
  ];
  // A model that has lost its way says the same thing over and over.
  String key(Map<Object?, Object?> b) => '${b['title']}|${b['author']}';
  final said = <String, int>{};
  for (final b in entries) {
    said.update(key(b), (n) => n + 1, ifAbsent: () => 1);
  }
  final kept = <String>{};
  entries.removeWhere((b) =>
      _clean(b['title'], _mostText).isNotEmpty &&
      said[key(b)]! > 8 &&
      !kept.add(key(b)));

  final boxes = [for (final b in entries) _box(b, scale, width, height)];
  final placed = boxes.nonNulls.toList();
  final own = _box(raw, scale, width, height);
  final around = own ??
      (placed.isEmpty ? null : placed.reduce((a, b) => a.union(b))) ??
      PhotoBox(0, 0, width, height);

  final ornaments = _ornaments(raw['ornaments'], scale, width, height);
  if (entries.isEmpty && ornaments.isEmpty && own == null) return null;

  final books = <SeenBook>[
    for (final (i, b) in entries.indexed)
      () {
        final title = _clean(b['title'], _mostText);
        final author = _clean(b['author'], _mostText);
        return SeenBook(
          // Without a place of its own, the one its turn in the row gives it.
          box: boxes[i] ??
              PhotoBox(
                around.left + around.width * i / entries.length,
                around.top,
                around.left + around.width * (i + 1) / entries.length,
                around.bottom,
              ),
          pose: switch (b['pose']) {
            'flat' || 'lying' || 'horizontal' => SeenPose.flat,
            'leaning' => SeenPose.leaning,
            _ => SeenPose.upright,
          },
          text: title.isEmpty ? author : title,
          title: title,
          author: author,
        );
      }(),
  ];
  return SeenShelf(
    box: around,
    books: books,
    ornaments: ornaments,
    dividers: [
      if (raw['dividers'] case final List<Object?> xs)
        for (final x in xs.take(20))
          if (x is num && x.isFinite)
            (x / scale.x).clamp(0.0, 1.0) * width,
    ],
  );
}

/// [value] as one line of plain text, at most [most] letters. Control
/// characters go, and so do the invisible ones that turn text around.
String _clean(Object? value, int most) {
  if (value is! String) return '';
  final line = value
      .replaceAll(
          RegExp(r'[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff]'),
          ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final runes = line.runes;
  final short =
      runes.length <= most ? line : String.fromCharCodes(runes.take(most));
  // What a model writes when it was told to write nothing.
  return const {'unknown', 'unreadable', 'illegible', 'n/a', 'none', 'null', '?'}
          .contains(short.toLowerCase())
      ? ''
      : short;
}
