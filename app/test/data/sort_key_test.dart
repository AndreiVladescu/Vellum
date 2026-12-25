import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/data/sort_key.dart';

/// Keys a list is ordered by. Whatever is asked for has to sort strictly
/// between its neighbours, or a moved book lands somewhere else.
void main() {
  void between(String? a, String? b) {
    final key = sortKeyBetween(a, b);
    final why = '$a < $key < $b';
    expect(key, matches(RegExp(r'^[0-9A-Za-z]*[1-9A-Za-z]$')), reason: why);
    if (a != null) expect(a.compareTo(key), lessThan(0), reason: why);
    if (b != null) expect(key.compareTo(b), lessThan(0), reason: why);
  }

  test('fits between neighbours that leave little room', () {
    for (final (a, b) in [
      (null, null),
      ('V', null),
      ('z', null),
      ('zz', null),
      (null, '1'),
      (null, '01'),
      (null, '0001'),
      ('V', 'W'),
      ('V', 'V1'),
      ('V', 'V01'),
      ('Vz', 'W'),
      ('Vzzz', 'W'),
      ('V', 'W1'),
      ('V5', 'V6'),
      ('V5k', 'V6'),
      ('Z', 'a'),
      ('9', 'A'),
    ]) {
      between(a, b);
    }
  });

  test('a list reordered at random stays in the order it was put in', () {
    final random = Random(7);
    final keys = <String>[];
    for (var i = 0; i < 5000; i++) {
      final at = random.nextInt(keys.length + 1);
      final a = at == 0 ? null : keys[at - 1];
      final b = at == keys.length ? null : keys[at];
      between(a, b);
      keys.insert(at, sortKeyBetween(a, b));
      if (random.nextInt(3) == 0) keys.removeAt(random.nextInt(keys.length));
    }
    expect(keys, [...keys]..sort());
  });

  test('always between the same two books still works', () {
    var high = 'W';
    for (var i = 0; i < 500; i++) {
      between('V', high);
      high = sortKeyBetween('V', high);
    }
    var low = 'V';
    for (var i = 0; i < 500; i++) {
      between(low, 'W');
      low = sortKeyBetween(low, 'W');
    }
  });

  test('keys stay short when books only ever go to an end', () {
    var last = sortKeyBetween(null, null);
    var first = last;
    for (var i = 0; i < 1000; i++) {
      between(last, null);
      last = sortKeyBetween(last, null);
      between(null, first);
      first = sortKeyBetween(null, first);
    }
    expect(last.length, lessThan(20));
    expect(first.length, lessThan(20));
  });
}
