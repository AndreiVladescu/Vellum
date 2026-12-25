/// Which book of the library a spine is.
///
/// Spines are short, abbreviated and badly read, and a library is full of
/// books that look alike on the spine: the same author ten times over, titles
/// of one word. A wrong match is worse than none, because nobody checks what
/// looks settled. So a match counts as [MatchCertainty.sure] only when every
/// word of the title that carries meaning is there and no other book fits
/// nearly as well; everything short of that is a question for the person.
///
/// Pure Dart, on the device. The library never leaves it.
library;

import 'dart:math' as math;

import '../../data/title_match.dart';
import 'seen_shelf.dart';

/// A book of the library, reduced to what is printed on a spine.
class LibraryTitle {
  LibraryTitle({
    required this.id,
    required String title,
    String? subtitle,
    List<String> authors = const [],
  })  : _title = _Phrase(_mainTitle(title)),
        _rest = {
          ...matchWords(title),
          if (subtitle != null) ...matchWords(subtitle),
        },
        _surnames = [
          for (final a in authors)
            if (_surname(a) case final s?) _Phrase(s),
        ],
        _names = {for (final a in authors) ...matchWords(a)};

  final String id;
  final _Phrase _title;

  /// Every word of the full title and the subtitle.
  final Set<String> _rest;
  final List<_Phrase> _surnames;
  final Set<String> _names;

  /// What stands before the subtitle, which spines leave out.
  static String _mainTitle(String title) {
    final cut = title.split(RegExp(r'\s*[:(\[]|\s+[-–—]\s+|\.\s'));
    return matchWords(cut.first).join().length >= 3 ? cut.first : title;
  }

  static String? _surname(String author) {
    // "Cărtărescu, Mircea" and "Mircea Cărtărescu".
    final comma = author.indexOf(',');
    final words =
        matchWords(comma > 0 ? author.substring(0, comma) : author);
    if (words.isEmpty) return null;
    return comma > 0 ? words.join(' ') : words.last;
  }
}

enum MatchCertainty { sure, unsure }

/// One book a spine may be.
class SpineCandidate {
  const SpineCandidate(this.bookId, this.confidence);

  final String bookId;

  /// 0 to 1. Not a probability; [MatchCertainty] is what to act on.
  final double confidence;
}

class SpineMatch {
  const SpineMatch(this.candidates, this.certainty);

  static const none = SpineMatch([], MatchCertainty.unsure);

  /// Best first; at most a few. Empty when nothing in the library fits.
  final List<SpineCandidate> candidates;
  final MatchCertainty certainty;

  bool get isSure => candidates.isNotEmpty && certainty == MatchCertainty.sure;
  String? get bookId => isSure ? candidates.first.bookId : null;
}

/// Small words, in the languages people here have on their shelves, that say
/// nothing about which book it is.
const _small = {
  'the', 'a', 'an', 'of', 'and', 'to', 'in', 'on', 'at', 'for', 'with', 'by', //
  'from', 'is', 'it', 'or', 'as', 'we', 'i', 'my', 'your', 'his', 'her',
  'si', 'sau', 'de', 'din', 'la', 'cu', 'pe', 'un', 'o', 'al', 'ale', 'ai',
  'lui', 'despre', 'pentru', 'cel', 'cea',
  'le', 'les', 'des', 'du', 'et', 'une', 'der', 'die', 'das', 'und', 'ein',
  'eine', 'el', 'los', 'las', 'y', 'del', 'il', 'lo', 'gli', 'e', 'di', 'az',
};

/// Printed on spines, and part of no title: publishers and sales talk.
const _printer = {
  'penguin', 'vintage', 'books', 'press', 'classics', 'edition', 'editura', //
  'humanitas', 'polirom', 'nemira', 'corint', 'litera', 'trei', 'arthur',
  'harper', 'collins', 'harpercollins', 'random', 'house', 'oxford',
  'cambridge', 'university', 'chicago', 'microsoft', 'doubleday', 'norton',
  'bestseller', 'bestselling', 'york', 'times', 'author', 'publishing',
  'publishers', 'volume', 'paperback', 'macmillan', 'faber', 'bantam',
  'picador', 'hodder', 'pocket', 'signet', 'dover', 'scribner', 'knopf',
};

