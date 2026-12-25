/// The catalogues asked besides Open Library: Google Books and the national
/// libraries.
///
/// A national library receives a copy of what is published in its country, so
/// it knows books that no international catalogue has. All of these are free
/// and need no key. Each speaks its own dialect; the job of this file is to
/// turn every one of them into a [BookSearchResult].
///
/// Left out on purpose: the Library of Congress (its search is plain http) and
/// the libraries behind a "prove you are human" page, which is most of the
/// others, Romania's among them. Romanian books come from Google Books and
/// swisscovery.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../add_book/isbn.dart';
import '../reader/html_entities.dart';
import 'language.dart';
import 'metadata.dart';

/// One place to look a book up.
abstract class BookCatalogue {
  const BookCatalogue(this.client);

  final http.Client client;

  /// The name shown to the reader. A proper noun, the same in every language.
  String get name;

  /// The ISBN prefixes of the countries this library collects.
  List<String> get homePrefixes => const [];

  bool isHomeOf(String isbn13) => homePrefixes.any(isbn13.startsWith);

  Future<List<BookSearchResult>> byIsbn(String isbn);

  /// Whether [byWords] asks anybody. Not every catalogue can be searched so.
  bool get searchesWords => false;

  Future<List<BookSearchResult>> byWords(String title, String? author) async =>
      const [];
}

/// Every library, in the order their answers are trusted.
List<BookCatalogue> nationalLibraries(http.Client client) => [
      GermanNationalLibrary(client),
      FrenchNationalLibrary(client),
      SpanishNationalLibrary(client),
      ItalianLibraries(client),
      PolishNationalLibrary(client),
      DutchNationalLibrary(client),
      SwedishLibraries(client),
      NorwegianNationalLibrary(client),
      JapaneseBooks(client),
      SwissLibraries(client),
    ];

/// GETs [uri] and returns the body as UTF-8, whatever the header says: half of
/// these leave the charset out, and the default for that is Latin-1.
///
/// Throws on anything but a 200, so the caller can tell "this catalogue does
/// not have the book" from "this catalogue did not answer". A busy one (429,
/// 5xx) is asked once more after a moment.
Future<String> catalogueGet(http.Client client, Uri uri) async {
  for (var attempt = 0;; attempt++) {
    final res = await client.get(uri);
    if (res.statusCode == 200) {
      return utf8.decode(res.bodyBytes, allowMalformed: true);
    }
    final busy = res.statusCode == 429 || res.statusCode >= 500;
    if (!busy || attempt > 0) {
      throw http.ClientException('HTTP ${res.statusCode}', uri);
    }
    await Future<void>.delayed(const Duration(milliseconds: 700));
  }
}

// ---------------------------------------------------------------------------
// Google Books

/// Google Books, through its public feed.
///
/// The newer JSON API (`googleapis.com/books/v1`) refuses every request made
/// without a key since its free daily allowance became zero, and an app that
/// anyone can build has no key to keep secret. The older feed answers without
/// one and has the same books. It is also the widest catalogue here: most
/// Romanian, Polish and Hungarian books are in it.
class GoogleBooksClient extends BookCatalogue {
  GoogleBooksClient([http.Client? client]) : super(client ?? http.Client());

  @override
  String get name => 'Google Books';

  @override
  Future<List<BookSearchResult>> byIsbn(String isbn) => search('isbn:$isbn');

  @override
  bool get searchesWords => true;

  @override
  Future<List<BookSearchResult>> byWords(String title, String? author) =>
      search([title, ?author].join(' '));

  Future<List<BookSearchResult>> search(String query) async {
    final body = await catalogueGet(
      client,
      Uri.https('www.google.com', '/books/feeds/volumes', {
        'q': query,
        'max-results': '20',
      }),
    );
    if (!body.contains('<entry')) return const [];
    return [
      for (final entry in XmlDocument.parse(body).findAllElements('entry'))
        ?_volume(entry),
    ];
  }

