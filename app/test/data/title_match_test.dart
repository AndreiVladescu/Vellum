// Comparing titles across catalogues that never spell one the same way.
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/data/title_match.dart';

void main() {
  test('accents, capitals and articles do not matter', () {
    expect(titleKey('PĂDUREA SPÂNZURAŢILOR'), titleKey('Padurea spanzuratilor'));
    expect(titleKey('Pădurea spânzuraților'), titleKey('Pădurea spânzuraţilor'),
        reason: 'comma-below and cedilla are both in use');
    expect(titleKey('Ca\u0306rt\u0327i'), 'carti',
        reason: 'accents written as separate marks');
    expect(titleKey('The Dispossessed'), titleKey('Dispossessed, The'));
    expect(titleKey('L’Étranger'), titleKey("L'etranger"));
  });

  test('other alphabets are compared, not thrown away', () {
    expect(titleKey('Мастер и Маргарита'), isNot(titleKey('Война и мир')));
    expect(titlesAgree('Мастер и Маргарита', 'Война и мир'), isFalse);
  });

  test('a title of articles alone keeps them', () {
    expect(titleKey('A'), 'a');
  });

  test('a missing subtitle is still the same book', () {
    expect(titlesAgree('Buddenbrooks', 'Buddenbrooks: Verfall einer Familie'),
        isTrue);
    expect(titlesAgree('Dune', 'Dungeon'), isFalse);
    expect(titlesAgree('', 'Dune'), isFalse);
  });
}