class _Phrase {
  _Phrase(String text) : words = matchWords(text) {
    letters = words.join();
    meaningful = [
      for (final w in words) !_small.contains(w) && w.isNotEmpty,
    ];
    if (!meaningful.contains(true)) {
      meaningful = [for (final _ in words) true];
    }
    codes = letters.codeUnits;
  }

  final List<String> words;
  late final String letters;
  late final List<int> codes;
  late List<bool> meaningful;

  int get weight {
    var sum = 0;
    for (final (i, w) in words.indexed) {
      if (meaningful[i]) sum += w.length;
    }
    return sum;
  }
}

/// How well a phrase is found in some print.
class _Found {
  const _Found(this.score, this.weakest, this.letters, this.first, this.last);
  static const no = _Found(0, 0, 0, 0, -1);

  /// Share of the phrase that is there, 0 to 1, small words counting little.
  final double score;

  /// The same for its worst meaningful word.
  final double weakest;

  /// Meaningful letters found.
  final double letters;

  /// The words of the print it was found in.
  final int first, last;
}

/// Letters a recogniser takes for one another.
const _alike = [
  'o0cdq', 'il1tj', 's5', 'b8', 'g96q', 'z2', 'uvy', 'nhrm', 'ceo', 'ae', //
  'fpt', 'vw', 'kx', 'hb',
];
final _alikePairs = {
  for (final group in _alike)
    for (final a in group.codeUnits)
      for (final b in group.codeUnits)
        if (a != b) (a << 16) | b,
};

/// The print on a spine, ready to be searched.
class _Print {
  _Print(this.words, this.sure) {
    final all = StringBuffer();
    for (final (i, w) in words.indexed) {
      starts.add(all.length);
      all.write(w);
      for (var k = 0; k < w.length; k++) {
        wordOf.add(i);
      }
    }
    codes = all.toString().codeUnits;
    boundary = List.filled(codes.length + 1, false);
    for (final s in starts) {
      boundary[s] = true;
    }
    boundary[codes.length] = true;
    final text = all.toString();
    for (var i = 0; i + 2 <= text.length; i++) {
      pairs.add(text.substring(i, i + 2));
    }
  }

  final List<String> words;

  /// How sure the recogniser was of each word.
  final List<double> sure;
  final starts = <int>[];
  final wordOf = <int>[];
  final pairs = <String>{};
  late final List<int> codes;
  late final List<bool> boundary;