  BookSearchResult? _volume(XmlElement entry) {
    final dc = _DublinCore(entry);
    // The title, then the subtitle, as two elements of the same name.
    final titles = dc.all('title');
    if (titles.isEmpty) return null;
    final id = dc.all('identifier').where((i) => !i.contains(':')).firstOrNull;
    final hasCover = entry
        .findElements('link')
        .any((l) => (l.getAttribute('rel') ?? '').endsWith('/thumbnail'));
    return BookSearchResult(
      workKey: '',
      title: titles.first,
      subtitle: titles.elementAtOrNull(1),
      authors: [for (final name in dc.all('creator')) givenNameFirst(name)],
      firstPublishYear: yearIn(dc.first('date')),
      isbns: dc.isbns,
      isbn: preferredIsbn(dc.isbns),
      coverUrl: id == null || !hasCover ? null : googleCover(id),
      // The feed shortens it to a sentence or two; better than nothing.
      // Escaped once more than the XML asks for ("Muad&#39;Dib").
      description: switch (dc.first('description')) {
        final text? => decodeHtmlEntities(text),
        null => null,
      },
      subjects: dc.all('subject'),
      publisher: dc.first('publisher'),
      pageCount: pagesIn(dc.all('format')),
      language: firstLanguage(dc.all('language')),
      sources: [name],
    );
  }
}

/// The front cover of a Google volume at a size worth keeping. The link in the
/// feed is a 128-pixel thumbnail.
Uri googleCover(String volumeId) => Uri.https(
      'books.google.com',
      '/books/publisher/content/images/frontcover/$volumeId',
      {'fife': 'w800-h1200'},
    );

// ---------------------------------------------------------------------------
// Libraries that answer in Dublin Core over SRU, the libraries' own protocol

/// A library with an SRU endpoint.
abstract class SruCatalogue extends BookCatalogue {
  const SruCatalogue(super.client);

  Uri endpoint(String query);

  String isbnQuery(String isbn);

  /// Only asked for where [searchesWords] says so.
  String wordsQuery(String title, String? author) => title;

  /// Whether an author named only as a contributor is taken as the author.
  /// swisscovery files everybody there, the author first.
  bool get authorsAreContributors => false;

  @override
  Future<List<BookSearchResult>> byIsbn(String isbn) => _ask(isbnQuery(isbn));

  @override
  Future<List<BookSearchResult>> byWords(String title, String? author) =>
      _ask(wordsQuery(
          cqlWords(title), author == null ? null : cqlWords(author)));

  Future<List<BookSearchResult>> _ask(String query) async {
    final body = await catalogueGet(client, endpoint(query));
    final records = XmlDocument.parse(body)
        .descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'recordData');
    return [for (final record in records) ?_record(record)];
  }

  BookSearchResult? _record(XmlElement record) {
    final dc = _DublinCore(record);
    final raw = dc.first('title');
    if (raw == null) return null;
    final (:title, :subtitle, :statement) = splitLibraryTitle(raw);
    if (title.isEmpty) return null;
    var people = dc.all('creator').where(isAuthorRole).toList();
    if (people.isEmpty && authorsAreContributors) {
      people = dc.all('contributor').take(1).toList();
    }
    final authors = <String>{
      for (final person in people)
        if (cleanLibraryName(person) case final name when name.isNotEmpty) name,
    }.toList();
    return BookSearchResult(
      workKey: '',
      title: title,
      subtitle: subtitle,
      authors: authors.isEmpty && statement != null ? [statement] : authors,
      firstPublishYear: yearIn(dc.first('date')),
      isbns: dc.isbns,
      isbn: preferredIsbn(dc.isbns),
      publisher: cleanPublisher(dc.all('publisher')),
      pageCount: pagesIn(dc.all('format')),
      language: firstLanguage(dc.all('language')),
      sources: [name],
    );
  }
}

class GermanNationalLibrary extends SruCatalogue {
  const GermanNationalLibrary(super.client);

  @override
  String get name => 'Deutsche Nationalbibliothek';

  @override
  List<String> get homePrefixes => const ['9783'];

  @override
  Uri endpoint(String query) => Uri.https('services.dnb.de', '/sru/dnb', {
        'version': '1.1',
        'operation': 'searchRetrieve',
        'query': query,
        'recordSchema': 'oai_dc',
        'maximumRecords': '5',
      });

  @override
  String isbnQuery(String isbn) => 'num=$isbn';

  @override
  bool get searchesWords => true;

  @override
  String wordsQuery(String title, String? author) =>
      'tit="$title"${author == null ? '' : ' and per="$author"'}';
}

