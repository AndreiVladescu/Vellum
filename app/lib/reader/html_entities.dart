/// Decoding HTML character references (`&mdash;`, `&#8217;`, `&#x2019;`).
///
/// One decoder, because a chapter's text is worked out twice: `stripHtml` makes
/// the text that is searched, spoken and measured, and `mapHtmlText` the same
/// text with the place of each character in the markup. Were they to disagree
/// on a single reference, every highlight after it would be off.
library;

/// A character reference, whole: the semicolon is required, as it is in the
/// XHTML an EPUB is made of. A bare `&` is only an ampersand.
final _reference =
    RegExp(r'&(?:#([0-9]{1,7})|#[xX]([0-9A-Fa-f]{1,6})|([A-Za-z][A-Za-z0-9]*));');

/// The reference starting at [at] in [html]: what it stands for and where it
/// ends. Null when there is none there, or none that is known.
({String text, int end})? htmlEntityAt(String html, int at) {
  final match = _reference.matchAsPrefix(html, at);
  if (match == null) return null;
  final text = _decode(match);
  return text == null ? null : (text: text, end: match.end);
}

/// [text] with its character references decoded, each of them once:
/// `&amp;lt;` is the text `&lt;`, not a `<`.
String decodeHtmlEntities(String text) =>
    text.replaceAllMapped(_reference, (m) => _decode(m) ?? m[0]!);

String? _decode(Match m) {
  final name = m[3];
  final code = name != null
      ? _named[name]
      : m[1] != null
          ? int.parse(m[1]!)
          : int.parse(m[2]!, radix: 16);
  if (code == null) return null;
  if (name == null) return String.fromCharCode(_fromNumber(code));
  return String.fromCharCode(code);
}

/// The character a number means, read as a browser reads it: 128 to 159 are the
/// Windows punctuation old converters meant by them (`&#146;` is a curly
/// apostrophe), and what is no character at all is the replacement mark.
int _fromNumber(int code) {
  if (code >= 0x80 && code <= 0x9f) return _windows1252[code - 0x80];
  if (code == 0 || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff)) {
    return 0xfffd;
  }
  return code;
}

const _windows1252 = [
  0x20ac, 0x81, 0x201a, 0x0192, 0x201e, 0x2026, 0x2020, 0x2021, //
  0x02c6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8d, 0x017d, 0x8f, //
  0x90, 0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014, //
  0x02dc, 0x2122, 0x0161, 0x203a, 0x0153, 0x9d, 0x017e, 0x0178, //
];

/// The names HTML 4 and XHTML define (and XML's `apos`), each with its code
/// point in hex.
final Map<String, int> _named = {
  for (final entry in _names.trim().split(' '))
    entry.substring(0, entry.indexOf(':')):
        int.parse(entry.substring(entry.indexOf(':') + 1), radix: 16),
};

const _names =
    'apos:27 quot:22 amp:26 lt:3c gt:3e nbsp:a0 iexcl:a1 cent:a2 pound:a3 '
    'curren:a4 yen:a5 brvbar:a6 sect:a7 uml:a8 copy:a9 ordf:aa laquo:ab '
    'not:ac shy:ad reg:ae macr:af deg:b0 plusmn:b1 sup2:b2 sup3:b3 acute:b4 '
    'micro:b5 para:b6 middot:b7 cedil:b8 sup1:b9 ordm:ba raquo:bb frac14:bc '
    'frac12:bd frac34:be iquest:bf Agrave:c0 Aacute:c1 Acirc:c2 Atilde:c3 '
    'Auml:c4 Aring:c5 AElig:c6 Ccedil:c7 Egrave:c8 Eacute:c9 Ecirc:ca Euml:cb '
    'Igrave:cc Iacute:cd Icirc:ce Iuml:cf ETH:d0 Ntilde:d1 Ograve:d2 '
    'Oacute:d3 Ocirc:d4 Otilde:d5 Ouml:d6 times:d7 Oslash:d8 Ugrave:d9 '
    'Uacute:da Ucirc:db Uuml:dc Yacute:dd THORN:de szlig:df agrave:e0 '
    'aacute:e1 acirc:e2 atilde:e3 auml:e4 aring:e5 aelig:e6 ccedil:e7 '
    'egrave:e8 eacute:e9 ecirc:ea euml:eb igrave:ec iacute:ed icirc:ee '
    'iuml:ef eth:f0 ntilde:f1 ograve:f2 oacute:f3 ocirc:f4 otilde:f5 ouml:f6 '
    'divide:f7 oslash:f8 ugrave:f9 uacute:fa ucirc:fb uuml:fc yacute:fd '
    'thorn:fe yuml:ff OElig:152 oelig:153 Scaron:160 scaron:161 Yuml:178 '
    'fnof:192 circ:2c6 tilde:2dc Alpha:391 Beta:392 Gamma:393 Delta:394 '
    'Epsilon:395 Zeta:396 Eta:397 Theta:398 Iota:399 Kappa:39a Lambda:39b '
    'Mu:39c Nu:39d Xi:39e Omicron:39f Pi:3a0 Rho:3a1 Sigma:3a3 Tau:3a4 '
    'Upsilon:3a5 Phi:3a6 Chi:3a7 Psi:3a8 Omega:3a9 alpha:3b1 beta:3b2 '
    'gamma:3b3 delta:3b4 epsilon:3b5 zeta:3b6 eta:3b7 theta:3b8 iota:3b9 '
    'kappa:3ba lambda:3bb mu:3bc nu:3bd xi:3be omicron:3bf pi:3c0 rho:3c1 '
    'sigmaf:3c2 sigma:3c3 tau:3c4 upsilon:3c5 phi:3c6 chi:3c7 psi:3c8 '
    'omega:3c9 thetasym:3d1 upsih:3d2 piv:3d6 ensp:2002 emsp:2003 thinsp:2009 '
    'zwnj:200c zwj:200d lrm:200e rlm:200f ndash:2013 mdash:2014 lsquo:2018 '
    'rsquo:2019 sbquo:201a ldquo:201c rdquo:201d bdquo:201e dagger:2020 '
    'Dagger:2021 bull:2022 hellip:2026 permil:2030 prime:2032 Prime:2033 '
    'lsaquo:2039 rsaquo:203a oline:203e frasl:2044 euro:20ac image:2111 '
    'weierp:2118 real:211c trade:2122 alefsym:2135 larr:2190 uarr:2191 '
    'rarr:2192 darr:2193 harr:2194 crarr:21b5 lArr:21d0 uArr:21d1 rArr:21d2 '
    'dArr:21d3 hArr:21d4 forall:2200 part:2202 exist:2203 empty:2205 '
    'nabla:2207 isin:2208 notin:2209 ni:220b prod:220f sum:2211 minus:2212 '
    'lowast:2217 radic:221a prop:221d infin:221e ang:2220 and:2227 or:2228 '
    'cap:2229 cup:222a int:222b there4:2234 sim:223c cong:2245 asymp:2248 '
    'ne:2260 equiv:2261 le:2264 ge:2265 sub:2282 sup:2283 nsub:2284 sube:2286 '
    'supe:2287 oplus:2295 otimes:2297 perp:22a5 sdot:22c5 lceil:2308 '
    'rceil:2309 lfloor:230a rfloor:230b lang:2329 rang:232a loz:25ca '
    'spades:2660 clubs:2663 hearts:2665 diams:2666 ';