  /// Looks for [phrase] anywhere, letting words be split, joined and
  /// misspelt. An edit-distance table with a free start and end in the print.
  _Found find(_Phrase phrase) {
    final m = phrase.codes.length, n = codes.length;
    if (m == 0 || n == 0) return _Found.no;
    var hits = 0;
    for (var i = 0; i + 2 <= m; i++) {
      if (pairs.contains(phrase.letters.substring(i, i + 2))) hits++;
    }
    if (hits < 0.35 * (m - 1)) return _Found.no;

    const gap = 1.0, off = 0.7;
    final width = n + 1;
    final cost = List<double>.filled((m + 1) * width, 0);
    final from = List<int>.filled((m + 1) * width, 0); // 1 both, 2 up, 3 left
    for (var j = 0; j <= n; j++) {
      cost[j] = boundary[j] ? 0 : off;
    }
    for (var i = 1; i <= m; i++) {
      final a = phrase.codes[i - 1];
      cost[i * width] = i * gap;
      from[i * width] = 2;
      for (var j = 1; j <= n; j++) {
        final b = codes[j - 1];
        final swap = a == b
            ? 0.0
            : _alikePairs.contains((a << 16) | b)
                ? 0.5
                : 1.0;
        var best = cost[(i - 1) * width + j - 1] + swap;
        var way = 1;
        final up = cost[(i - 1) * width + j] + gap;
        if (up < best) {
          best = up;
          way = 2;
        }
        final left = cost[i * width + j - 1] + gap;
        if (left < best) {
          best = left;
          way = 3;
        }
        cost[i * width + j] = best;
        from[i * width + j] = way;
      }
    }
    var end = 0;
    var least = double.infinity;
    for (var j = 0; j <= n; j++) {
      final c = cost[m * width + j] + (boundary[j] ? 0 : off);
      if (c < least) {
        least = c;
        end = j;
      }
    }

    // Back along the path, charging every word for its own mistakes.
    final wrong = List<double>.filled(phrase.words.length, 0);
    final wordAt = <int>[
      for (final (w, word) in phrase.words.indexed)
        for (var k = 0; k < word.length; k++) w,
    ];
    var i = m, j = end;
    if (!boundary[end]) wrong.last += off;
    while (i > 0) {
      final way = from[i * width + j];
      final here = cost[i * width + j];
      final next = switch (way) {
        1 => (i - 1) * width + j - 1,
        2 => (i - 1) * width + j,
        _ => i * width + j - 1,
      };
      wrong[wordAt[i - 1]] += here - cost[next];
      if (way != 3) i--;
      if (way != 2) j--;
    }
    if (!boundary[j]) wrong.first += off;

    var weight = 0.0, sum = 0.0, weakest = 1.0, letters = 0.0;
    for (final (w, word) in phrase.words.indexed) {
      final q = math.max(0.0, 1 - wrong[w] / word.length);
      final meaningful = phrase.meaningful[w];
      final part = word.length * (meaningful ? 1.0 : 0.25);
      weight += part;
      sum += part * q;
      if (meaningful) {
        weakest = math.min(weakest, q);
        letters += word.length * q;
      }
    }
    if (end <= j) return _Found.no;
    return _Found(sum / weight, weakest, letters, wordOf[j], wordOf[end - 1]);
  }
}

/// A photo with the books in it looked up.
class MatchedPhoto {
  const MatchedPhoto(this.photo, this.matches);

  /// Its books are not always the ones that went in: a spine that turned out
  /// to be two books has been divided.
  final SeenPhoto photo;

  /// By the book itself; every book of [photo] is in it.
  final Map<SeenBook, SpineMatch> matches;
}

class SpineMatcher {
  SpineMatcher(this.library)
      : _allNames = {for (final b in library) ...b._names};

  final List<LibraryTitle> library;

  /// Every word of every author's name in the library.
  final Set<String> _allNames;

  /// How many titles each word is in: "cookbook" says little about which.
  late final Map<String, int> _titlesWith = () {
    final out = <String, int>{};
    for (final b in library) {
      for (final w in b._title.words.toSet()) {
        out[w] = (out[w] ?? 0) + 1;
      }
    }
    return out;
  }();

  /// Looks up every book in [photo].
  MatchedPhoto matchPhoto(SeenPhoto photo) {
    final matches = <SeenBook, SpineMatch>{};
    final shelves = [
      for (final shelf in photo.shelves)
        SeenShelf(
          box: shelf.box,
          ornaments: shelf.ornaments,
          dividers: shelf.dividers,
          books: [
            for (final book in shelf.books)
              for (final (one, found) in _matchParts(book))
                () {
                  matches[one] = found;
                  return one;
                }(),
          ],
        ),
    ];

    // The same book twice on a shelf is rare, a misreading is not: the poorer
    // of the two becomes a question.
    final best = <String, double>{};
    for (final m in matches.values.where((m) => m.isSure)) {
      final c = m.candidates.first;
      best[c.bookId] = math.max(best[c.bookId] ?? 0, c.confidence);
    }
    for (final MapEntry(key: book, value: m) in matches.entries.toList()) {
      if (m.isSure && m.candidates.first.confidence < best[m.bookId]! - 0.06) {
        matches[book] = SpineMatch(m.candidates, MatchCertainty.unsure);
      }
    }
    return MatchedPhoto(
      SeenPhoto(
        width: photo.width,
        height: photo.height,
        shelves: shelves,
        by: photo.by,
        around: photo.around,
      ),
      matches,
    );
  }

