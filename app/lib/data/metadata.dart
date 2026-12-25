import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../add_book/isbn.dart';
import 'language.dart';
import 'library_catalogues.dart';
import 'title_match.dart';

/// One edition/work found by an online metadata search. The same shape is
/// produced by every source (Open Library, Google Books), so the rest of the
/// app doesn't care where a result came from.
class BookSearchResult {
  const BookSearchResult({
    required this.workKey,
    required this.title,
    this.subtitle,
    this.authors = const [],
    this.firstPublishYear,
    this.isbn,
    this.coverId,
    this.coverUrl,
    this.description,
    this.subjects = const [],
    this.publisher,
    this.pageCount,
    this.language,
    this.isbns = const [],
    this.sources = const [],
    this.otherCovers = const [],
    this.confirmed = true,
  });

  /// Open Library work key, e.g. "/works/OL45883W". Empty for other sources;
  /// used to fetch the full description lazily (see [OpenLibraryClient]).
  final String workKey;
  final String title;
  final String? subtitle;
  final List<String> authors;
  final int? firstPublishYear;
  final String? isbn;

  /// Open Library cover id (its covers are addressed by numeric id).
  final int? coverId;

  /// A ready-made cover image URL, used by sources that hand back a link
  /// rather than an id (Google Books). Takes precedence over [coverId].
  final Uri? coverUrl;

  /// Description, when the source returns it inline (Google Books does;
  /// Open Library needs a second request — see [MetadataService.descriptionOf]).
  final String? description;

  final List<String> subjects;
  final String? publisher;
  final int? pageCount;

  /// As [languageCode] writes it, when the catalogue says which language the
  /// edition is in.
  final String? language;

  /// Every ISBN on the record, to check an answer against the one asked for.
  final List<String> isbns;

  /// The catalogues that know this book, by name.
  final List<String> sources;

  /// Covers to try after [largeCoverUrl], from the other catalogues.
  final List<Uri> otherCovers;

  /// False when a lookup by ISBN was answered with a record that does not
  /// carry that ISBN, so the book is likely but not certain.
  final bool confirmed;

  String get authorLine => authors.isEmpty ? 'Unknown author' : authors.join(', ');

  /// Small cover for search result lists.
  Uri? get thumbnailUrl {
    if (coverId != null) {
      return Uri.parse('https://covers.openlibrary.org/b/id/$coverId-M.jpg');
    }
    return coverUrl ?? otherCovers.firstOrNull;
  }

  /// Full-size cover to store with the book, or null if none is known.
  Uri? get largeCoverUrl {
    if (coverId != null) {
      return Uri.parse('https://covers.openlibrary.org/b/id/$coverId-L.jpg');
    }
    return coverUrl;
  }

  /// The same result under the barcode on the copy in the reader's hand, which
  /// is what the library dedupes and searches by.
  BookSearchResult withIsbn(String isbn13) => BookSearchResult(
        workKey: workKey,
        title: title,
        subtitle: subtitle,
        authors: authors,
        firstPublishYear: firstPublishYear,
        isbn: isbn13,
        coverId: coverId,
        coverUrl: coverUrl,
        description: description,
        subjects: subjects,
        publisher: publisher,
        pageCount: pageCount,
        language: language,
        isbns: [isbn13],
        sources: sources,
        otherCovers: otherCovers,
        confirmed: confirmed,
      );

  /// Open Library's *books* API (`/api/books?jscmd=data`), which answers from
  /// the edition records rather than the search index — see
  /// [OpenLibraryClient.lookupEdition] for why that is a different question.
  factory BookSearchResult.fromOpenLibraryData(
    Map<String, dynamic> data, {
    required String isbn,
  }) {
    List<String> names(dynamic v) => v is List
        ? [
            for (final e in v)
              if (e is Map && e['name'] is String) e['name'] as String,
          ]
        : const [];
    final cover = data['cover'];
    final coverUrl = cover is Map ? (cover['large'] ?? cover['medium']) : null;
    // "1990" or "March 1990" or "1990-03-01": the year is the part every one
    // of those has, and the only part this app shows.
    final year = RegExp(r'\d{4}').firstMatch('${data['publish_date'] ?? ''}');
    return BookSearchResult(
      workKey: '',
      title: (data['title'] as String?) ?? '',
      subtitle: data['subtitle'] as String?,
      authors: [for (final n in names(data['authors'])) givenNameFirst(n)],
      firstPublishYear: year == null ? null : int.tryParse(year.group(0)!),
      isbn: isbn,
      coverUrl: coverUrl is String ? Uri.tryParse(coverUrl) : null,
      subjects: names(data['subjects']),
      publisher: names(data['publishers']).firstOrNull,
      pageCount: (data['number_of_pages'] as num?)?.toInt(),
      isbns: [?toIsbn13(isbn)],
      sources: const [OpenLibraryClient.name],
    );
  }

