// Finding the book behind a barcode (8/23 note: "some of the books I scan are
// not found by the database of the isbns, how can I broaden it?").
//
// Pinned here: who is asked, how their answers are checked against each other,
// and that a catalogue being down is never mistaken for a book nobody knows.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vellum/data/metadata.dart';

const _utf8 = {'content-type': 'text/xml; charset=utf-8'};

/// Google's feed with one volume in it, or none.
String googleFeed({String? title, String? author, List<String> isbns = const []}) =>
    '''
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/terms">
${title == null ? '' : '''
<entry><title type="text">$title</title>
${author == null ? '' : '<dc:creator>$author</dc:creator>'}
<dc:identifier>volumeId</dc:identifier>
${[for (final i in isbns) '<dc:identifier>ISBN:$i</dc:identifier>'].join()}
<dc:title>$title</dc:title></entry>'''}
</feed>''';

/// The catalogues, each answering only for the numbers it is told about.
/// Records every address it is asked for.
({MockClient client, List<Uri> asked}) catalogues({
  Map<String, String> openLibrarySearch = const {},
  Map<String, String> googleBooks = const {},
  Map<String, Map<String, dynamic>> openLibraryEditions = const {},
  Map<String, String> swiss = const {},
}) {
  final asked = <Uri>[];
  return (
    asked: asked,
    client: MockClient((req) async {
      asked.add(req.url);
      final query = req.url.queryParameters;
      switch (req.url.host) {
        case 'openlibrary.org' when req.url.path == '/search.json':
          final isbn = (query['q'] ?? '').replaceFirst('isbn:', '');
          final title = openLibrarySearch[isbn];
          return http.Response(
            jsonEncode({
              'docs': [
                if (title != null)
                  {
                    'key': '/works/OL1W',
                    'title': title,
                    'isbn': [isbn],
                  },
              ],
            }),
            200,
          );
        case 'openlibrary.org':
          final key = query['bibkeys'] ?? '';
          final data = openLibraryEditions[key.replaceFirst('ISBN:', '')];
          return http.Response(jsonEncode({key: ?data}), 200);
        case 'www.google.com':
          final isbn = (query['q'] ?? '').replaceFirst('isbn:', '');
          final title = googleBooks[isbn];
          return http.Response(
              googleFeed(title: title, isbns: [isbn]), 200, headers: _utf8);
        case 'swisscovery.slsp.ch':
          final isbn = (query['query'] ?? '').replaceFirst('alma.isbn=', '');
          final title = swiss[isbn];
          return http.Response(
            '<r><recordData xmlns:dc="http://purl.org/dc/elements/1.1/">'
            '${title == null ? '' : '<dc:title>$title</dc:title>'
                '<dc:identifier>$isbn</dc:identifier>'}'
            '</recordData></r>',
            200,
            headers: _utf8,
          );
        default:
          return http.Response('not here', 404);
      }
    }),
  );
}

BookSearchResult record(
  String title, {
  String source = 'A',
  List<String> isbns = const [_dune13],
  List<String> authors = const [],
  String? publisher,
  int? pages,
}) =>
    BookSearchResult(
      workKey: '',
      title: title,
      authors: authors,
      publisher: publisher,
      pageCount: pages,
      isbns: isbns,
      sources: [source],
    );

const _dune13 = '9780441013593';
const _dune10 = '0441013597';
const _romanian = '9789735020231';