  /// [seen], or its lines one by one when they are clearly different books.
  List<(SeenBook, SpineMatch)> _matchParts(SeenBook seen) {
    final whole = match(seen);
    if (seen.parts.length < 2) return [(seen, whole)];
    final parts = [for (final part in seen.parts) (part, match(part))];
    final books = {for (final (_, m) in parts) ?m.bookId};
    if (books.isEmpty || books.length == 1 && whole.isSure) {
      return [(seen, whole)];
    }
    if (books.length == 1) {
      // One line settles it; the others put the whole in doubt.
      final sure = parts.firstWhere((p) => p.$2.isSure);
      return [(seen, sure.$2)];
    }
    return [
      for (final (part, m) in parts)
        if (m.isSure) (part, m),
    ];
  }

  /// Which books [seen] may be.
  SpineMatch match(SeenBook seen) {
    final prints = _printsOf(seen);
    if (prints.isEmpty) return SpineMatch.none;
    final scored = <_Scored>[];
    for (final book in library) {
      final s = _score(book, prints);
      if (s != null) scored.add(s);
    }
    if (scored.isEmpty) return SpineMatch.none;
    // One that is settled before one that fits a little better but leaves
    // something open.
    double rank(_Scored s) => s.confidence + (s.sure ? 0.1 : 0);
    scored.sort((a, b) => rank(b).compareTo(rank(a)));
    final best = scored.first;
    // The same words fit a second book as well: "Twisted Love" and "Twisted
    // Lies" on a spine that says "twisted L...".
    final close = scored.skip(1).any((o) =>
        o.confidence > best.confidence - 0.08 &&
        best.letters <= o.letters + 2);
    return SpineMatch(
      [for (final s in scored.take(5)) SpineCandidate(s.book.id, s.confidence)],
      best.sure && !close ? MatchCertainty.sure : MatchCertainty.unsure,
    );
  }

  /// What the spines in [leftovers] may be, given that the books in [expected]
  /// should stand on this shelf and none of them was seen.
  ///
  /// Knowing what to look for, half a title or the author's name is enough to
  /// ask about, though never to settle anything. A spine gets a book only when
  /// what was read points at that one, and a book gets only the spine that fits
  /// it best.
  Map<SeenBook, String> askAbout(
      Iterable<SeenBook> leftovers, Set<String> expected) {
    final books = [for (final b in library) if (expected.contains(b.id)) b];
    final claims = <String, (SeenBook, double)>{};
    if (books.isEmpty) return const {};
    for (final seen in leftovers) {
      final prints = _printsOf(seen);
      if (prints.isEmpty) continue;
      LibraryTitle? best;
      var most = 0.0, second = 0.0;
      for (final book in books) {
        final score = _hint(book, prints);
        if (score > most) {
          second = most;
          most = score;
          best = book;
        } else {
          second = math.max(second, score);
        }
      }
      if (best == null || second > most - 2) continue;
      if (most > (claims[best.id]?.$2 ?? 0)) claims[best.id] = (seen, most);
    }
    return {
      for (final MapEntry(key: id, value: (seen, _)) in claims.entries) seen: id,
    };
  }