  factory BookSearchResult.fromOpenLibraryDoc(Map<String, dynamic> doc) {
    List<String> strings(dynamic v) =>
        v is List ? v.whereType<String>().toList() : const [];
    return BookSearchResult(
      workKey: doc['key'] as String? ?? '',
      title: doc['title'] as String? ?? '',
      subtitle: doc['subtitle'] as String?,
      authors: [
        for (final name in strings(doc['author_name'])) givenNameFirst(name),
      ],
      firstPublishYear: doc['first_publish_year'] as int?,
      isbn: strings(doc['isbn']).firstOrNull,
      coverId: doc['cover_i'] as int?,
      subjects: strings(doc['subject']),
      publisher: strings(doc['publisher']).firstOrNull,
      pageCount: doc['number_of_pages_median'] as int?,
      language: onlyLanguage(strings(doc['language'])),
      isbns: [for (final isbn in strings(doc['isbn'])) ?toIsbn13(isbn)],
      sources: const [OpenLibraryClient.name],
    );
  }
}

/// Client for the Open Library APIs (https://openlibrary.org/developers/api).
/// Free, no API key.
class OpenLibraryClient {
  OpenLibraryClient([http.Client? client]) : _http = client ?? http.Client();

  static const name = 'Open Library';

  final http.Client _http;

  /// Searches works by free text (title, author, or ISBN all work).
  Future<List<BookSearchResult>> search(String query) async {
    final uri = Uri.https('openlibrary.org', '/search.json', {
      'q': query,
      'fields': 'key,title,subtitle,author_name,first_publish_year,isbn,'
          'cover_i,subject,publisher,number_of_pages_median,language',
      'limit': '20',
    });
    final body = await catalogueGet(_http, uri);
    final docs = (jsonDecode(body)['docs'] as List? ?? const [])
        .whereType<Map<String, dynamic>>();
    return [
      for (final doc in docs)
        if ((doc['title'] as String?)?.isNotEmpty ?? false)
          BookSearchResult.fromOpenLibraryDoc(doc),
    ];
  }

  /// Looks a book up by its ISBN specifically (plan 5 #16).
  ///
  /// `isbn:<n>` rather than the bare number as free text: a plain numeric query
  /// also matches works that merely *mention* the digits, which for a barcode
  /// scan means confidently attaching the wrong book.
  Future<List<BookSearchResult>> searchByIsbn(String isbn13) =>
      search('isbn:$isbn13');

  /// One edition, straight from the edition record.
  ///
  /// A different question from [searchByIsbn], and that is the point: the
  /// search index only knows editions that made it into a *work*, while this
  /// answers from the edition itself. A book catalogued by a library or added
  /// by an importer — which is most of the ones a barcode finds nothing for —
  /// is often present here and absent there.
  Future<BookSearchResult?> lookupEdition(String isbn) async {
    final uri = Uri.https('openlibrary.org', '/api/books', {
      'bibkeys': 'ISBN:$isbn',
      'format': 'json',
      'jscmd': 'data',
    });
    final body = jsonDecode(await catalogueGet(_http, uri));
    if (body is! Map) return null;
    final data = body['ISBN:$isbn'];
    if (data is! Map<String, dynamic>) return null;
    final result = BookSearchResult.fromOpenLibraryData(data, isbn: isbn);
    return result.title.isEmpty ? null : result;
  }

  /// The work's description is not in search results; fetch it separately.
  Future<String?> fetchDescription(String workKey) async {
    if (workKey.isEmpty) return null;
    final res = await _http
        .get(Uri.https('openlibrary.org', '$workKey.json'))
        .timeout(MetadataService.patience);
    if (res.statusCode != 200) return null;
    final desc = (jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true))
        as Map<String, dynamic>)['description'];
    if (desc is String) return desc;
    if (desc is Map && desc['value'] is String) return desc['value'] as String;
    return null;
  }
}

