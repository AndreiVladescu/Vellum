/// Working out what a photographed cover says: title, author, ISBN.
///
/// The input is what any text recogniser gives back — lines of text with their
/// boxes — so this file neither knows nor cares whether ML Kit or `tesseract`
/// read the picture. It is pure Dart with no Flutter in it.
///
/// **It is a guess, and is built to be shown as one.** A cover has no labels:
/// the largest words are usually the title, but just as often a famous author's
/// surname. What comes back is meant for text fields somebody can correct and
/// for a catalogue search, never for saving unseen.
library;

import 'dart:math' as math;

import '../isbn.dart';
import 'cover_words.dart';

/// One line of text found in a picture, with its box in pixels.
///
/// [height] is the height of the *letters*, measured across the line: for text
/// that runs up the side of a cover a recogniser should give the thickness of
/// the line here, not how far up it reaches.
class OcrLine {
  const OcrLine(
    this.text, {
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    this.confidence,
  });

  final String text;
  final double left;
  final double top;
  final double width;
  final double height;

  /// 0 to 1, or null when the recogniser does not say.
  final double? confidence;

  double get right => left + width;
  double get bottom => top + height;

  @override
  String toString() => 'OcrLine("$text", ${left.round()},${top.round()} '
      '${width.round()}x${height.round()}, ${confidence?.toStringAsFixed(2)})';
}

/// What a cover seems to say. Fields are empty (never null) when nothing
/// convincing was found.
class CoverText {
  const CoverText({
    this.title = '',
    this.author = '',
    this.isbn13,
    this.lines = const [],
  });

  final String title;

  /// Several authors are joined with ", ", as everywhere else in the app.
  final String author;

  /// Set only when an ISBN with a correct check digit is printed in the
  /// picture (a back cover, a title page). It settles the matter: prefer it to
  /// a search by [title].
  final String? isbn13;

  /// Every readable line from top to bottom, for "tap the line that is the
  /// title" when the guess is wrong.
  final List<String> lines;

  bool get isEmpty => title.isEmpty && author.isEmpty && isbn13 == null;
}

/// Reads [lines] as a book cover. Never throws; nothing readable gives empty
/// strings.
CoverText readCoverText(List<OcrLine> lines) {
  try {
    return guessCoverText(lines);
  } catch (_) {
    // A heuristic that trips over odd input must not take the scan down, nor
    // the ISBN with it.
    return CoverText(isbn13: findIsbn([for (final l in lines) l.text]));
  }
}

/// [readCoverText] without its safety net, so that the tests see what trips.
CoverText guessCoverText(List<OcrLine> input) {
  final sound = [
    for (final line in input)
      if (line.text.trim().isNotEmpty &&
          [line.left, line.top, line.width, line.height]
              .every((v) => v.isFinite) &&
          line.height > 0 &&
          line.width > 0)
        line,
  ];
  final isbn = findIsbn([for (final l in input) l.text]);

  final respell = _respelling(input);
  final rows = [
    for (final row in joinRows(sound)) ?_Row.tryRead(row, respell),
  ];
  _markNoise(rows);

  final names = _nameCandidates(rows);
  final authors = _chooseAuthors(rows, names);
  final title = _chooseTitle(rows, authors, names);

  return CoverText(
    title: title,
    author: [for (final a in authors) ...a.names].join(', '),
    isbn13: isbn,
    lines: [for (final r in rows) r.text],
  );
}

/// Recognisers write Romanian with the old cedillas (ş, ţ) and now and then a
/// Turkish İ. Both are put right unless the cover may really be in Turkish.
String Function(String) _respelling(List<OcrLine> lines) {
  final all = lines.map((l) => l.text).join(' ');
  if (all.contains(RegExp('[ğĞ]'))) return (text) => text;
  final romanian = all.contains(RegExp('[ăĂâÂîÎșȘțȚţŢ]'));
  return (text) {
    final plain = text.replaceAll('İ', 'I');
    if (!romanian) return plain;
    return plain
        .replaceAll('ş', 'ș').replaceAll('Ş', 'Ș') //
        .replaceAll('ţ', 'ț').replaceAll('Ţ', 'Ț');
  };
}

// --- ISBN --------------------------------------------------------------------

/// Digits as a recogniser may misread them.
const _digitSlips = {
  'O': '0', 'o': '0', 'Q': '0', 'D': '0', //
  'l': '1', 'I': '1', 'i': '1', '|': '1', '!': '1',
  'Z': '2', 'z': '2', 'S': '5', 's': '5', 'B': '8',
};

/// The printed label, itself often misread ("1SBN", "lSBN", "ISB N").
final _isbnLabel = RegExp(
    r'[I1l|!][S5]\s?[B8]\s?N(?:\s?[-–—]?\s?1[03](?=\s?[:.\s]))?\s*[:.]?\s*',
    caseSensitive: false);