class FrenchNationalLibrary extends SruCatalogue {
  const FrenchNationalLibrary(super.client);

  @override
  String get name => 'Bibliothèque nationale de France';

  @override
  List<String> get homePrefixes => const ['9782', '97910'];

  @override
  Uri endpoint(String query) => Uri.https('catalogue.bnf.fr', '/api/SRU', {
        'version': '1.2',
        'operation': 'searchRetrieve',
        'query': query,
        'recordSchema': 'dublincore',
        'maximumRecords': '5',
      });

  /// Both forms at once: a record made before 2007 has only the ten digits.
  @override
  String isbnQuery(String isbn) => [
        'bib.isbn adj "$isbn"',
        if (isbn13To10(isbn) case final ten?) 'bib.isbn adj "$ten"',
      ].join(' or ');

  @override
  bool get searchesWords => true;

  @override
  String wordsQuery(String title, String? author) =>
      'bib.title all "$title"'
      '${author == null ? '' : ' and bib.author all "$author"'}';
}

/// A library on Ex Libris Alma, whose SRU is the same everywhere.
abstract class AlmaCatalogue extends SruCatalogue {
  const AlmaCatalogue(super.client);

  String get host;
  String get institution;

  @override
  Uri endpoint(String query) => Uri.https(host, '/view/sru/$institution', {
        'version': '1.2',
        'operation': 'searchRetrieve',
        'query': query,
        'recordSchema': 'dc',
        'maximumRecords': '5',
      });

  @override
  bool get authorsAreContributors => true;

  @override
  String isbnQuery(String isbn) => 'alma.isbn=$isbn';

  @override
  bool get searchesWords => true;

  @override
  String wordsQuery(String title, String? author) =>
      'alma.title all "$title"'
      '${author == null ? '' : ' and alma.creator all "$author"'}';
}

class SpanishNationalLibrary extends AlmaCatalogue {
  const SpanishNationalLibrary(super.client);

  @override
  String get name => 'Biblioteca Nacional de España';

  @override
  List<String> get homePrefixes => const ['97884', '97913'];

  @override
  String get host => 'catalogo.bne.es';

  @override
  String get institution => '34BNE_INST';
}

/// Some five hundred Swiss libraries. Switzerland reads in several languages
/// and its universities collect widely, so this is the best single place for a
/// book from a country with no open catalogue of its own.
class SwissLibraries extends AlmaCatalogue {
  const SwissLibraries(super.client);

  @override
  String get name => 'swisscovery';

  /// Romania and Moldova, which have no open catalogue, and Swiss publishers'
  /// own numbers are inside the German, French and Italian ones.
  @override
  List<String> get homePrefixes => const ['978606', '978630', '978973', '9789975'];

  @override
  String get host => 'swisscovery.slsp.ch';

  @override
  String get institution => '41SLSP_NETWORK';
}

class DutchNationalLibrary extends SruCatalogue {
  const DutchNationalLibrary(super.client);

  @override
  String get name => 'Koninklijke Bibliotheek';

  @override
  List<String> get homePrefixes => const ['97890', '97894'];

  @override
  Uri endpoint(String query) => Uri.https('jsru.kb.nl', '/sru/sru', {
        'version': '1.1',
        'operation': 'searchRetrieve',
        'x-collection': 'GGC',
        'query': query,
        'recordSchema': 'dcx',
        'maximumRecords': '5',
      });

  /// The bare number: this one indexes every identifier together.
  @override
  String isbnQuery(String isbn) => isbn;
}

// ---------------------------------------------------------------------------
// Libraries that answer in JSON of their own

class ItalianLibraries extends BookCatalogue {
  const ItalianLibraries(super.client);

  @override
  String get name => 'OPAC SBN';

  @override
  List<String> get homePrefixes => const ['97888', '97912'];

  @override
  Future<List<BookSearchResult>> byIsbn(String isbn) async {
    final body = await catalogueGet(client,
        Uri.https('opac.sbn.it', '/opacmobilegw/search.json', {'isbn': isbn}));
    return [
      for (final r in _maps(_object(body)['briefRecords'])) ?_record(r),
    ];
  }