/// No catalogue answered: the device is offline, or everything asked was down.
/// Not the same as a book nobody knows, and worth trying again.
class CataloguesUnreachable implements Exception {
  const CataloguesUnreachable();

  @override
  String toString() => 'no catalogue could be reached';
}

/// Asks the catalogues, checks their answers against each other, and makes one
/// result of them.
class MetadataService {
  MetadataService({
    OpenLibraryClient? openLibrary,
    GoogleBooksClient? googleBooks,
    List<BookCatalogue>? libraries,
    http.Client? client,
    this.grace = const Duration(milliseconds: 1200),
  }) : _http = client ?? http.Client() {
    _openLibrary = openLibrary ?? OpenLibraryClient(_http);
    _googleBooks = googleBooks ?? GoogleBooksClient(_http);
    _libraries = libraries ?? nationalLibraries(_http);
  }

  late final OpenLibraryClient _openLibrary;
  late final GoogleBooksClient _googleBooks;
  late final List<BookCatalogue> _libraries;
  final http.Client _http;

  /// How long the others may still take once one catalogue has answered.
  final Duration grace;

  /// How long any one catalogue is waited for. A source that hangs must not
  /// hold the scanner.
  static const patience = Duration(seconds: 8);

  /// Books matching [query], best match first. [author] narrows it when the
  /// two are known apart.
  ///
  /// Open Library and Google Books are asked together. The national libraries
  /// are asked only when those two have next to nothing, which is where they
  /// help. An ISBN typed into the search box is looked up as one.
  ///
  /// Throws [CataloguesUnreachable] when nothing answered at all.
  Future<List<BookSearchResult>> search(String query, {String? author}) async {
    final isbn13 = toIsbn13(query);
    if (isbn13 != null && !RegExp(r'\p{L}{2,}', unicode: true).hasMatch(query)) {
      final found = await lookupByIsbn(isbn13);
      return [?found];
    }
    final by = author == null || author.trim().isEmpty ? null : author.trim();
    final words = [query, ?by].join(' ');
    final round = _Round(grace);
    var found = await round.ask([
      () => _openLibrary.search(words),
      () => _googleBooks.search(words),
    ]);
    if (found.length < 3) {
      found = [
        ...found,
        ...await round.ask([
          for (final library in _libraries)
            if (library.searchesWords) () => library.byWords(query, by),
        ]),
      ];
    }
    if (found.isEmpty && !round.anyoneAnswered) {
      throw const CataloguesUnreachable();
    }
    return rankResults(withoutRepeats(found), matchWords(words));
  }

  /// Books for a cover that was photographed: [title] and [author] as they were
  /// read off it, [printed] everything that was.
  ///
  /// Reading a cover goes wrong in ordinary ways — a publisher's name taken for
  /// the author, a letter misread — so it asks again with less until something
  /// comes back that is really on the cover, and puts the books whose title and
  /// author are printed there first.
  Future<List<BookSearchResult>> searchByCover({
    required String title,
    String author = '',
    List<String> printed = const [],
  }) async {
    final onCover = [
      ...matchWords(title),
      ...matchWords(author),
      for (final line in printed) ...matchWords(line),
    ];
    final attempts = <(String, String?)>{
      if (title.isNotEmpty && author.isNotEmpty) (title, author),
      // The two mixed up, or the wrong line taken for a name.
      if (title.isNotEmpty) (title, null),
      // A sticker or a slogan taken for the title: of all the author's books,
      // the one whose title is on the cover comes first.
      if (author.isNotEmpty) (author, null),
      if (onCover.isNotEmpty)
        (
          [for (final w in onCover.toSet()) if (w.length > 2) w].take(6).join(' '),
          null
        ),
    };
    final found = <BookSearchResult>[];
    Object? failure;
    for (final (words, by) in attempts) {
      if (words.isEmpty) continue;
      try {
        found.addAll(await search(words, author: by));
        failure = null;
      } on CataloguesUnreachable catch (e) {
        failure = e;
      }
      if (found.any((r) => coverScore(r, onCover) >= 1.5)) break;
    }
    if (found.isEmpty && failure != null) throw failure;
    final scored = [
      for (final (i, r) in withoutRepeats(found).indexed)
        (i, coverScore(r, onCover), r),
    ]..sort((a, b) {
        final byScore = b.$2.compareTo(a.$2);
        return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
      });
    return [for (final (_, score, r) in scored) if (score > 0.4) r];
  }