/// The first ISBN in [texts] whose check digit is right, as an ISBN-13.
String? findIsbn(List<String> texts) {
  // After a label anything digit-like may be a digit; the number may also have
  // been read as the next line.
  final all = texts.join('\n');
  for (final label in _isbnLabel.allMatches(all)) {
    final rest = all.substring(label.end, math.min(all.length, label.end + 30));
    final found = _isbnAtStart(rest);
    if (found != null) return found;
  }
  // Without one, only a run that is already laid out as an ISBN: a barcode's
  // 978…, or ten digits in four hyphenated groups.
  final bare = RegExp(r'(?<!\d)97[89](?:[-–— ]?\d){10}(?!\d)');
  final hyphenated = RegExp(r'(?<![\d-])\d{1,5}([-–—])\d{1,7}\1\d{1,6}\1[\dXx](?![\d-])');
  for (final pattern in [bare, hyphenated]) {
    for (final match in pattern.allMatches(all)) {
      final isbn = toIsbn13(match[0]!);
      if (isbn != null) return isbn;
    }
  }
  return null;
}

/// Reads up to 13 digits from the start of [text], stopping at anything that is
/// neither a digit, a lookalike nor a separator.
String? _isbnAtStart(String text) {
  final digits = StringBuffer();
  for (final char in text.split('')) {
    if (RegExp(r'[\s\-–—.·]').hasMatch(char)) continue;
    if (char == 'X' || char == 'x') {
      digits.write('X');
    } else if (RegExp(r'\d').hasMatch(char)) {
      digits.write(char);
    } else if (_digitSlips[char] case final digit?) {
      digits.write(digit);
    } else {
      break;
    }
    if (digits.length == 13) break;
  }
  final read = digits.toString();
  // A misread ISBN-13 cut to ten characters is not an ISBN, but one time in
  // eleven it would pass for one.
  if (read.startsWith('978') || read.startsWith('979')) return toIsbn13(read);
  return read.length >= 10 ? toIsbn13(read.substring(0, 10)) : null;
}

// --- Rows --------------------------------------------------------------------

/// Joins pieces that stand side by side into rows, top to bottom.
///
/// Recognisers split a widely spaced line into words, and a first name set
/// smaller than the surname next to it into two lines. Running this on rows
/// that are already whole changes nothing.
List<OcrLine> joinRows(List<OcrLine> pieces) {
  // The spine's text next to the first line does not belong to it.
  bool upright(OcrLine l) => !_runsUp(l);
  final sorted = [...pieces]..sort((a, b) => a.left.compareTo(b.left));
  final rows = <OcrLine>[];
  while (sorted.isNotEmpty) {
    var row = sorted.removeAt(0);
    var i = 0;
    while (i < sorted.length) {
      final next = sorted[i];
      final overlap = math.min(row.bottom, next.bottom) - math.max(row.top, next.top);
      final small = math.min(row.height, next.height);
      final large = math.max(row.height, next.height);
      final gap = next.left - row.right;
      if (overlap > small * 0.6 &&
          small > large * 0.33 &&
          upright(row) &&
          upright(next) &&
          gap > -small * 0.5 &&
          gap < small * 2) {
        row = _join(row, next);
        sorted.removeAt(i);
        i = 0;
      } else {
        i++;
      }
    }
    rows.add(row);
  }
  return rows..sort((a, b) => a.top.compareTo(b.top));
}

/// Whether the text runs up or down the page rather than across it.
bool _runsUp(OcrLine line) =>
    line.height > line.width * 1.5 && line.text.trim().length > 3;

OcrLine _join(OcrLine a, OcrLine b) {
  final left = math.min(a.left, b.left);
  final la = a.text.length, lb = b.text.length;
  double mean(double va, double vb) => (va * la + vb * lb) / (la + lb);
  final ca = a.confidence, cb = b.confidence;
  // The mean height, not that of a box around both: one badly measured word, or
  // a cover photographed at a slant, would make the whole line look like
  // larger type.
  final height = mean(a.height, b.height);
  return OcrLine(
    '${a.text} ${b.text}',
    left: left,
    top: mean(a.top + a.height / 2, b.top + b.height / 2) - height / 2,
    width: math.max(a.right, b.right) - left,
    height: height,
    confidence: ca == null || cb == null ? null : mean(ca, cb),
  );
}

final _letters = RegExp(r'\p{L}', unicode: true);
final _notAlnum = RegExp(r'[^\p{L}\p{N}]', unicode: true);
final _edgeJunk = RegExp(
    r'''^[^\p{L}\p{N}"'„“”«‘’#£$€(]+|[^\p{L}\p{N}"'“”»’‘.!?…)]+$''',
    unicode: true);

class _Row {
  _Row(this.text, this.box, this.size);

  final String text;
  final OcrLine box;

  /// An estimate of the type size: the box divided by how much of the line the
  /// letters in it fill. "aceea" and "Până" printed in the same size have very
  /// different boxes, and it is the type that makes a title.
  final double size;

  /// Never the title or the author: a publisher, a quote, a price.
  bool noise = false;

  /// Inside or under a quotation, so a name here is the critic's.
  bool quoted = false;

  late final String folded = foldText(text);
  late final List<String> words = folded
      .split(RegExp(r"[^a-z0-9']+"))
      .where((w) => w.isNotEmpty)
      .toList();

  int get letterCount => _letters.allMatches(text).length;

  bool get isFunctionOnly => words.isNotEmpty && words.every(functionWords.contains);