  BookSearchResult? _record(Map<String, dynamic> r) {
    final (:title, :subtitle, :statement) =
        splitLibraryTitle(_text(r['titolo']) ?? '');
    if (title.isEmpty) return null;
    final author = _text(r['autorePrincipale']);
    final published = _text(r['pubblicazione']);
    final isbns = isbnsIn([?_text(r['isbn'])]);
    return BookSearchResult(
      workKey: '',
      title: title,
      subtitle: subtitle,
      authors: [?(author == null ? statement : cleanLibraryName(author))],
      firstPublishYear: yearIn(published),
      isbns: isbns,
      isbn: preferredIsbn(isbns),
      publisher: cleanPublisher([?published]),
      sources: [name],
    );
  }
}

class PolishNationalLibrary extends BookCatalogue {
  const PolishNationalLibrary(super.client);

  @override
  String get name => 'Biblioteka Narodowa';

  @override
  List<String> get homePrefixes => const ['97883'];

  @override
  Future<List<BookSearchResult>> byIsbn(String isbn) async {
    final body = await catalogueGet(
      client,
      Uri.https('data.bn.org.pl', '/api/institutions/bibs.json',
          {'isbnIssn': isbn, 'limit': '3'}),
    );
    return [for (final r in _maps(_object(body)['bibs'])) ?_record(r)];
  }

  /// Read from the MARC inside the record: the flat fields beside it run every
  /// name and every form of the title together.
  BookSearchResult? _record(Map<String, dynamic> r) {
    final marc = _marcFields(r['marc']);
    String? sub(String tag, String code) => marc
        .where((f) => f.tag == tag)
        .map((f) => f.subfields[code])
        .nonNulls
        .firstOrNull;
    final title = trimIsbd(sub('245', 'a') ?? '');
    if (title.isEmpty) return null;
    final subtitle = sub('245', 'b');
    final author = sub('100', 'a');
    final isbns = isbnsIn([
      for (final f in marc)
        if (f.tag == '020') ?f.subfields['a'],
      ?_text(r['isbnIssn']),
    ]);
    return BookSearchResult(
      workKey: '',
      title: title,
      subtitle: subtitle == null ? null : trimIsbd(subtitle),
      authors: [if (author != null) cleanLibraryName(author)],
      firstPublishYear: yearIn(_text(r['publicationYear'])),
      isbns: isbns,
      isbn: preferredIsbn(isbns),
      publisher: switch (sub('260', 'b') ?? sub('264', 'b')) {
        final p? => trimIsbd(p),
        null => null,
      },
      pageCount: pagesIn([?sub('300', 'a')]),
      language: firstLanguage([?sub('041', 'a'), ?_text(r['language'])]),
      sources: [name],
    );
  }
}

class SwedishLibraries extends BookCatalogue {
  const SwedishLibraries(super.client);

  @override
  String get name => 'Libris';

  @override
  List<String> get homePrefixes => const ['97891'];

  @override
  Future<List<BookSearchResult>> byIsbn(String isbn) => _ask('isbn:$isbn');

  Future<List<BookSearchResult>> _ask(String query) async {
    final body = await catalogueGet(client,
        Uri.https('libris.kb.se', '/xsearch', {
          'query': query,
          'format': 'json',
          'n': '5',
        }));
    final found = _object(body)['xsearch'];
    return [
      if (found is Map<String, dynamic>)
        for (final r in _maps(found['list'])) ?_record(r),
    ];
  }

  BookSearchResult? _record(Map<String, dynamic> r) {
    final (:title, :subtitle, :statement) =
        splitLibraryTitle(_text(r['title']) ?? '');
    if (title.isEmpty) return null;
    final author = _text(r['creator']);
    final isbns = isbnsIn(_texts(r['isbn']));
    return BookSearchResult(
      workKey: '',
      title: title,
      subtitle: subtitle,
      authors: [?(author == null ? statement : cleanLibraryName(author))],
      firstPublishYear: yearIn(_text(r['date'])),
      isbns: isbns,
      isbn: preferredIsbn(isbns),
      publisher: cleanPublisher(_texts(r['publisher']).take(1).toList()),
      language: firstLanguage(_texts(r['language'])),
      sources: [name],
    );
  }
}

class NorwegianNationalLibrary extends BookCatalogue {
  const NorwegianNationalLibrary(super.client);

  @override
  String get name => 'Nasjonalbiblioteket';

  @override
  List<String> get homePrefixes => const ['97882'];

