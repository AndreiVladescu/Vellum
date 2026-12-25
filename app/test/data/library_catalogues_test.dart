// Reading what each library sends, from shortened copies of real answers.
// Every library writes names, titles and page counts its own way; what is
// pinned is that all of them come out as a reader would write them.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vellum/data/library_catalogues.dart';

/// No charset in the header, which is what several of them really do.
MockClient answers(String body) =>
    MockClient((_) async => http.Response.bytes(utf8.encode(body), 200));

String sru(String dc) => '''<?xml version="1.0" encoding="UTF-8"?>
<searchRetrieveResponse xmlns="http://www.loc.gov/zing/srw/"><records><record>
<recordData><dc xmlns:dc="http://purl.org/dc/elements/1.1/">$dc</dc></recordData>
</record></records></searchRetrieveResponse>''';

void main() {
  test('Google Books', () async {
    final found = await GoogleBooksClient(answers('''
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/terms">
<title type="text">Search results</title>
<entry><title type="text">Solenoid</title>
<link rel="http://schemas.google.com/books/2008/thumbnail" href="http://books.google.com/x"/>
<dc:creator>Mircea Cărtărescu</dc:creator><dc:date>2019-09-23</dc:date>
<dc:description>Muad&amp;#39;Dib.</dc:description><dc:format>1275 pages</dc:format>
<dc:format>book</dc:format><dc:identifier>ga2WDwAAQBAJ</dc:identifier>
<dc:identifier>ISBN:9783552059634</dc:identifier>
<dc:identifier>ISBN:3552059636</dc:identifier>
<dc:language>de</dc:language><dc:publisher>Paul Zsolnay Verlag</dc:publisher><dc:subject>Fiction</dc:subject>
<dc:title>Solenoid</dc:title><dc:title>Roman</dc:title></entry></feed>'''))
        .byIsbn('9783552059634');

    final book = found.single;
    expect(book.title, 'Solenoid');
    expect(book.subtitle, 'Roman');
    expect(book.authors, ['Mircea Cărtărescu']);
    expect(book.firstPublishYear, 2019);
    expect(book.pageCount, 1275);
    expect(book.publisher, 'Paul Zsolnay Verlag');
    expect(book.language, 'de');
    expect(book.description, "Muad'Dib.");
    expect(book.isbns, ['9783552059634'], reason: 'one book, two spellings');
    expect('${book.coverUrl}', contains('ga2WDwAAQBAJ'));
  });

  test('Google Books: no thumbnail, no cover; "0 pages" is unknown', () async {
    final found = await GoogleBooksClient(answers('''
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/terms">
<entry><dc:format>0 pages</dc:format><dc:identifier>abc</dc:identifier>
<dc:title>Dune</dc:title></entry></feed>'''))
        .search('dune');
    expect(found.single.coverUrl, isNull);
    expect(found.single.pageCount, isNull);
  });

  test('the German library', () async {
    final found = await GermanNationalLibrary(answers(sru('''
<dc:title>[Mann] ; Buddenbrooks : Verfall einer Familie : Roman / Thomas Mann ; mit einem Nachwort von Daniel Kehlmann</dc:title>
<dc:creator>Mann, Thomas [Verfasser]</dc:creator>
<dc:creator>Kehlmann, Daniel [Verfasser eines Nachworts]</dc:creator>
<dc:publisher>Frankfurt am Main : Fischer Taschenbuch</dc:publisher>
<dc:date>2025</dc:date><dc:language>ger</dc:language>
<dc:identifier>978-3-596-29431-2 Broschur : EUR 18.00 (DE)</dc:identifier>
<dc:identifier xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:type="dnb:IDN">1362379786</dc:identifier><dc:format>843 Seiten</dc:format>''')))
        .byIsbn('9783596294312');

    final book = found.single;
    expect(book.title, 'Buddenbrooks');
    expect(book.subtitle, 'Verfall einer Familie : Roman');
    expect(book.authors, ['Thomas Mann']);
    expect(book.publisher, 'Fischer Taschenbuch');
    expect(book.language, 'de');
    expect(book.isbns, ['9783596294312']);
    expect(book.pageCount, 843);
  });

  test('the French library, asked for both forms of the number', () async {
    Uri? asked;
    final client = MockClient((req) async {
      asked = req.url;
      return http.Response.bytes(
          utf8.encode(sru('''
<dc:title>Solénoïde / Mircea Cărtărescu ; traduit du roumain par Laure Hinckel</dc:title>
<dc:creator>Cărtărescu, Mircea (1956-....). Auteur du texte</dc:creator>
<dc:publisher>les Éditions Noir sur blanc (Paris)</dc:publisher>
<dc:date>2019</dc:date><dc:identifier>ISBN 9782882505804</dc:identifier>
<dc:format>1 vol. (790 p.) ; 23 cm</dc:format>''')),
          200);
    });
    final book =
        (await FrenchNationalLibrary(client).byIsbn('9782882505804')).single;

    expect(asked!.queryParameters['query'],
        'bib.isbn adj "9782882505804" or bib.isbn adj "2882505809"');
    expect(book.title, 'Solénoïde');
    expect(book.authors, ['Mircea Cărtărescu']);
    expect(book.publisher, 'les Éditions Noir sur blanc');
    expect(book.pageCount, 790);
  });

  test('swisscovery names only contributors, the author first', () async {
    final book = (await SwissLibraries(answers(sru('''
<dc:title>Pride and prejudice</dc:title>
<dc:contributor>Austen, Jane 1775-1817 (DE-588)118505173 aut</dc:contributor>
<dc:contributor>Jones, Vivien</dc:contributor><dc:date>2003</dc:date>
<dc:identifier>169005909</dc:identifier>
<dc:identifier>0141439513</dc:identifier>''')))
            .byIsbn('9780141439518'))
        .single;
    expect(book.authors, ['Jane Austen']);
    expect(book.isbns, ['9780141439518']);
  });

  test('the Spanish library gives the place and the publisher apart', () async {
    final book = (await SpanishNationalLibrary(answers(sru('''
<dc:title>Cien años de soledad [Texto impreso]</dc:title>
<dc:contributor>García Márquez, Gabriel 1927-2014</dc:contributor>
<dc:publisher>Madrid</dc:publisher><dc:publisher>Cátedra</dc:publisher>
<dc:date>1984</dc:date>''')))
            .byIsbn('9788437604947'))
        .single;
    expect(book.title, 'Cien años de soledad');
    expect(book.authors, ['Gabriel García Márquez']);
    expect(book.publisher, 'Cátedra');
  });

  test('the Italian libraries', () async {
    final book = (await ItalianLibraries(answers(jsonEncode({
      'numFound': 1,
      'briefRecords': [
        {
          'isbn': '978-88-06-21935-2',
          'autorePrincipale': 'Levi, Primo <1919-1987>',
          'titolo':
              'Se questo è un uomo / Primo Levi ; postfazione di Cesare Segre',
          'pubblicazione': 'Torino : Einaudi, 2015',
        },
      ],
    }))).byIsbn('9788806219352'))
        .single;
    expect(book.title, 'Se questo è un uomo');
    expect(book.authors, ['Primo Levi']);
    expect(book.publisher, 'Einaudi');
    expect(book.firstPublishYear, 2015);
  });

  test('the Polish library, from the MARC in the record', () async {
    Map<String, dynamic> field(String tag, Map<String, String> subs) => {
          tag: {
            'subfields': [
              for (final MapEntry(:key, :value) in subs.entries) {key: value},
            ],
          },
        };
    final book = (await PolishNationalLibrary(answers(jsonEncode({
      'bibs': [
        {
          'publicationYear': '2007',
          'isbnIssn': '9788308041086',
          'title': 'Wspomnienia z Kornwalii 1947-1957 / Wspomnienia z Kornwalii',
          'marc': {
            'fields': [
              {'001': 'b0000002199908'},
              field('041', {'a': 'pol'}),
              field('100', {'a': 'Kossak, Zofia', 'd': '(1889-1968)'}),
              field('245', {'a': 'Wspomnienia z Kornwalii 1947-1957 /'}),
              field('260', {'a': 'Kraków :', 'b': 'Wydawnictwo Literackie,'}),
              field('300', {'a': '255, [4] s. :'}),
            ],
          },
        },
      ],
    }))).byIsbn('9788308041086'))
        .single;
    expect(book.title, 'Wspomnienia z Kornwalii 1947-1957');
    expect(book.authors, ['Zofia Kossak']);
    expect(book.publisher, 'Wydawnictwo Literackie');
    expect(book.language, 'pl');
    expect(book.pageCount, 255);
  });

  test('the Swedish libraries', () async {
    final book = (await SwedishLibraries(answers(jsonEncode({
      'xsearch': {
        'list': [
          {
            'title': 'Män som hatar kvinnor',
            'creator': 'Larsson, Stieg, 1954-2004',
            'isbn': ['9113014080', '9789113014081'],
            'publisher': ['Stockholm : Norstedt', 'Smedjebacken : Scandbook'],
            'date': '2005',
            'language': 'swe',
          },
        ],
      },
    }))).byIsbn('9789113014081'))
        .single;
    expect(book.title, 'Män som hatar kvinnor',
        reason: 'read as UTF-8 even when the header does not say so');
    expect(book.authors, ['Stieg Larsson']);
    expect(book.publisher, 'Norstedt');
    expect(book.language, 'sv');
  });

  test('the Norwegian library', () async {
    final book = (await NorwegianNationalLibrary(answers(jsonEncode({
      '_embedded': {
        'items': [
          {
            'metadata': {
              'title': 'Kurtby',
              'creators': ['Loe, Erlend', 'Hiorthøy, Kim'],
              'identifiers': {
                'isbn13': ['9788202289331'],
              },
              'originInfo': {'publisher': 'Cappelen Damm', 'issued': '2008'},
              'pageCount': 117,
              'languages': [
                {'code': 'nob'},
              ],
            },
          },
        ],
      },
    }))).byIsbn('9788202289331'))
        .single;
    expect(book.authors, ['Erlend Loe']);
    expect(book.pageCount, 117);
    expect(book.language, 'no');
    expect(book.isbns, ['9788202289331']);
  });

  test('openBD, which answers null for a book it does not know', () async {
    expect(await JapaneseBooks(answers('[null]')).byIsbn('9784101010014'),
        isEmpty);
    final book = (await JapaneseBooks(answers(jsonEncode([
      {
        'summary': {
          'isbn': '9784101010014',
          'title': '吾輩は猫である',
          'publisher': '新潮社',
          'pubdate': '200306',
          'cover': '',
          'author': '夏目,漱石,1867-1916',
        },
      },
    ]))).byIsbn('9784101010014'))
        .single;
    expect(book.authors, ['夏目 漱石']);
    expect(book.firstPublishYear, 2003);
    expect(book.coverUrl, isNull);
  });

  test('a page that is not a record throws, so it counts as no answer', () {
    expect(GermanNationalLibrary(answers('<html><body>Sorry')).byIsbn('1'),
        throwsA(anything));
    expect(SwedishLibraries(answers('Sorry')).byIsbn('1'), throwsA(anything));
  });

  test('quotes in a title cannot break out of the search term', () {
    expect(cqlWords('Say "Aloha" and tit=*'), 'Say Aloha and tit');
  });

  test('names', () {
    expect(cleanLibraryName('Tolkien, J. R. R. 1892-1973'), 'J. R. R. Tolkien');
    expect(cleanLibraryName('Homer'), 'Homer');
    expect(givenNameFirst('Martin Luther King, Jr.'), 'Martin Luther King, Jr.');
    expect(givenNameFirst('Mircea Cărtărescu'), 'Mircea Cărtărescu');
  });

  test('ISBNs in running text', () {
    expect(isbnsIn(['ISBN 3-442-77115-3 kart.']), ['9783442771158']);
    expect(isbnsIn(['1272076091', 'ISBN 978-3-442-77115-8']), ['9783442771158'],
        reason: 'a record number that happens to pass the check');
    expect(isbnsIn(['0141439513']), ['9780141439518']);
    expect(isbnsIn(['1272076092', '(OCoLC)434639662']), isEmpty);
  });

  test('publishers', () {
    expect(cleanPublisher(['Penguin Group 2015']), 'Penguin Group');
    expect(cleanPublisher(['Torino : Einaudi, c2015']), 'Einaudi');
  });

  test('years and pages', () {
    expect(yearIn('cop. 1972'), 1972);
    expect(yearIn('[s.a.]'), isNull);
    expect(yearIn('19991'), isNull);
    expect(pagesIn(['pdf', '4, 156, [1] s.']), 156);
    expect(pagesIn(['23 cm']), isNull);
  });
}