  /// "and the Goblet of Fire", "în dosarele Securității": cannot stand alone.
  bool get startsWithLink => words.length > 1 && linkWords.contains(words.first);

  /// How much the line stands out, trusting a doubtful reading less: the
  /// largest "words" are often what a recogniser saw in the picture.
  double get prominence {
    final confidence = box.confidence ?? 0.9;
    return size * confidence * confidence * math.min(1, 0.55 + 0.15 * letterCount);
  }

  static _Row? tryRead(OcrLine line, String Function(String) respell) {
    final confidence = line.confidence;
    if (confidence != null && confidence < 0.35) return null;
    // Text running up the side: a series name or the spine, never the title.
    if (_runsUp(line)) return null;
    final text = _clean(respell(line.text));
    if (!_isReadable(text)) return null;
    return _Row(text, line, line.height / _fill(text));
  }

  static double _fill(String text) {
    bool has(String letters) => RegExp('[$letters]', unicode: true).hasMatch(text);
    // Up to the capitals' height, below the line, and the marks on capitals:
    // those count for less, the height being the mean of the line's words.
    final up = has(r'\p{Lu}\p{N}bdfhijkltßáàâäãéèêëíìîïóòôöõúùûüñăåčšž');
    final marked = has('ÁÀÂÄÃÅĂÉÈÊËÍÌÎÏÓÒÔÖÕÚÙÛÜÑČŠŽȘȚŞŢÇ');
    final down = has('gjpqyșțşţç');
    return 0.5 + (up ? 0.22 : 0) + (marked ? 0.06 : 0) + (down ? 0.2 : 0);
  }
}

String _clean(String raw) {
  var text = raw.replaceAll(RegExp(r'[\s_|~=<>\\{}\[\]]+'), ' ').trim();
  // "T A R A" is one word set wide.
  text = text.replaceAllMapped(
    RegExp(r'(?<![\p{L}.])\p{L}(?: \p{L}){2,}(?![\p{L}.])', unicode: true),
    (m) => m[0]!.replaceAll(' ', ''),
  );
  final tokens = <String>[
    for (final token in text.split(' '))
      if (token.contains(RegExp(r'[\p{L}\p{N}&]', unicode: true)) ||
          token.contains(RegExp(r'''["„“”«»]''')))
        _unslip(token),
  ];
  bool stray(String t) =>
      t.length == 1 && !RegExp(r'[aoiyeA-Z0-9&"„“”«»]').hasMatch(t);
  while (tokens.isNotEmpty && stray(tokens.first)) {
    tokens.removeAt(0);
  }
  while (tokens.length > 1 &&
      tokens.last.length == 1 &&
      !RegExp(r'[0-9IVX"“”»]').hasMatch(tokens.last)) {
    tokens.removeLast();
  }
  if (tokens.length > 1 && tokens.first == '0') tokens[0] = 'O';
  // "FLY NN", "TA RTT": widely set capitals come apart. A piece without a vowel
  // belongs to the one before, unless that is a first name ("CELESTE NG").
  for (var i = tokens.length - 1; i > 0; i--) {
    if (RegExp(r'^\p{Lu}{2,4}$', unicode: true).hasMatch(tokens[i]) &&
        _isCaps(tokens[i - 1]) &&
        !_vowel.hasMatch(foldText(tokens[i])) &&
        !_romanNumeral.hasMatch(tokens[i]) &&
        !_isGiven(tokens[i - 1])) {
      tokens[i - 1] += tokens.removeAt(i);
    }
  }
  return tokens.join(' ').replaceAll(_edgeJunk, '');
}

/// "R0MAN" and "ROMÂN1A": a zero or a one between letters is a letter.
String _unslip(String token) {
  if (!RegExp(r'^[\p{L}01]+$', unicode: true).hasMatch(token) ||
      !token.contains(RegExp('[01]')) ||
      _letters.allMatches(token).length < 3) {
    return token;
  }
  final caps = token == token.toUpperCase();
  return token.replaceAll('0', caps ? 'O' : 'o').replaceAll('1', caps ? 'I' : 'l');
}

final _vowel = RegExp('[aeiouy]');
final _romanNumeral =
    RegExp(r'^(I{1,3}|IV|VI{0,3}|IX|XI{0,3}|XIV|XVI?|XIX|XX|XXI)$');

/// Whether a line is words, as opposed to what a recogniser makes of a
/// photograph of leaves.
bool _isReadable(String text) {
  // A title can be a number: 1984, 22/11/63.
  if (RegExp(r'^\d{2,4}$|^\d{1,2}/\d{1,2}/\d{2,4}$').hasMatch(text)) return true;
  final bare = text.replaceAll(_notAlnum, '');
  final letters = _letters.allMatches(bare).length;
  // Two letters are "It" and "De", or a corner of the illustration.
  if (letters < 2 || letters == 2 && !functionWords.contains(foldText(bare))) {
    return false;
  }
  var good = 0;
  for (final token in text.split(RegExp(r'[\s\-–—/]+'))) {
    if (_isWord(token)) good += token.replaceAll(_notAlnum, '').length;
  }
  final marks = text.replaceAll(' ', '').length - bare.length;
  return good >= bare.length * 0.6 && marks <= bare.length * 0.5;
}