  @override
  Future<List<BookSearchResult>> byIsbn(String isbn) async {
    final body = await catalogueGet(client,
        Uri.https('api.nb.no', '/catalog/v1/items', {
          'q': 'isbn:$isbn',
          'size': '3',
        }));
    final embedded = _object(body)['_embedded'];
    return [
      if (embedded is Map<String, dynamic>)
        for (final item in _maps(embedded['items'])) ?_record(item['metadata']),
    ];
  }

  BookSearchResult? _record(Object? m) {
    if (m is! Map<String, dynamic>) return null;
    final (:title, :subtitle, statement: _) =
        splitLibraryTitle(_text(m['title']) ?? '');
    if (title.isEmpty) return null;
    final ids = m['identifiers'], origin = m['originInfo'];
    final isbns = isbnsIn([
      if (ids is Map<String, dynamic>) ...[
        ..._texts(ids['isbn13']),
        ..._texts(ids['isbn10']),
      ],
    ]);
    return BookSearchResult(
      workKey: '',
      title: title,
      subtitle: subtitle,
      // Everyone who worked on it, with no roles; the author comes first.
      authors: [
        for (final n in _texts(m['creators']).take(1)) cleanLibraryName(n),
      ],
      firstPublishYear:
          origin is Map<String, dynamic> ? yearIn(_text(origin['issued'])) : null,
      isbns: isbns,
      isbn: preferredIsbn(isbns),
      publisher:
          origin is Map<String, dynamic> ? _text(origin['publisher']) : null,
      pageCount: m['pageCount'] is int ? m['pageCount'] as int : null,
      language:
          firstLanguage([for (final l in _maps(m['languages'])) ?_text(l['code'])]),
      sources: [name],
    );
  }
}

/// openBD, the Japanese publishers' own open list.
class JapaneseBooks extends BookCatalogue {
  const JapaneseBooks(super.client);

  @override
  String get name => 'openBD';

  @override
  List<String> get homePrefixes => const ['9784'];

  @override
  Future<List<BookSearchResult>> byIsbn(String isbn) async {
    final body = await catalogueGet(
        client, Uri.https('api.openbd.jp', '/v1/get', {'isbn': isbn}));
    // A list with null in it for a number it does not know.
    return [
      for (final r in _maps(jsonDecode(body))) ?_record(r['summary']),
    ];
  }

  BookSearchResult? _record(Object? s) {
    if (s is! Map<String, dynamic>) return null;
    final title = _text(s['title']);
    if (title == null) return null;
    final isbns = isbnsIn([?_text(s['isbn'])]);
    final cover = _text(s['cover']);
    return BookSearchResult(
      workKey: '',
      title: title,
      // "夏目,漱石,1867-1916 吉田,…": people by spaces, parts by commas.
      authors: [
        for (final person in (_text(s['author']) ?? '').split(' '))
          if (person
              .split(',')
              .where((part) => !RegExp(r'\d').hasMatch(part))
              .join(' ')
              .replaceAll(RegExp(r'[／/].*$'), '')
              .trim() case final name when name.isNotEmpty)
            name,
      ],
      firstPublishYear: yearIn(_text(s['pubdate'])),
      isbns: isbns,
      isbn: preferredIsbn(isbns),
      coverUrl: cover == null ? null : Uri.tryParse(cover),
      publisher: _text(s['publisher']),
      sources: [name],
    );
  }
}

// ---------------------------------------------------------------------------
// Reading what librarians write

/// The Dublin Core elements under [root], whatever prefix they came with.
class _DublinCore {
  _DublinCore(XmlElement root) {
    for (final e in root.descendants.whereType<XmlElement>()) {
      if (e.name.namespaceUri?.startsWith('http://purl.org/dc/') != true) {
        continue;
      }
      // The German library's number for the record, which is built like an
      // ISBN-10, check digit and all.
      if (e.attributes.any((a) => a.value.endsWith(':IDN'))) continue;
      final text = e.innerText.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isNotEmpty) (_values[e.name.local] ??= []).add(text);
    }
  }

  final _values = <String, List<String>>{};

  List<String> all(String name) => _values[name] ?? const [];
  String? first(String name) => all(name).firstOrNull;

  late final List<String> isbns = isbnsIn(all('identifier'));
}

