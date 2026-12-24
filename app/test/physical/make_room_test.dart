// Giving a book another size: who steps aside, who refuses.
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/physical/make_room.dart';

void main() {
  StandingBook book(String id, double x, {double y = 1, double w = 0.02, double h = 0.2}) =>
      (id: id, x: x, y: y, w: w, h: h);

  Map<String, ({double x, double y})>? resize(
    List<StandingBook> books, {
    double width = 0.02,
    double height = 0.2,
    double right = 1,
    List<({double start, double end})> fixed = const [],
  }) =>
      makeRoomFor('a',
          width: width,
          height: height,
          books: books,
          surface: 1,
          left: 0,
          right: right,
          fixed: fixed);

  Matcher at(double x, [double y = 1]) => isA<({double x, double y})>()
      .having((p) => p.x, 'x', closeTo(x, 1e-9))
      .having((p) => p.y, 'y', closeTo(y, 1e-9));

  test('with room beside it, nobody moves', () {
    expect(resize([book('a', 0.1), book('b', 0.2)], width: 0.08), isEmpty);
    expect(resize([book('a', 0.1), book('b', 0.12)], width: 0.01), isEmpty);
  });

  test('neighbours are pushed only as far as needed', () {
    final moves = resize([
      book('a', 0.1), book('b', 0.12), book('c', 0.15), book('d', 0.5),
    ], width: 0.05)!;
    expect(moves, {'b': at(0.15), 'c': at(0.17)});
  });

  test('at the end of the shelf the row backs up to the left', () {
    final moves = resize([
      book('z', 0.05), book('a', 0.16), book('b', 0.18),
    ], width: 0.05, right: 0.2)!;
    expect(moves, {'a': at(0.13)});
  });

  test('a row with no slack left refuses', () {
    expect(
        resize([book('z', 0), book('a', 0.02), book('b', 0.04)],
            width: 0.05, right: 0.06),
        isNull);
    expect(resize([book('a', 0)], width: 0.3, right: 0.2), isNull);
  });

  test('nobody is pushed through a divider', () {
    final row = [book('a', 0.1), book('b', 0.12), book('c', 0.2)];
    expect(resize(row, width: 0.04, fixed: [(start: 0.17, end: 0.19)]),
        {'b': at(0.14)});
    // Past it there is plenty, but before it only what the row can back into.
    expect(resize(row, width: 0.1, fixed: [(start: 0.17, end: 0.19)]),
        {'a': at(0.05), 'b': at(0.15)});
    expect(resize(row, width: 0.16, fixed: [(start: 0.17, end: 0.19)]), isNull);
  });

  test('a stack goes with the book under it, and up when that grows', () {
    final books = [
      book('a', 0.1, w: 0.2, h: 0.03),
      book('up', 0.11, y: 1.03, w: 0.18, h: 0.03),
      book('b', 0.3, w: 0.2, h: 0.03),
      book('on b', 0.31, y: 1.03, w: 0.18, h: 0.03),
    ];
    expect(resize(books, width: 0.25, height: 0.05), {
      'up': at(0.11, 1.05),
      'b': at(0.35),
      'on b': at(0.36, 1.03),
    });
  });

  test('a book on a stack refuses to grow into the one beside it', () {
    final books = [
      book('base', 0.1, w: 0.2, h: 0.03),
      book('a', 0.1, y: 1.03, w: 0.2, h: 0.03),
      book('tall', 0.31),
    ];
    expect(resize(books, width: 0.205, height: 0.03), isEmpty);
    expect(resize(books, width: 0.25, height: 0.03), isNull);
  });

  test('books that already overlapped do not block a change', () {
    final books = [book('a', 0.1), book('b', 0.5), book('c', 0.505)];
    expect(resize(books, width: 0.05), isEmpty);
  });
}