bool _isWord(String token) {
  final word = token.replaceAll(RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true), '');
  if (word.isEmpty) return false;
  final folded = foldText(word);
  if (functionWords.contains(folded) || RegExp(r'^\d+$').hasMatch(word)) return true;
  if (word.length < 2) return true;
  if (!RegExp(r"^[a-z.'’&]+$").hasMatch(folded)) return false;
  if (!_vowel.hasMatch(folded)) return word.length <= 3 && word.contains('.');
  if (RegExp(r'(.)\1\1').hasMatch(folded)) return false;
  // "aRTe", "eAN": a capital after a small letter, McCarthy and DeLillo aside.
  return !RegExp(r'^.?\p{Ll}\p{Lu}|\p{Ll}\p{Lu}.*\p{Ll}\p{Lu}|\p{Ll}\p{Lu}+$', unicode: true)
          .hasMatch(word) ||
      RegExp(r"^(Mc|Mac|De|La|Le|O'|D')\p{Lu}(\p{Ll}+|\p{Lu}+)$", unicode: true).hasMatch(word);
}

void _markNoise(List<_Row> rows) {
  final opens = RegExp(r'''^["„“”«‘']''');
  final closes = RegExp(r'''["“”»’'][.,]?$''');
  // The largest line is the title even when a scratch before it was read as a
  // quotation mark.
  final largest = rows.fold<_Row?>(
      null, (m, r) => m == null || r.prominence > m.prominence ? r : m);
  final largestSize = [
    for (final r in rows)
      if ((r.box.confidence ?? 1) > 0.6 || r == largest) r.size,
  ].fold(0.0, math.max);
  var inQuote = 0;
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    final folded = row.folded.replaceAll(RegExp(r'^[^a-z0-9]+|[^a-z0-9]+$'), '');
    // A quotation is small print. Marks around large type are the title's own:
    // Albert Camus et « L'Étranger ».
    final large = row.size > largest!.size * 0.6;
    if (opens.hasMatch(row.text)) inQuote = 1;
    if (large) inQuote = 0;
    if (inQuote > 0) {
      row.noise = row.quoted = true;
      // A quotation is a few lines; one whose end was not read must not swallow
      // the cover.
      inQuote = closes.hasMatch(row.text.substring(1)) || inQuote >= 5 ? 0 : inQuote + 1;
    } else if (!large &&
        closes.hasMatch(row.text) &&
        row.words.length > 1) {
      row.noise = row.quoted = true;
    } else if (_isPublisher(folded) &&
            (rows.length == 1 || row.size < largestSize * 0.8) ||
        !large && kindOfBook.hasMatch(folded) ||
        _isImprint(folded) ||
        placeOfPublication.hasMatch(folded) ||
        blurb.hasMatch(row.folded) ||
        price.hasMatch(row.text)) {
      row.noise = true;
    }
    // "Traducere din limba germană de / DESPINA NAGHI"
    if (i > 0 && _byAnother.hasMatch(rows[i - 1].folded) && row.words.length < 5) {
      row.noise = true;
    }
    // Whoever said it is named right underneath, in type no larger.
    if (!row.quoted && i > 0 && rows[i - 1].quoted && row.size < rows[i - 1].size * 1.35) {
      row.noise = true;
    }
  }
}

/// Announces somebody who is not the author.
final _byAnother = RegExp(r'traduce|traducator|translat|traduit|ubersetz|prefat|'
    r'postfat|foreword|introduction by|introducere de|ilustrat|illustrat|coperta');

final _squeezedPublishers = {
  for (final name in publishers) name.replaceAll(RegExp('[^a-z0-9]'), ''),
};

/// Whether [folded] is a publisher's name, spaces aside ("HUMAN ITAS") and give
/// or take a letter in a long one ("Cartea Româncască").
bool _isPublisher(String folded) {
  final name = folded.replaceAll(RegExp('[^a-z0-9]'), '');
  if (_squeezedPublishers.contains(name)) return true;
  return name.length >= 8 &&
      _squeezedPublishers.any((p) => p.length >= 8 && _oneLetterApart(name, p));
}

/// Whether one letter changed, added or left out turns [a] into [b].
bool _oneLetterApart(String a, String b) {
  if ((a.length - b.length).abs() > 1) return false;
  var i = 0;
  while (i < a.length && i < b.length && a[i] == b[i]) {
    i++;
  }
  final restA = a.substring(i), restB = b.substring(i);
  String tail(String s) => s.isEmpty ? s : s.substring(1);
  return tail(restA) == tail(restB) || tail(restA) == restB || restA == tail(restB);
}

/// "Roman · Diogenes": the kind of book and its publisher on one line.
bool _isImprint(String folded) {
  final cut = folded.split(RegExp('[^a-z0-9]+'));
  for (var i = 1; i < cut.length; i++) {
    if (kindOfBook.hasMatch(cut.take(i).join(' ')) &&
        publishers.contains(cut.skip(i).join(' '))) {
      return true;
    }
  }
  return false;
}

// --- Names -------------------------------------------------------------------

class _Name {
  _Name(this.rows, this.names, this.score);