/// Every valid ISBN in [texts], as ISBN-13. Handles "ISBN 978-3-596-29431-2
/// Broschur : EUR 18.00" and a bare ten digits.
///
/// Libraries number their own records too, and one number in eleven passes for
/// an ISBN-10. So ten bare digits count only when nothing better is there.
List<String> isbnsIn(Iterable<String> texts) {
  final sure = <String>{}, bare = <String>{};
  for (final text in texts) {
    for (final m
        in RegExp(r'(?<![\dXx-])\d(?:[ -]?\d){8,11}[ -]?[\dXx](?![\d-])')
            .allMatches(text)) {
      final isbn = toIsbn13(m[0]!);
      if (isbn == null) continue;
      final labelled = m[0]!.contains('-') ||
          m[0]!.length >= 13 ||
          text.toUpperCase().contains('ISBN');
      (labelled ? sure : bare).add(isbn);
    }
  }
  return (sure.isEmpty ? bare : sure).toList();
}

String? preferredIsbn(List<String> isbns) => isbns.firstOrNull;

/// The year in "2019-05-17", "cop. 1972", "[2015]". Null for a year no printed
/// book can have.
int? yearIn(String? text) {
  for (final m in RegExp(r'(?<!\d)(1[4-9]\d\d|20\d\d)(?=\D|\d{2}\b|\d{4}\b|$)')
      .allMatches(text ?? '')) {
    return int.parse(m[1]!);
  }
  return null;
}

/// The page count in "843 Seiten", "1 vol. (790 p.) ; 23 cm", "647 pages".
/// Pages numbered apart ("4, 156, [1] s.") count as the longest run.
int? pagesIn(Iterable<String> formats) {
  for (final text in formats) {
    final m = RegExp(
      r'((?:\[?\d{1,5}\]?[,\s]+)*\[?\d{1,5}\]?)\s*(?:p\b|s\b|str\b|pag|seiten|bl\b)',
      caseSensitive: false,
    ).firstMatch(text);
    if (m == null) continue;
    final runs = [
      for (final n in RegExp(r'\d+').allMatches(m[1]!)) int.parse(n[0]!),
    ]..sort();
    if (runs.last > 0) return runs.last;
  }
  return null;
}

/// Takes a library's title line apart.
///
/// Libraries write "Title : subtitle / who wrote it ; who translated it". The
/// German one also starts with the series or original title in brackets.
({String title, String? subtitle, String? statement}) splitLibraryTitle(
    String raw) {
  // The marks around a word that is not used for sorting ("[The] Hobbit").
  var text = raw.replaceAll(RegExp('[\u0098\u009c\u0088\u0089]'), '').trim();
  text = text.replaceFirst(RegExp(r'^\[[^\]]*\]\s*;\s*'), '');
  // "[Texto impreso]", "[Text (visual) ; unmediated]": what kind of thing it is.
  text = text.replaceFirst(RegExp(r'\s*\[(?:[Tt]ext|[Mm]icro|[Rr]ecurso)[^\]]*\]'), '');
  String? statement;
  final slash = text.indexOf(' / ');
  if (slash > 0) {
    statement = text.substring(slash + 3).split(RegExp(r' ?; ')).first.trim();
    text = text.substring(0, slash);
    // Only a plain name is worth keeping: "Mircea Cărtărescu", but not "ed. by
    // the Institute for …".
    final words = statement.split(' ');
    if (words.length < 2 ||
        words.length > 4 ||
        words.any((w) => !RegExp(r'^\p{Lu}', unicode: true).hasMatch(w))) {
      statement = null;
    }
  }
  final colon = text.indexOf(RegExp(r' : '));
  final title = trimIsbd(colon > 0 ? text.substring(0, colon) : text);
  final subtitle = colon > 0 ? trimIsbd(text.substring(colon + 3)) : null;
  return (
    title: title,
    subtitle: subtitle == null || subtitle.isEmpty ? null : subtitle,
    statement: statement,
  );
}

/// Without the punctuation a cataloguer ends a field with.
String trimIsbd(String text) =>
    text.replaceAll(RegExp(r'^[\s,:;/=]+|[\s,:;/=]+$'), '').trim();

