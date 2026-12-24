// Opening a book at a search hit to look at it must not move the bookmark; the
// first page really turned after it may.
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/reader/peek.dart';

void main() {
  test('an ordinary opening saves from the first page', () {
    final peek = Peek(looking: false);
    expect(peek.counts(12), isTrue);
    expect(peek.counts(13), isTrue);
  });

  test('arriving at a search hit is not a place to save', () {
    final peek = Peek(looking: true);
    expect(peek.counts(300), isFalse);
    expect(peek.counts(300), isFalse, reason: 'reported twice, still no turn');
  });

  test('turning the page is, and so is coming back', () {
    final peek = Peek(looking: true)..counts(300);
    expect(peek.counts(301), isTrue);
    expect(peek.counts(300), isTrue);
  });

  test('the view settling on a neighbouring page is not a turn', () {
    final peek = Peek(looking: true)..counts(300);
    expect(peek.counts(301, settling: true), isFalse);
    expect(peek.counts(301), isFalse);
    expect(peek.counts(302), isTrue);
  });

  test('a hit past the end counts from the page it landed on', () {
    final peek = Peek(looking: true);
    expect(peek.counts(280), isFalse, reason: 'asked for 300, has 280 pages');
    expect(peek.counts(279), isTrue);
  });
}
