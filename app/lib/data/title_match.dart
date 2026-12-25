/// Comparing titles and names from different catalogues.
///
/// Two libraries never write the same book the same way: "Solénoïde" and
/// "SOLENOIDE", "Cărtărescu, Mircea" and "Mircea Cartarescu". This folds the
/// spelling away. It keeps letters of every alphabet, so a Russian title is
/// compared by its words and not reduced to nothing.
library;

const _folds = {
  'a': 'àáâãäåāăąǎạảấầẩẫậắằẳẵặ',
  'c': 'çćĉċč',
  'd': 'ďđð',
  'e': 'èéêëēĕėęěẹẻẽếềểễệ',
  'g': 'ĝğġģ',
  'h': 'ĥħ',
  'i': 'ìíîïĩīĭįıỉị',
  'j': 'ĵ',
  'k': 'ķ',
  'l': 'ĺļľŀł',
  'n': 'ñńņňŋ',
  'o': 'òóôõöøōŏőơọỏốồổỗộớờởỡợ',
  'r': 'ŕŗř',
  's': 'śŝşšș',
  't': 'ţťŧț',
  'u': 'ùúûüũūŭůűųưụủứừửữự',
  'w': 'ŵ',
  'y': 'ýÿŷỳỵỷỹ',
  'z': 'źżž',
  'ae': 'æ',
  'oe': 'œ',
  'ss': 'ß',
  'th': 'þ',
};

final Map<int, String> _foldOf = {
  for (final MapEntry(:key, :value) in _folds.entries)
    for (final rune in value.runes) rune: key,
};

/// [text] in lower case with its accents removed. Combining marks (an `ă`
/// written as `a` and a breve) are dropped too.
String foldAccents(String text) {
  final out = StringBuffer();
  for (final rune in text.toLowerCase().runes) {
    if (rune >= 0x300 && rune <= 0x36f) continue;
    final folded = _foldOf[rune];
    folded == null ? out.writeCharCode(rune) : out.write(folded);
  }
  return out.toString();
}

/// Every way [char] is written with or without an accent, small and capital:
/// "s" gives s, S, ș, Ș and the rest. Just itself for anything but a letter,
/// and nothing for a combining mark, which is an accent and no letter.
Set<String> letterForms(String char) {
  final folded = foldAccents(char);
  if (folded.isEmpty) return const {};
  final small = {
    char.toLowerCase(),
    if (folded.length == 1) ...[
      folded,
      for (final rune in (_folds[folded] ?? '').runes) String.fromCharCode(rune),
    ],
  };
  return {
    ...small,
    // "ß" has a two-letter capital, which is no form of one letter.
    for (final c in small)
      if (c.toUpperCase().length == c.length) c.toUpperCase(),
  };
}

/// The words of [text], folded, without punctuation.
List<String> matchWords(String text) => [
      for (final word in foldAccents(text)
          // An apostrophe joins: "L'Étranger" and "Letranger" are one word.
          .replaceAll(RegExp("['’ʼ`]"), '')
          .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)))
        if (word.isNotEmpty) word,
    ];

const _articles = {'the', 'a', 'an'};

/// [title] as a key: the same for "The Dispossessed" and "Dispossessed, The".
String titleKey(String title) {
  final words = matchWords(title);
  final kept = [
    for (final word in words)
      if (!_articles.contains(word)) word,
  ];
  return (kept.isEmpty ? words : kept).join(' ');
}

/// Whether two catalogues' titles name the same book. One often carries the
/// subtitle and the other leaves it out, so a title that begins with the whole
/// of the other agrees with it.
bool titlesAgree(String a, String b) {
  final x = titleKey(a), y = titleKey(b);
  if (x.isEmpty || y.isEmpty) return false;
  if (x == y || x.startsWith('$y ') || y.startsWith('$x ')) return true;
  final xs = x.split(' ').toSet(), ys = y.split(' ').toSet();
  final shared = xs.intersection(ys).length;
  return shared >= 2 && shared / xs.union(ys).length >= 0.6;
}

/// Whether two words differ by one letter: changed, missing or extra.
bool oneLetterOff(String a, String b) {
  if (a == b) return false;
  final (short, long) = a.length <= b.length ? (a, b) : (b, a);
  if (long.length - short.length > 1) return false;
  var i = 0;
  while (i < short.length && short[i] == long[i]) {
    i++;
  }
  return long.length == short.length
      ? short.substring(i + 1) == long.substring(i + 1)
      : short.substring(i) == long.substring(i + 1);
}

/// How much of what was asked for is in a result, from 0 to 1.
double wordsFound(List<String> wanted, List<String> inResult) {
  final words = wanted.toSet();
  if (words.isEmpty) return 0;
  final there = inResult.toSet();
  return words.where(there.contains).length / words.length;
}