  final List<_Row> rows;
  final List<String> names;

  /// 0.4 for "two capitalised words", 0.7 and up for something that is a name.
  final double score;

  bool get strong => score >= 0.7;
  double get size => rows.map((r) => r.size).reduce(math.max);
}

final _initial = RegExp(r'^\p{Lu}\.?$', unicode: true);
final _capitalised = RegExp(r"^\p{Lu}[\p{L}'’.\-]+$", unicode: true);

/// Reads [text] as one or more people, or returns null.
(List<String>, double)? _asNames(String text) {
  // "J.K.ROWLING" -> "J. K. ROWLING"
  var spaced = text.replaceAllMapped(
      RegExp(r'(?<![\p{L}])(\p{Lu}\.)(?=\p{Lu})', unicode: true), (m) => '${m[1]} ');
  var tokens = spaced.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  // What a recogniser made of a flourish after the name.
  if (tokens.length > 2 && RegExp(r'^\d$').hasMatch(tokens.last)) tokens.removeLast();
  if (tokens.length < 2) return null;

  final by = foldText(tokens.first).replaceAll(':', '');
  final announced = byWords.contains(by);
  if (announced) tokens = tokens.sublist(1);

  final groups = <List<String>>[[]];
  for (final token in tokens) {
    if (groups.last.isNotEmpty &&
        (andWords.contains(foldText(token)) && foldText(token) != 'y' || token == '/')) {
      groups.add([]);
      continue;
    }
    final comma = token.endsWith(',') || token.endsWith(';');
    groups.last.add(comma ? token.substring(0, token.length - 1) : token);
    if (comma) groups.add([]);
  }
  if (groups.last.isEmpty) groups.removeLast();
  // Two people on one line with nothing between them but colour.
  if (groups.length == 1 && groups.single.length == 4) {
    final g = groups.single;
    if (_isGiven(g[0]) && !_isGiven(g[1]) && _isGiven(g[2]) && !_isGiven(g[3])) {
      groups
        ..clear()
        ..addAll([g.sublist(0, 2), g.sublist(2)]);
    }
  }

  final names = <String>[];
  var score = 1.0;
  for (final group in groups) {
    final one = _nameScore(group, announced: announced, of: by == 'de');
    if (one == null) return null;
    score = math.min(score, one);
    names.add(_nameCase(group));
  }
  return names.isEmpty || names.length > 4 ? null : (names, score);
}

bool _isGiven(String token) =>
    foldText(token).split('-').any(givenNames.contains);

/// How much [tokens] look like one person, or null for not at all. [of]: the
/// announcement was "de", which is also just "of" ("de América Latina"), so it
/// proves nothing without a given name.
double? _nameScore(List<String> tokens, {required bool announced, required bool of}) {
  if (tokens.isEmpty || tokens.length > 5) return null;
  if (tokens.length == 1 && !announced) return null;
  var real = 0;
  for (var i = 0; i < tokens.length; i++) {
    final token = tokens[i], folded = foldText(token);
    if (_initial.hasMatch(token)) {
      if (functionWords.contains(folded)) return null; // "A Brief"
      if (i == tokens.length - 1) return null;
      continue;
    }
    if (i > 0 && i < tokens.length - 1 && nameParticles.contains(folded)) continue;
    if (functionWords.contains(folded) && !(_isGiven(token) && i == 0)) return null;
    // "by markus zusak": announced, a name may be set in small letters.
    final shaped = announced
        ? RegExp(r"^[\p{L}'’.\-]{2,}$", unicode: true).hasMatch(token)
        : _capitalised.hasMatch(token) ||
            i == 0 && token.length > 3 && _isGiven(token); // "matt Haig"
    if (!shaped) return null;
    real++;
  }
  if (real == 0 || real > 4) return null;
  final given = _isGiven(tokens.first) ||
      (tokens.length > 2 && _initial.hasMatch(tokens.first) && _isGiven(tokens[1]));
  final initials = tokens.any(_initial.hasMatch);
  if (tokens.length == 1) return !of && _capitalised.hasMatch(tokens.single) ? 0.7 : null;
  if (announced && !given && !initials && !tokens.every(_capitalised.hasMatch)) return null;
  return 0.4 +
      (given ? 0.4 : 0) +
      (initials ? 0.35 : 0) +
      (announced && (!of || given || initials) ? 0.35 : 0);
}

bool _adjacent(_Row above, _Row below, {double reach = 1.1}) {
  final gap = below.box.top - above.box.bottom;
  if (gap > math.max(above.size, below.size) * reach) return false;
  final overlap = math.min(above.box.right, below.box.right) -
      math.max(above.box.left, below.box.left);
  return overlap > -math.min(above.size, below.size);
}