  /// How strongly [prints] hint at [book], in letters; 0 for not at all.
  double _hint(LibraryTitle book, List<_Print> prints) {
    final title = book._title;
    final words = [
      for (final (i, w) in title.words.indexed)
        if (title.meaningful[i] && w.length >= 4) _Phrase(w),
    ];
    // Clear words that belong to neither title nor author: another book's title,
    // most likely.
    int strange(_Print print, Set<int> used) {
      var sum = 0;
      for (final (i, w) in print.words.indexed) {
        if (w.length < 4 || print.sure[i] < 0.6 || used.contains(i)) continue;
        if (_printer.contains(w) || w.contains(RegExp(r'\d'))) continue;
        if (_isNameOf(book, w)) continue;
        if (book._rest.any((n) => n == w || oneLetterOff(n, w))) continue;
        sum += w.length;
      }
      return sum;
    }

    var best = 0.0;
    int? overall;
    for (final print in prints) {
      final used = <int>{};
      double lookFor(_Phrase what) {
        final f = print.find(what);
        if (f.score < (what.letters.length < 6 ? 0.9 : 0.74)) return 0;
        for (var i = f.first; i <= f.last; i++) {
          if (print.sure[i] < 0.4) return 0;
        }
        used.addAll([for (var i = f.first; i <= f.last; i++) i]);
        return f.letters;
      }

      var inTitle = 0.0, byAuthor = 0.0;
      var telling = false;
      for (final w in words) {
        final letters = lookFor(w);
        inTitle += letters;
        if (letters > 0 && _titlesWith[w.letters] == 1) telling = true;
      }
      for (final name in book._surnames) {
        if (name.letters.length >= 4) {
          byAuthor = math.max(byAuthor, lookFor(name));
        }
      }
      if (inTitle == 0 && byAuthor == 0) continue;
      var against = strange(print, used);
      final half = inTitle >= 0.5 * title.weight;
      final bool enough;
      if (inTitle > 0 && byAuthor > 0) {
        enough = half || against < 6;
      } else {
        // One line of a spine may be the author alone; the others count too.
        against = math.max(
            against, overall ??= strange(prints.first, const {}) - inTitle.ceil());
        enough = inTitle > 0
            ? half && telling && inTitle >= 5 && against < inTitle
            : against < 4;
      }
      if (enough) best = math.max(best, inTitle + byAuthor - 0.5 * against);
    }
    return best;
  }

  /// Whether [seen] was read well enough to say it is a book the library does
  /// not have. Not when all there is to it is an author of the library's, whose
  /// book it may well be, or a few letters, a number or a publisher's name.
  bool saysEnough(SeenBook seen) {
    if (!seen.isReadable) return false;
    final prints = _printsOf(seen);
    if (prints.isEmpty) return false;
    final print = prints.first;
    // What a model took for a title counts however short it is.
    final named = seen.title.isNotEmpty;
    final words = [
      for (final (i, w) in print.words.indexed)
        if (named ||
            w.length >= 3 &&
                print.sure[i] >= 0.5 &&
                !_printer.contains(w) &&
                !w.contains(RegExp(r'\d')))
          w,
    ];
    if (!named && words.fold(0, (n, w) => n + w.length) < 5) return false;
    return !library.any((b) =>
        words.every((w) => _isNameOf(b, w)) &&
        words.any((w) => b._surnames.any((s) =>
            s.letters == w || s.letters.length > 3 && oneLetterOff(s.letters, w))));
  }

  /// Whether [word] is a name of one of [book]'s authors, give or take what a
  /// recogniser does to it: "ichaet" is Michael.
  static bool _isNameOf(LibraryTitle book, String word) => book._names.any((n) =>
      n == word ||
      n.length > 3 && oneLetterOff(n, word) ||
      n.length > 5 &&
          (n.length - word.length).abs() <= 1 &&
          _Print([word], const [1]).find(_Phrase(n)).score >= 0.7);

  List<_Print> _printsOf(SeenBook seen) {
    final out = <_Print>[];
    void add(List<(String, double)> print) {
      final words = <String>[], trust = <double>[];
      for (final (text, sure) in print) {
        for (final w in matchWords(text)) {
          words.add(w);
          trust.add(sure);
        }
      }
      if (words.isNotEmpty) out.add(_Print(words, trust));
    }

    if (seen.title.isNotEmpty) add([('${seen.title} ${seen.author}', 0.9)]);
    for (final reading in seen.readings) {
      add(reading.words);
    }
    if (seen.text.isNotEmpty && seen.readings.isEmpty) add([(seen.text, 0.7)]);
    return out;
  }