  /// The one book behind a scanned barcode, or null if nothing knows it
  /// (plan 5 #16).
  ///
  /// Reduced to a single result: a barcode identifies one edition, so a list of
  /// twenty would only be a worse confirm step. Returns null rather than
  /// throwing when nothing matches — "not found" is an ordinary outcome the
  /// caller answers with the manual form. When nothing could even be asked it
  /// throws [CataloguesUnreachable].
  ///
  /// **Who is asked.** First, all at once: Open Library's edition record,
  /// Google Books, the national library of the country the ISBN was issued in,
  /// and Open Library's search index. They know different books, and what one
  /// leaves blank another often has. If none of them knows it, the same again
  /// under the **ISBN-10** form (records made before 2007 are keyed by it, and
  /// plenty were never re-indexed), and every other library.
  ///
  /// **How the answers are checked** is [combineLookups].
  Future<BookSearchResult?> lookupByIsbn(String isbn13) async {
    final round = _Round(grace);
    final home = [for (final l in _libraries) if (l.isHomeOf(isbn13)) l];
    var found = await round.ask([
      ..._byIsbn(isbn13, home),
      () => _openLibrary.searchByIsbn(isbn13),
    ]);
    var result = combineLookups(found, isbn13);
    if (result != null) return result;

    final ten = isbn13To10(isbn13);
    found = await round.ask([
      if (ten != null) ...[
        ..._byIsbn(ten, home),
        () => _openLibrary.searchByIsbn(ten),
      ],
      for (final library in _libraries)
        if (!home.contains(library)) () => library.byIsbn(isbn13),
    ]);
    result = combineLookups(found, isbn13);
    if (result == null && !round.anyoneAnswered) {
      throw const CataloguesUnreachable();
    }
    return result;
  }

  /// In the order their answers are trusted: records of the edition itself
  /// first. The search index describes the *work*, with the publisher and
  /// page count of whichever edition comes first.
  List<Future<List<BookSearchResult>> Function()> _byIsbn(
    String isbn,
    List<BookCatalogue> home,
  ) =>
      [
        () async => [?await _openLibrary.lookupEdition(isbn)],
        () => _googleBooks.byIsbn(isbn),
        for (final library in home) () => library.byIsbn(isbn),
      ];

  /// The description for a chosen result: inline when the source supplied one
  /// (Google Books), otherwise fetched from Open Library by its work key.
  ///
  /// Null when it cannot be had: a book is not worth losing over its blurb.
  Future<String?> descriptionOf(BookSearchResult result) async {
    // Open Library's is whole where Google's feed gives the first sentence.
    try {
      final whole = await _openLibrary.fetchDescription(result.workKey);
      if (whole != null && whole.trim().isNotEmpty) return whole;
    } catch (_) {
      // The short one, then.
    }
    return result.description;
  }

  /// Downloads the best cover there is for a result, or null if there is none.
  ///
  /// Tries the result's own, then the cover Open Library has under this ISBN,
  /// then the other catalogues'. An answer that is not a picture, or is the
  /// "no cover" card Google sends, is not a cover.
  Future<Uint8List?> downloadCover(BookSearchResult result) async {
    final isbn = result.isbn;
    final urls = <Uri>{
      ?result.largeCoverUrl,
      if (isbn != null && toIsbn13(isbn) != null)
        Uri.https('covers.openlibrary.org', '/b/isbn/$isbn-L.jpg',
            {'default': 'false'}),
      ...result.otherCovers,
    };
    for (final url in urls) {
      try {
        final res = await _http.get(url).timeout(patience);
        if (res.statusCode == 200 && isCoverPicture(url, res.bodyBytes)) {
          return res.bodyBytes;
        }
      } catch (_) {
        // The next one, or no cover.
      }
    }
    return null;
  }
}