void main() {
  MetadataService service(http.Client client) =>
      MetadataService(client: client, grace: const Duration(milliseconds: 20));

  group('who is asked', () {
    test('Open Library and Google Books are asked together', () async {
      final net = catalogues(openLibrarySearch: {_dune13: 'Dune'});
      final found = await service(net.client).lookupByIsbn(_dune13);

      expect(found?.title, 'Dune');
      expect({for (final u in net.asked) u.host},
          {'openlibrary.org', 'www.google.com'},
          reason: 'and nobody else while the book has been found');
    });

    test('Google Books alone is enough', () async {
      final net = catalogues(googleBooks: {_dune13: 'Dune'});
      final found = await service(net.client).lookupByIsbn(_dune13);

      expect(found?.title, 'Dune');
      expect(found?.sources, ['Google Books']);
    });

    test('the edition record is used when no index has the book', () async {
      // The edition exists in Open Library but was never folded into a work,
      // so the search index cannot see it.
      final net = catalogues(openLibraryEditions: {
        _dune13: {
          'title': 'Dune',
          'authors': [
            {'name': 'Herbert, Frank'},
          ],
          'publishers': [
            {'name': 'Ace'},
          ],
          'number_of_pages': 617,
          'publish_date': 'August 1990',
          'cover': {'large': 'https://covers.openlibrary.org/b/id/1-L.jpg'},
        },
      });

      final found = await service(net.client).lookupByIsbn(_dune13);

      expect(found?.title, 'Dune');
      expect(found?.authors, ['Frank Herbert']);
      expect(found?.publisher, 'Ace');
      expect(found?.pageCount, 617);
      expect(found?.firstPublishYear, 1990, reason: 'the year out of the date');
      expect(
          found?.largeCoverUrl.toString(), contains('covers.openlibrary.org'));
    });

    test('the library of the country is asked in the first round', () async {
      final net = catalogues(swiss: {_romanian: 'Adevărata călătorie'});
      final found = await service(net.client).lookupByIsbn(_romanian);

      expect(found?.title, 'Adevărata călătorie');
      expect(net.asked.map((u) => u.host), isNot(contains('services.dnb.de')),
          reason: 'the others are for when that finds nothing');
    });

    test('every other library is asked before giving up', () async {
      final net = catalogues();
      expect(await service(net.client).lookupByIsbn(_dune13), isNull);

      expect(
        {for (final u in net.asked) u.host},
        containsAll([
          'services.dnb.de',
          'catalogue.bnf.fr',
          'catalogo.bne.es',
          'opac.sbn.it',
          'data.bn.org.pl',
          'jsru.kb.nl',
          'libris.kb.se',
          'api.nb.no',
          'api.openbd.jp',
          'swisscovery.slsp.ch',
        ]),
      );
    });

    test('the ten-digit form of the barcode is tried as well', () async {
      // A record made before 2007 and never re-indexed.
      final net = catalogues(openLibrarySearch: {_dune10: 'Dune'});
      final found = await service(net.client).lookupByIsbn(_dune13);

      expect(found?.title, 'Dune');
      expect(found?.isbn, _dune13,
          reason: 'the 13-digit form is what the library dedupes by');
    });

    test('a 979 barcode has no ten-digit form to ask for', () async {
      const newer = '9791234567896';
      final net = catalogues();
      await service(net.client).lookupByIsbn(newer);

      expect(net.asked.where((u) => u.host == 'www.google.com'), hasLength(1));
    });
  });

  group('when a catalogue is down', () {
    test('the others answer for it', () async {
      final client = MockClient((req) async {
        if (req.url.path == '/search.json') throw const _DeadSocket();
        if (req.url.host != 'openlibrary.org') {
          return http.Response('not found', 404);
        }
        return http.Response(
            jsonEncode({
              'ISBN:$_dune13': {'title': 'Dune'},
            }),
            200);
      });

      final found = await service(client).lookupByIsbn(_dune13);
      expect(found?.title, 'Dune');
    });

    test('a slow one is not waited for once another has the book', () async {
      final never = Completer<http.Response>();
      final net = catalogues(openLibrarySearch: {_dune13: 'Dune'});
      final client = MockClient((req) => req.url.host == 'www.google.com'
          ? never.future
          : net.client.get(req.url));

      final found = await service(client)
          .lookupByIsbn(_dune13)
          .timeout(const Duration(seconds: 2));
      expect(found?.title, 'Dune');
    });

    test('a busy one is asked again', () async {
      var asked = 0;
      final client = MockClient((req) async {
        if (req.url.host != 'www.google.com') {
          return http.Response('not found', 404);
        }
        return ++asked == 1
            ? http.Response('slow down', 503)
            : http.Response(googleFeed(title: 'Dune', isbns: [_dune13]), 200,
                headers: _utf8);
      });

      final found = await service(client).lookupByIsbn(_dune13);
      expect(found?.title, 'Dune');
    });

    test('nothing answering at all is an error, not "no such book"', () async {
      // Offline. Saying "nobody knows this book" would be wrong, and would
      // stop the scanner from trying it again.
      final offline = MockClient((_) async => throw const _DeadSocket());

      expect(service(offline).lookupByIsbn(_dune13),
          throwsA(isA<CataloguesUnreachable>()));
      expect(service(offline).search('Dune'),
          throwsA(isA<CataloguesUnreachable>()));
    });
  });

  group('checking the answers against each other', () {
    test('a record of another book is dropped', () {
      final found = combineLookups([
        record('Something Else', isbns: ['9780575081581']),
        record('Dune', source: 'B'),
      ], _dune13);
      expect(found?.title, 'Dune');
      expect(found?.sources, ['B']);
    });

    test('nothing but other books is no answer', () {
      expect(
          combineLookups(
              [record('Something Else', isbns: ['9780575081581'])], _dune13),
          isNull);
    });

    test('a record without any ISBN is taken, and marked uncertain', () {
      final found = combineLookups([record('Dune', isbns: [])], _dune13);
      expect(found?.title, 'Dune');
      expect(found?.confirmed, isFalse);
      expect(found?.isbn, _dune13);
    });

    test('a record with this ISBN beats one without', () {
      final found = combineLookups(
          [record('Duna', isbns: []), record('Dune', source: 'B')], _dune13);
      expect(found?.title, 'Dune');
      expect(found?.confirmed, isTrue);
    });

    test('the title most catalogues give wins', () {
      final found = combineLookups([
        record('Wrongly filed book', source: 'A'),
        record('Dune', source: 'B'),
        record('Dune: a novel', source: 'C'),
      ], _dune13);
      expect(found?.title, 'Dune');
      expect(found?.sources, ['B', 'C']);
    });

    test('one catalogue with many copies has one vote', () {
      final found = combineLookups([
        record('Dune', source: 'A'),
        record('Wrong', source: 'B'),
        record('Wrong', source: 'B'),
      ], _dune13);
      expect(found?.title, 'Dune');
    });

    test('blanks are filled from those that agree, never from the others', () {
      final found = combineLookups([
        record('Dune', source: 'A', publisher: 'Ace'),
        record('Dune', source: 'B', authors: ['Frank Herbert']),
        record('Other Book', source: 'C', pages: 99),
      ], _dune13);
      expect(found?.publisher, 'Ace');
      expect(found?.authors, ['Frank Herbert']);
      expect(found?.pageCount, isNull);
    });

    test('accents and ordinary capitals win over their absence', () {
      final found = combineLookups([
        record('PADUREA SPANZURATILOR', authors: ['Liviu Rebreanu']),
        record('Pădurea spânzuraților', source: 'B'),
      ], _dune13);
      expect(found?.title, 'Pădurea spânzuraților');
    });

    test('a title in its own alphabet beats a transliteration', () {
      final found = combineLookups([
        record('Gosudarstvennai\u{FE20}a\u{FE21}', source: 'A'),
        record('Государственная', source: 'B'),
      ], _dune13);
      expect(found?.title, 'Государственная');
    });
  });

  group('searching by words', () {
    test('both big catalogues answer, the same book listed once', () async {
      final client = MockClient((req) async => switch (req.url.host) {
            'openlibrary.org' => http.Response(
                jsonEncode({
                  'docs': [
                    {
                      'key': '/works/OL1W',
                      'title': 'A Companion to Dune',
                      'author_name': ['Somebody'],
                    },
                    {
                      'key': '/works/OL2W',
                      'title': 'Dune',
                      'author_name': ['Frank Herbert'],
                      'isbn': [_dune10],
                    },
                  ],
                }),
                200),
            'www.google.com' => http.Response(
                googleFeed(
                    title: 'Dune', author: 'Frank Herbert', isbns: [_dune13]),
                200,
                headers: _utf8),
            _ => http.Response('not found', 404),
          });

      final found = await service(client).search('Dune', author: 'Frank Herbert');
      expect([for (final r in found) r.title], ['Dune', 'A Companion to Dune'],
          reason: 'the closest match first');
    });

    test('an ISBN typed in the search box is looked up as one', () async {
      final net = catalogues(googleBooks: {_dune13: 'Dune'});
      final found = await service(net.client).search('978-0-441-01359-3');
      expect(found.single.isbn, _dune13);
    });

    test('a title made of digits is still a title', () async {
      final net = catalogues();
      expect(await service(net.client).search('1984'), isEmpty);
      expect(net.asked.map((u) => u.queryParameters['q']), contains('1984'));
    });
  });

  group('from a photographed cover', () {
    /// Open Library, knowing only the titles it is given.
    MockClient shop(Map<String, String> authorOf, {List<String>? asked}) =>
        MockClient((req) async {
          if (req.url.path != '/search.json') {
            return http.Response('not found', 404);
          }
          final q = req.url.queryParameters['q']!.toLowerCase();
          asked?.add(q);
          return http.Response(
              jsonEncode({
                'docs': [
                  for (final MapEntry(:key, :value) in authorOf.entries)
                    // Every word asked for has to be in the record.
                    if (q.split(' ').every(
                        '$key $value'.toLowerCase().split(' ').contains))
                      {
                        'key': '/works/$key',
                        'title': key,
                        'author_name': [value],
                      },
                ],
              }),
              200);
        });

    test('a wrong author does not hide the book', () async {
      // "Polirom" is the publisher, and the line that looked like a name.
      final found = await service(shop({'Orbitor': 'Mircea Cartarescu'}))
          .searchByCover(
              title: 'Orbitor',
              author: 'Polirom',
              printed: ['MIRCEA CARTARESCU', 'Orbitor', 'Polirom']);
      expect(found.first.title, 'Orbitor');
    });

    test('a right first answer is the only question', () async {
      final asked = <String>[];
      await service(shop({'Dune': 'Frank Herbert'}, asked: asked)).searchByCover(
          title: 'Dune', author: 'Frank Herbert', printed: ['DUNE']);
      expect(asked, ['dune frank herbert']);
    });

    test('a slogan taken for the title does not hide the book', () async {
      final found = await service(shop({
        'Saturday': 'Ian McEwan',
        'Atonement': 'Ian McEwan',
      })).searchByCover(
          title: 'Shortlisted for the Booker Prize',
          author: 'Ian McEwan',
          printed: ['IAN McEWAN', 'Atonement']);
      expect(found.first.title, 'Atonement');
    });

    test('books that are not on the cover are left out', () async {
      final found = await service(shop({
        'Dune': 'Frank Herbert',
        'Herbert Hoover Dune Frank Sand': 'Somebody Else',
      })).searchByCover(
          title: 'Dune', author: 'Frank Herbert', printed: const []);
      expect(found.first.title, 'Dune');
    });

    test('a misread letter still counts', () {
      const book = BookSearchResult(
          workKey: '', title: 'Solenoid', authors: ['Mircea Cărtărescu']);
      expect(coverScore(book, ['solenold', 'mircea', 'cartarescu']), 2);
      expect(coverScore(book, ['dune']), 0);
    });

    test('offline is still an error', () {
      final offline = MockClient((_) async => throw const _DeadSocket());
      expect(service(offline).searchByCover(title: 'Dune'),
          throwsA(isA<CataloguesUnreachable>()));
    });
  });

  group('covers', () {
    final jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 1, 2]);
    final png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1, 2]);
    final google = Uri.parse('https://books.google.com/x');

    test('Google\'s "no cover" card is not a cover', () async {
      final client = MockClient((req) async => http.Response.bytes(png, 200));
      final cover = await service(client).downloadCover(BookSearchResult(
          workKey: '', title: 'Dune', otherCovers: [google]));
      expect(cover, isNull);
    });

    test('the next one is tried when the first is missing', () async {
      final client = MockClient((req) async => req.url.host == google.host
          ? http.Response.bytes(jpeg, 200)
          : http.Response('no', 404));
      final cover = await service(client).downloadCover(BookSearchResult(
          workKey: '', title: 'Dune', isbn: _dune13, otherCovers: [google]));
      expect(cover, jpeg);
    });

    test('a page that is not a picture is not a cover', () async {
      final client = MockClient((_) async => http.Response('<html>', 200));
      final cover = await service(client).downloadCover(
          const BookSearchResult(workKey: '', title: 'Dune', isbn: _dune13));
      expect(cover, isNull);
    });
  });
}

/// A dead socket, without dragging dart:io in.
class _DeadSocket implements Exception {
  const _DeadSocket();
}