List<_Name> _nameCandidates(List<_Row> rows) {
  final found = <_Name>[];
  final whole = <int>{};
  final free = [for (final r in rows) if (!r.noise) r];

  for (var i = 0; i < free.length; i++) {
    final read = _asNames(free[i].text);
    if (read == null) continue;
    if (read.$2 >= 0.7) whole.add(i);
    found.add(_Name([free[i]], read.$1, read.$2));
  }

  // A name over two or three lines: LUCIAN / BOIA. The first must be a given
  // name (or "by"), or any two one-word lines would do.
  for (var i = 0; i < free.length; i++) {
    final first = free[i];
    // "ION MIHAI" is a name, and half of ION MIHAI / PACEPA.
    final open = first.words.length == 2 && first.text.split(' ').every(_isGiven);
    if (whole.contains(i) && !open) continue;
    final only = byWords.contains(first.folded);
    if (!only && !(first.words.length <= 2 && _isGiven(first.text.split(' ').first))) {
      continue;
    }
    for (final count in only ? const [2, 3] : const [3, 2]) {
      // Specks between the two lines do not separate them.
      final part = [
        first,
        ...free.skip(i + 1).where((r) => r.size > first.size * 0.35).take(count - 1),
      ];
      if (part.length < count) continue;
      final largest = part.map((r) => r.size).reduce(math.max);
      final fits = [
        for (var k = 1; k < count; k++)
          (only || !whole.contains(free.indexOf(part[k]))) &&
              part[k].words.length <= (only ? 4 : 2) &&
              part[k].size > largest * 0.4 &&
              _adjacent(part[k - 1], part[k], reach: 1.7),
      ].every((ok) => ok);
      if (!fits) continue;
      // "HAIL MARY / ANDY / WEIR": a first name in the middle starts the name.
      final after = free
          .skip(free.indexOf(part[1]) + 1)
          .where((r) => r.size > first.size * 0.35)
          .firstOrNull;
      if (!only &&
          part[1].words.length == 1 &&
          _isGiven(part[1].text) &&
          after != null &&
          after.words.length == 1 &&
          !_isGiven(after.text) &&
          _adjacent(part[1], after, reach: 1.7)) {
        continue;
      }
      if (open && (count == 3 || part[1].size < first.size * 0.7 ||
          part[1].words.length > 1 || _isCaps(part[1].text) != _isCaps(first.text))) {
        continue;
      }
      final read = _asNames(part.map((r) => r.text).join(' '));
      if (read == null || read.$2 < 0.7) continue;
      // The third line of "MARIN / PREDA / Moromeții" is the title: a name of
      // three lines is set alike, and leaves something to be the title.
      if (!only && count == 3) {
        final alike = _isCaps(part[1].text) == _isCaps(part[2].text);
        final rest = free.where((r) => !part.contains(r) && r.size > largest * 0.35);
        if (!alike || rest.isEmpty) continue;
      }
      found.add(_Name(part, read.$1, read.$2));
      break;
    }
  }

  // "NEIL GAIMAN AND / TERRY PRATCHETT"
  for (final a in [...found]) {
    if (!RegExp(r' (and|&|si|und|et)$').hasMatch(a.rows.last.folded)) continue;
    for (final b in [...found]) {
      if (a != b && free.indexOf(b.rows.first) == free.indexOf(a.rows.last) + 1) {
        found.add(_Name([...a.rows, ...b.rows], [...a.names, ...b.names],
            math.max(a.score, b.score) + 0.35));
      }
    }
  }

  // "ANDYWEIR", when nothing better turned up.
  if (!found.any((n) => n.strong)) {
    for (final row in free) {
      if (_unglued(row.text) case final name?) found.add(_Name([row], [name], 0.7));
    }
  }

  // "HARRY POTTER / and the Goblet of Fire": what goes on in the next line is a
  // title, unless it goes on with another author.
  return [
    for (final name in found)
      if (!_goesOn(name, free)) name,
  ];
}

/// "ANDYWEIR" as "Andy Weir": one word that starts with a first name, unless
/// what is left is the ending of a surname (JOHNSON, IONESCU).
String? _unglued(String text) {
  if (text.contains(' ') || text.length < 8) return null;
  final folded = foldText(text);
  if (folded.length != text.length || !RegExp(r'^[a-z]+$').hasMatch(folded)) return null;
  for (var cut = folded.length - 4; cut >= 4; cut--) {
    if (!givenNames.contains(folded.substring(0, cut))) continue;
    if (RegExp('^(son|sen|sson|escu|eanu|aru|ovici|ov|ova|enko|ian|iana|ez|'
            'opoulos|ini|elli|ism|ist|ele|ilor|ului)')
        .hasMatch(folded.substring(cut))) {
      return null;
    }
    return _nameCase([text.substring(0, cut), text.substring(cut)]);
  }
  return null;
}

bool _goesOn(_Name name, List<_Row> rows) {
  final at = rows.indexOf(name.rows.last) + 1;
  if (at >= rows.length || !_adjacent(name.rows.last, rows[at])) return false;
  final next = rows[at];
  if (byWords.contains(foldText(name.rows.first.text.split(' ').first))) return false;
  if (byWords.contains(next.words.firstOrNull)) {
    // "Two Words / de Marin Preda": announced below, so not a name here. And
    // "Cien Años / de Soledad" goes on, but after a certain name "De ce este
    // România altfel?" is where the title starts.
    if (_asNames(next.text) != null || !name.strong) return true;
  }
  if (!linkWords.contains(next.words.firstOrNull)) return false;
  // "de" alone after a name leads to nothing but another one.
  if (next.words.length == 1 && at + 1 == rows.length) return false;
  return next.isFunctionOnly || _asNames(next.text.split(' ').skip(1).join(' ')) == null;
}