/// Whether [bytes] are a picture, and not Google's grey "image not available"
/// card: that is a PNG, and its real covers are all JPEGs.
bool isCoverPicture(Uri from, Uint8List bytes) {
  bool startsWith(List<int> magic) =>
      bytes.length >= magic.length &&
      [for (var i = 0; i < magic.length; i++) bytes[i] == magic[i]]
          .every((same) => same);
  final png = startsWith(const [0x89, 0x50, 0x4e, 0x47]);
  if (png && from.host.endsWith('google.com')) return false;
  return png ||
      startsWith(const [0xff, 0xd8, 0xff]) ||
      startsWith(const [0x47, 0x49, 0x46, 0x38]) ||
      startsWith(const [0x52, 0x49, 0x46, 0x46]); // RIFF, which WebP is
}

/// Asks several catalogues at once and gathers what they say, in the order
/// they were asked. Remembers whether any of them answered at all.
class _Round {
  _Round(this.grace);

  final Duration grace;
  bool anyoneAnswered = false;

  Future<List<BookSearchResult>> ask(
    List<Future<List<BookSearchResult>> Function()> catalogues,
  ) async {
    final answers = List<List<BookSearchResult>>.filled(
        catalogues.length, const [],
        growable: false);
    final enough = Completer<void>();
    Timer? graceOver;
    void finish() {
      if (!enough.isCompleted) enough.complete();
    }

    var waiting = catalogues.length;
    if (waiting == 0) return const [];
    for (final (i, ask) in catalogues.indexed) {
      unawaited(() async {
        try {
          final answer = await ask().timeout(MetadataService.patience);
          anyoneAnswered = true;
          if (!enough.isCompleted) answers[i] = answer;
          if (answer.isNotEmpty) graceOver ??= Timer(grace, finish);
        } catch (_) {
          // Down, slow, or talking nonsense: the others are why it is not
          // asked alone.
        }
        if (--waiting == 0) finish();
      }());
    }
    await enough.future;
    graceOver?.cancel();
    return [for (final answer in answers) ...answer];
  }
}

/// One result out of everything the catalogues said about [isbn13], or null.
///
/// [found] is in order of trust. The checks:
///
///  * A record that carries other ISBNs and not this one is another book, and
///    is dropped.
///  * Records that carry this ISBN beat records that carry none.
///  * Where the titles disagree, the title most catalogues give wins.
///  * Where only the spelling differs, the one with its accents wins.
///  * The winner's blanks are filled from the records that agree with it, and
///    from no others.
BookSearchResult? combineLookups(List<BookSearchResult> found, String isbn13) {
  bool carries(BookSearchResult r) => r.isbns.contains(isbn13);
  final certain = [for (final r in found) if (carries(r)) r];
  final likely = [for (final r in found) if (r.isbns.isEmpty) r];
  final candidates = certain.isEmpty ? likely : certain;
  if (candidates.isEmpty) return null;

  // One vote for each catalogue, however many records it holds.
  int votes(BookSearchResult r) => {
        for (final other in found)
          if (titlesAgree(r.title, other.title)) ...other.sources,
      }.length;
  // A title in the book's own alphabet beats a transliteration of it.
  num weight(BookSearchResult r) => votes(r) - (_isTransliterated(r) ? 0.5 : 0);
  var best = candidates.first;
  for (final r in candidates.skip(1)) {
    if (weight(r) > weight(best)) best = r;
  }

  final agreeing = [
    best,
    for (final r in [...certain, ...likely])
      if (!identical(r, best) && titlesAgree(r.title, best.title)) r,
  ];
  T? firstOf<T extends Object>(T? Function(BookSearchResult) field) =>
      agreeing.map(field).nonNulls.firstOrNull;

  // The edition's own cover, if Open Library has one; [downloadCover] then
  // asks for one by ISBN before settling for these.
  final covers = [
    for (final r in agreeing) ?r.coverUrl,
    for (final r in agreeing)
      if (r.coverId != null) ?r.largeCoverUrl,
  ];
  final own = [for (final r in agreeing) ?r.coverUrl]
      .where((c) => c.host == 'covers.openlibrary.org')
      .firstOrNull;
  return BookSearchResult(
    workKey: firstOf((r) => r.workKey.isEmpty ? null : r.workKey) ?? '',
    title: _bestSpelling(best.title, [for (final r in agreeing) r.title]),
    subtitle: firstOf((r) => r.subtitle),
    authors: [
      for (final name
          in firstOf((r) => r.authors.isEmpty ? null : r.authors) ??
              const <String>[])
        _bestSpelling(name, [for (final r in agreeing) ...r.authors]),
    ],
    firstPublishYear: firstOf((r) => r.firstPublishYear),
    // The barcode, whatever form it was found under: it is the key the rest of
    // the app dedupes and searches by.
    isbn: isbn13,
    coverUrl: own,
    description: firstOf((r) => r.description),
    subjects: firstOf((r) => r.subjects.isEmpty ? null : r.subjects) ?? const [],
    publisher: firstOf((r) => r.publisher),
    pageCount: firstOf((r) => r.pageCount),
    language: firstOf((r) => r.language),
    isbns: [isbn13],
    sources: {for (final r in agreeing) ...r.sources}.toList(),
    otherCovers: [for (final c in covers) if (c != own) c],
    confirmed: certain.isNotEmpty,
  );
}