  _Scored? _score(LibraryTitle book, List<_Print> prints) {
    var title = _Found.no;
    _Print? where;
    var author = 0.0, authorLetters = 0;
    for (final print in prints) {
      final f = print.find(book._title);
      if (f.score + f.weakest * 0.2 > title.score + title.weakest * 0.2) {
        title = f;
        where = print;
      }
    }
    if (where == null || title.score < 0.5) return null;
    for (final print in prints) {
      for (final name in book._surnames) {
        if (name.letters.length < 3) continue;
        final f = print.find(name);
        final least = name.letters.length < 6 ? 0.85 : 0.72;
        if (f.score >= least && f.score > author) {
          author = f.score;
          authorLetters = name.letters.length;
        }
      }
    }

    // A title that is somebody's name, "Ludwig Wittgenstein" or "Jamie
    // Oliver", stands on every book by them as well. It may be that book when
    // the spine says nothing else, and even then the rest may not have been
    // read: always a question.
    final isName = [
      for (final (i, w) in book._title.words.indexed)
        if (book._title.meaningful[i]) w,
    ].every(_allNames.contains);
    if (isName) author = 0;

    // Letters that speak for this book.
    final evidence = title.letters + 0.7 * author * authorLetters;
    // Print beside the title that belongs to nothing we know of the book: "The
    // Scarpetta Factor" is not "Scarpetta".
    var beside = 0;
    bool stranger(int at, [_Print? of]) {
      final print = of ?? where!;
      final w = print.words[at];
      if (w.length < 4 || print.sure[at] < 0.6 || _printer.contains(w)) {
        return false;
      }
      if (RegExp(r'\d').hasMatch(w)) return false;
      bool known(Set<String> set) =>
          set.contains(w) || set.any((k) => k.length > 3 && oneLetterOff(k, w));
      return !known(book._rest) && !known(book._names);
    }

    if (isName &&
        prints.any((p) =>
            [for (var i = 0; i < p.words.length; i++) i].any((i) => stranger(i, p)))) {
      return null;
    }
    for (final way in const [-1, 1]) {
      var at = way < 0 ? title.first - 1 : title.last + 1;
      bool inside() => at >= 0 && at < where!.words.length;
      // "Elric of Melniboné": the word after the small one counts.
      while (inside() && _small.contains(where.words[at])) {
        at += way;
      }
      if (inside() && stranger(at)) {
        beside++;
      }
    }

    // One word, or two little ones, are part of many other titles.
    final short = book._title.weight < 10 ||
        book._title.meaningful.where((m) => m).length == 1;
    final sure = !isName &&
        title.score >= (author > 0 ? 0.8 : 0.85) &&
        title.weakest >= (author > 0 ? 0.6 : 0.68) &&
        (evidence >= 8 || (evidence >= 6 && title.score > 0.95 && author > 0)) &&
        !(short && beside > 0);
    final confidence = (title.score * 0.6 +
            title.weakest * 0.2 +
            math.min(1, evidence / 16) * 0.1 +
            author * 0.1 -
            (short && beside > 0 ? 0.1 : 0))
        .clamp(0.0, 1.0);
    // Worth asking about, or noise that happens to look like a title.
    if (!sure &&
        (confidence < 0.62 ||
            title.weakest < 0.4 ||
            evidence < 5 ||
            short && author == 0 && beside > 0 && title.score < 0.9)) {
      return null;
    }
    return _Scored(book, confidence, evidence, sure);
  }
}

class _Scored {
  const _Scored(this.book, this.confidence, this.letters, this.sure);

  final LibraryTitle book;
  final double confidence;
  final double letters;
  final bool sure;
}