List<_Name> _chooseAuthors(List<_Row> rows, List<_Name> names) {
  if (names.isEmpty) return const [];
  double best(Iterable<_Row> of) =>
      of.fold(0, (m, r) => math.max(m, r.noise ? 0 : r.prominence));

  final strong = [for (final n in names) if (n.strong) n]
    ..sort((a, b) => b.size.compareTo(a.size));
  if (strong.isNotEmpty) {
    final inNames = {for (final n in strong) ...n.rows};
    final other = best(rows.where((r) => !inNames.contains(r)));
    var author = strong.first;
    // "by X", or "X and / Y": nothing else is written like that.
    final announced = [for (final n in strong) if (n.score >= 1.1) n];
    if (announced.isNotEmpty) {
      author = announced.first;
    } else if (strong.length > 1 && other < author.size * 0.3) {
      // Nothing but names: "ANNA KARENINA / Lev Tolstoi". The larger one is
      // the title, unless both are the same size.
      author = strong[1];
    }
    // A second author stands near the first, in the same type.
    int apart(_Name n) =>
        (rows.indexOf(n.rows.first) - rows.indexOf(author.rows.first)).abs();
    final also = [
      for (final n in strong)
        if (n != author &&
            author.names.length == 1 &&
            other >= author.size * 0.3 &&
            n.size > author.size * 0.8 &&
            n.size < author.size * 1.25 &&
            !n.names.any(author.names.contains) &&
            apart(n) <= 3)
          n,
    ]..sort((a, b) => apart(a).compareTo(apart(b)));
    return [author, ...also.take(1)]
      ..sort((a, b) => a.rows.first.box.top.compareTo(b.rows.first.box.top));
  }

  // Only "two capitalised words": good enough when something else is plainly
  // the title, and it stands apart at the head or the foot of the cover.
  final weak = [
    for (final n in names)
      if (best(rows.where((r) => !n.rows.contains(r))) >= n.size * 0.6) n,
  ]..sort((a, b) => b.size.compareTo(a.size));
  if (weak.isEmpty) return const [];
  final largest = best(rows);
  final free = [for (final r in rows) if (!r.noise) r];
  // "PRIMUL RĂZBOI" right above "MONDIAL" in the same type is half a title.
  bool joined(_Name n) => free.any((r) =>
      !n.rows.contains(r) &&
      math.min(r.size, n.size) > math.max(r.size, n.size) * 0.7 &&
      (_adjacent(n.rows.last, r) && r.box.top > n.rows.last.box.top ||
          _adjacent(r, n.rows.first) && r.box.top < n.rows.first.box.top));
  final apart = [
    for (final n in weak)
      if (!joined(n) &&
          (n.rows.first == free.first || n.rows.last == free.last) &&
          n.size > largest * 0.3)
        n,
  ];
  if (apart.isEmpty) return const [];
  return [apart.last];
}

// --- Title -------------------------------------------------------------------

String _chooseTitle(List<_Row> rows, List<_Name> authors, List<_Name> names) {
  final taken = {for (final a in authors) ...a.rows};
  final authorNames = {for (final a in authors) ...a.names};
  // The author's name again (a pattern of names, "Lucian Boia" on the spine).
  for (final n in names) {
    if (n.names.every(authorNames.contains)) taken.addAll(n.rows);
  }
  var free = [for (final r in rows) if (!r.noise && !taken.contains(r)) r];
  if (free.isEmpty) {
    // Everything looked like a blurb. A title may well say "Million"; better
    // that than nothing, but never a quote or a publisher.
    free = [
      for (final r in rows)
        if (!taken.contains(r) &&
            !r.quoted &&
            r.words.length <= 5 &&
            !_isPublisher(r.folded) &&
            !kindOfBook.hasMatch(r.folded) &&
            !_isImprint(r.folded) &&
            !placeOfPublication.hasMatch(r.folded) &&
            !_isbnLabel.hasMatch(r.text) &&
            !price.hasMatch(r.text))
          r,
    ];
  }
  if (free.isEmpty) return '';

  final seed = free.reduce((a, b) => b.prominence > a.prominence ? b : a);
  final block = [seed];

  bool belongs(_Row above, _Row below, _Row candidate) {
    if (!_adjacent(above, below)) return false;
    final ratio = math.min(candidate.size, seed.size) / math.max(candidate.size, seed.size);
    if (ratio >= 0.72) return true;
    if (candidate.isFunctionOnly) return ratio > 0.2 && candidate.size < seed.size;
    if (below.startsWithLink && below == candidate) return ratio > 0.2;
    // "DE CE ESTE" cannot be the end of it.
    return functionWords.contains(above.words.lastOrNull) && ratio > 0.35;
  }

  // Small print beside or between the lines of a title does not end it: how far
  // apart its lines may be is [_adjacent]'s business.
  bool passes(_Row row) =>
      !taken.contains(row) && row.size < seed.size * (row.noise ? 0.45 : 0.2);

  final at = rows.indexOf(seed);
  for (var i = at - 1; i >= 0 && block.length < 7; i--) {
    if (passes(rows[i])) continue;
    if (!free.contains(rows[i]) || !belongs(rows[i], block.first, rows[i])) break;
    block.insert(0, rows[i]);
  }
  for (var i = at + 1; i < rows.length && block.length < 7; i++) {
    if (passes(rows[i])) continue;
    if (!free.contains(rows[i]) || !belongs(block.last, rows[i], rows[i])) break;
    block.add(rows[i]);
  }
  // "of a" dangling at the end belongs to something that was not read.
  while (block.length > 1 && block.last.isFunctionOnly && block.last.size < seed.size * 0.7) {
    block.removeLast();
  }

  final text = block
      .map((r) => r.text)
      .join(' ')
      .replaceAll(RegExp(r'''^["'„“”«‘’]+|["'„“”»‘’.,;:]+$'''), '')
      .trim();
  return titleCase(text);
}