/// Whether a record was written in Latin letters for a book that is not: the
/// libraries' transliteration joins letters with a mark nothing else uses.
bool _isTransliterated(BookSearchResult r) =>
    [r.title, ...r.authors, r.publisher ?? '']
        .any((text) => text.contains(RegExp('[\uFE20\uFE21]')));

/// [text] as the most careful of [others] spells it: with its accents, and not
/// all in capitals. Only the same words count.
String _bestSpelling(String text, List<String> others) {
  int care(String s) =>
      s.runes.where((r) => r > 0x7f && r != 0x2019).length -
      (s.length > 4 && s == s.toUpperCase() ? 100 : 0);
  final words = matchWords(text).join(' ');
  var best = text;
  for (final other in others) {
    if (care(other) > care(best) && matchWords(other).join(' ') == words) {
      best = other;
    }
  }
  return best;
}

/// [found] with the same edition listed once: the same ISBN, or the same
/// title, author and year.
List<BookSearchResult> withoutRepeats(List<BookSearchResult> found) {
  final seen = <String>{};
  final kept = <BookSearchResult>[];
  for (final r in found) {
    final author = matchWords(r.authors.firstOrNull ?? '')..sort();
    final isbn = r.isbn;
    final keys = [
      if (isbn != null) 'isbn ${toIsbn13(isbn) ?? isbn}',
      '${titleKey(r.title)}|${author.join(' ')}|${r.firstPublishYear}',
    ];
    if (keys.any(seen.contains)) continue;
    seen.addAll(keys);
    kept.add(r);
  }
  return kept;
}

/// How sure it is that [r] is the book with [onCover] printed on it, from 0 to
/// 2: how much of its title is there, plus how much of its author's name.
///
/// A word counts when it is one letter off, which is what a misread letter is.
double coverScore(BookSearchResult r, List<String> onCover) {
  final printed = onCover.toSet();
  bool there(String word) =>
      printed.contains(word) ||
      (word.length >= 5 && printed.any((p) => oneLetterOff(p, word)));
  double part(List<String> words) => words.isEmpty
      ? 0
      : words.where(there).length / words.length;
  // One of several authors is enough: covers name the first and leave the rest.
  final authors = [for (final a in r.authors) part(matchWords(a))]..sort();
  return part(matchWords(r.title)) + (authors.lastOrNull ?? 0);
}

/// [found] with the closest matches for [wanted] words first. Results that
/// match equally well keep the catalogues' own order.
List<BookSearchResult> rankResults(
    List<BookSearchResult> found, List<String> wanted) {
  double score(BookSearchResult r) {
    final title = matchWords(r.title);
    final all = [
      ...title,
      ...matchWords(r.subtitle ?? ''),
      for (final a in r.authors) ...matchWords(a),
    ];
    // Mostly: is everything asked for there? Then: is the title about
    // that, or does it only mention it ("A companion to Dune")?
    return wordsFound(wanted, all) + 0.5 * wordsFound(title, wanted);
  }

  final scored = [for (final (i, r) in found.indexed) (i, score(r), r)];
  scored.sort((a, b) {
    final byScore = b.$2.compareTo(a.$2);
    return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
  });
  return [for (final (_, _, r) in scored) r];
}