/// Whether a creator is an author. Libraries note the role after the name, in
/// their own language; a creator with no role is one.
bool isAuthorRole(String person) => !RegExp(
      r'übersetz|herausgeb|illustrat|vorwort|nachwort|erzähler|sprecher|'
      r'traducteur|éditeur|préfac|traduct|editor|translat|\b(?:trl|ill|edt|nrt)$',
      caseSensitive: false,
    ).hasMatch(person);

/// "Cărtărescu, Mircea (1956-....). Auteur du texte", "Mann, Thomas
/// [Verfasser]" and "Austen, Jane 1775-1817 (DE-588)118505173 aut" as a
/// reader would write them.
String cleanLibraryName(String raw) {
  var name = raw
      // The Spanish library's own number for the person.
      .replaceAll(RegExp(r'\bXX\d+\b'), ' ')
      .replaceFirst(RegExp(r'\s*[(\[<].*$'), '')
      .replaceFirst(RegExp(r'[,\s]+(?:ca\.? ?)?\d{3,4}\b.*$'), '')
      .trim()
      .replaceFirst(RegExp(r'[,;:\s]+$'), '');
  // A final full stop belongs to an initial ("Tolkien, J. R. R.").
  if (RegExp(r'\p{L}{2,}\.$', unicode: true).hasMatch(name)) {
    name = name.substring(0, name.length - 1);
  }
  return givenNameFirst(name);
}

/// "Călinescu, George" as "George Călinescu". Leaves "King, Jr." alone.
String givenNameFirst(String name) {
  final comma = name.indexOf(',');
  if (comma < 0 ||
      RegExp(r',\s*(?:Jr|Sr|I{2,3}|IV|Ph\.? ?D|M\.? ?D|Inc|Ltd)\b')
          .hasMatch(name)) {
    return name.trim();
  }
  final family = name.substring(0, comma).trim();
  final given = name
      .substring(comma + 1)
      .replaceAll(',', ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return given.isEmpty ? family : '$given $family';
}

/// The publisher in "Frankfurt am Main : Fischer Taschenbuch, 2025", "les
/// Éditions Noir sur blanc (Paris)" or the pair "Madrid", "Cátedra".
String? cleanPublisher(List<String> values) {
  if (values.isEmpty) return null;
  final withPlace = values.where((v) => v.contains(' : ')).firstOrNull;
  var text = withPlace == null
      ? values.last
      : withPlace.split(' : ').elementAt(1).split(' ; ').first;
  text = text
      .replaceFirst(RegExp(r'\s*\([^)]*\)\s*$'), '')
      .replaceFirst(RegExp(r'(?:,\s*|\s+)(?:cop\.?|c|©|p)?\s*\[?\d{4}\]?\.?$'), '');
  text = trimIsbd(text);
  return text.isEmpty ? null : text;
}

// ---------------------------------------------------------------------------
// JSON that may be any shape

Map<String, dynamic> _object(String body) {
  final value = jsonDecode(body);
  return value is Map<String, dynamic> ? value : const {};
}

Iterable<Map<String, dynamic>> _maps(Object? value) =>
    value is List ? value.whereType<Map<String, dynamic>>() : const [];

String? _text(Object? value) {
  if (value is List) return value.isEmpty ? null : _text(value.first);
  if (value is! String && value is! num) return null;
  final text = '$value'.trim();
  return text.isEmpty ? null : text;
}

List<String> _texts(Object? value) =>
    value is List ? [for (final v in value) ?_text(v)] : [?_text(value)];

/// The fields of a MARC record in its JSON form: `{"245": {"subfields": [{"a":
/// …}]}}`.
Iterable<({String tag, Map<String, String> subfields})> _marcFields(
    Object? marc) sync* {
  if (marc is! Map<String, dynamic>) return;
  for (final field in _maps(marc['fields'])) {
    for (final MapEntry(key: tag, :value) in field.entries) {
      if (value is! Map<String, dynamic>) continue;
      final subfields = <String, String>{};
      for (final sub in _maps(value['subfields'])) {
        for (final MapEntry(:key, :value) in sub.entries) {
          if (_text(value) case final text?) subfields.putIfAbsent(key, () => text);
        }
      }
      yield (tag: tag, subfields: subfields);
    }
  }
}

/// Quotes would end the search term early, and a bare `*` or `?` is a wildcard.
String cqlWords(String text) =>
    text.replaceAll(RegExp(r'["\\*?=<>()/]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
