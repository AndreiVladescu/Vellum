// The one decoder behind an EPUB's text: what is searched, read aloud, and
// measured for highlights.
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/reader/html_entities.dart';

void main() {
  test('named, decimal and hex references', () {
    expect(
      decodeHtmlEntities('&#8220;Don&rsquo;t&#x201D; &mdash; caf&eacute;'),
      '“Don’t” — café',
    );
    expect(decodeHtmlEntities('&lt;p&gt; &quot;x&quot; &apos;y&#39;'),
        '<p> "x" \'y\'');
    expect(decodeHtmlEntities('&Eacute;&eacute;'), 'Éé',
        reason: 'the case of a name matters');
  });

  test('each is decoded once', () {
    expect(decodeHtmlEntities('&amp;lt;'), '&lt;');
    expect(decodeHtmlEntities('&amp;#233;'), '&#233;');
  });

  test('what is not a reference is left as it is', () {
    for (final text in ['AT&T', 'a & b', '&nosuchname;', '&#;', '&#xyz;', '&']) {
      expect(decodeHtmlEntities(text), text);
    }
  });

  test('numbers are read as a browser reads them', () {
    expect(decodeHtmlEntities('&#128512;'), '\u{1F600}');
    expect(decodeHtmlEntities('&#146;&#150;'), '’–',
        reason: 'Windows punctuation, from old converters');
    expect(decodeHtmlEntities('&#0;&#xD800;&#x110000;&#9999999;'),
        '\uFFFD\uFFFD\uFFFD\uFFFD');
  });

  test('says where a reference ends', () {
    expect(htmlEntityAt('a&mdash;b', 1), (text: '—', end: 8));
    expect(htmlEntityAt('a&mdash;b', 0), isNull);
  });
}