// --- Capitals ----------------------------------------------------------------

/// A title as it would be written in a catalogue: ALL CAPS become ordinary
/// capitals, a title set in small letters gets its first one. A title that
/// already mixes the two is left as printed.
String titleCase(String text) {
  final words = text.split(' ');
  final caps = words.where(_isCaps).length;
  final cased = words.where((w) => _letters.allMatches(w).length > 1).length;
  if (caps == 0) return _firstUpper(text);
  // "HARRY POTTER and the Goblet of Fire": lower the shouted part, but leave
  // the short ones in a mixed title alone, which may be initials (USA, IBM).
  final mixed = caps < cased * 0.5;

  final folded = [for (final w in words) foldText(w).replaceAll(RegExp("[^a-z0-9']"), '')];
  // Romanian, French, Spanish and Italian capitalise the first word only.
  final sentence = folded.any(sentenceCaseWords.contains) &&
          !folded.any(const {'the', 'and', 'of', 'der', 'und'}.contains) ||
      text.contains(RegExp('[ăâîșțşţéèñ]', caseSensitive: false)) ||
      folded.any((w) => w.length > 5 && RegExp(r'(ului|ilor|elor)$').hasMatch(w));
  final out = <String>[];
  for (var i = 0; i < words.length; i++) {
    if (!_isCaps(words[i]) && (mixed || words[i].length > 1) ||
        mixed && words[i].length < 4) {
      out.add(words[i]);
      continue;
    }
    final name = givenNames.contains(folded[i]) || properNouns.contains(folded[i]);
    final afterName = i > 0 && _isGiven(words[i - 1]) && !functionWords.contains(folded[i]);
    final roman = _romanNumeral.hasMatch(words[i]);
    final capital = i == 0 ||
        words[i - 1].endsWith(':') ||
        name && !functionWords.contains(folded[i]) ||
        (sentence ? afterName : !minorWords.contains(folded[i]));
    if (roman && !(sentence && words[i] == 'I')) {
      out.add(words[i]);
    } else {
      out.add(capital ? _capital(words[i]) : words[i].toLowerCase());
    }
  }
  return _firstUpper(out.join(' '));
}

bool _isCaps(String word) =>
    _letters.allMatches(word).length > 1 && word == word.toUpperCase();

String _firstUpper(String text) {
  final first = _letters.firstMatch(text);
  if (first == null || first.start > 2) return text;
  return text.replaceRange(first.start, first.end, first[0]!.toUpperCase());
}

/// "CĂRTĂRESCU" -> "Cărtărescu", "POPESCU-ȚĂRANU" -> "Popescu-Țăranu",
/// "MCEWAN" -> "McEwan", "O'BRIEN" -> "O'Brien".
String _capital(String word) => word.toLowerCase().replaceAllMapped(
    RegExp(r"(^[od]['’]|^mc(?=\p{L}{3})|^|[-/])([^\p{L}]*)(\p{L})", unicode: true),
    (m) => '${_firstUpper(m[1]!)}${m[2]}${m[3]!.toUpperCase()}');

String _nameCase(List<String> tokens) {
  final out = StringBuffer();
  for (var i = 0; i < tokens.length; i++) {
    final token = tokens[i].replaceAll(RegExp(r'[,;:]+$'), '');
    final previousInitial = i > 0 && tokens[i - 1].endsWith('.') && tokens[i - 1].length == 2;
    // "J. K. Rowling" as "J.K. Rowling", the way it is catalogued.
    if (i > 0 && !(previousInitial && _initial.hasMatch(token))) out.write(' ');
    if (_initial.hasMatch(token)) {
      out.write(token);
    } else if (i > 0 && nameParticles.contains(foldText(token)) && i < tokens.length - 1) {
      out.write(token.toLowerCase());
    } else {
      final plain = token.replaceAll(RegExp(r"[.'’]+$"), '');
      out.write(_isCaps(plain)
          ? _capital(plain)
          // "matt Haig", "McCARTHY"
          : _firstUpper(plain.replaceFirstMapped(
              RegExp(r'^(Mc|Mac)(\p{Lu})(\p{Lu}+)$', unicode: true),
              (m) => '${m[1]}${m[2]}${m[3]!.toLowerCase()}')));
    }
  }
  return out.toString();
}
