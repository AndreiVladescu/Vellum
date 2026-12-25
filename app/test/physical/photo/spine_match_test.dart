// Which book a spine is. A wrong match is the expensive mistake here, so most
// of these are about when *not* to be sure.
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/physical/photo/seen_shelf.dart';
import 'package:vellum/physical/photo/spine_match.dart';

SeenBook spine(String text, {double sure = 0.9, List<String> parts = const []}) {
  LineReading read(String t) =>
      LineReading.of([for (final w in t.split(' ')) (w, sure)])!;
  return SeenBook(
    box: const PhotoBox(0, 0, 30, 300),
    text: text,
    readings: [read(text), for (final p in parts) read(p)],
    parts: [
      for (final (i, p) in parts.indexed)
        SeenBook(
            box: PhotoBox(0, i * 100, 30, i * 100 + 90),
            text: p,
            readings: [read(p)]),
    ],
  );
}

LibraryTitle title(String title, [String? author]) => LibraryTitle(
    id: title, title: title, authors: [?author]);

final library = SpineMatcher([
  title('The Grapes of Wrath', 'John Steinbeck'),
  title('Lolita', 'Vladimir Nabokov'),
  title('Elric', 'Michael Moorcock'),
  title('The Weird of the White Wolf', 'Michael Moorcock'),
  title('Twisted Love', 'Ana Huang'),
  title('Twisted Lies', 'Ana Huang'),
  title('Scarpetta', 'Patricia Cornwell'),
  title('Ludwig Wittgenstein', 'Ray Monk'),
  title('On Certainty', 'Ludwig Wittgenstein'),
  title('Orbitor. Aripa stângă', 'Mircea Cărtărescu'),
  title('Moromeții', 'Marin Preda'),
  title('It', 'Stephen King'),
  title('The Remains of the Day', 'Kazuo Ishiguro'),
]);

void main() {
  test('a clean title is the book', () {
    expect(library.match(spine('THE GRAPES OF WRATH')).bookId,
        'The Grapes of Wrath');
  });

  test('misread letters and split words are forgiven', () {
    expect(library.match(spine('THE GRAPE5 0F WRA TH STEINBECK')).bookId,
        'The Grapes of Wrath');
    expect(library.match(spine('Lhe Remains of the Dav ISHIGURO')).bookId,
        'The Remains of the Day');
  });

  test('Romanian letters match with and without their marks', () {
    expect(library.match(spine('MARIN PREDA MOROMETII')).bookId, 'Moromeții');
    expect(library.match(spine('Mircea Cartarescu ORBITOR')).bookId,
        'Orbitor. Aripa stângă');
  });

  test('a short title inside a longer one is a question at most', () {
    expect(library.match(spine('ELRIC OF MELNIBONÉ')).isSure, isFalse);
    expect(library.match(spine('PATRICIA CORNWELL THE SCARPETTA FACTOR')).isSure,
        isFalse);
  });

  test('two books that fit alike are a question, with both as answers', () {
    final match = library.match(spine('TWISTED L ANA HUANG'));
    expect(match.isSure, isFalse);
    final both = library.match(spine('TWISTED LIOE ANA HUANG'));
    expect(both.isSure, isFalse);
    expect(both.candidates.map((c) => c.bookId),
        containsAll(['Twisted Love', 'Twisted Lies']));
  });

  test('a book named after an author is not every book by them', () {
    expect(library.match(spine('Ludwig Wittgenstein The Blue Books')).candidates,
        isEmpty);
    expect(library.match(spine('LUDWIG WITTGENSTEIN')).isSure, isFalse);
    expect(library.match(spine('WITTGENSTEIN On Certainty')).bookId,
        'On Certainty');
  });

  test('an author alone, noise, and tiny titles match nothing for sure', () {
    expect(library.match(spine('MICHAEL MOORCOCK')).isSure, isFalse);
    expect(library.match(spine('oo wal ea ii')).candidates, isEmpty);
    expect(library.match(spine('IT')).isSure, isFalse);
  });

  test('two books taken for one spine are told apart', () {
    final photo = SeenPhoto(
      width: 100,
      height: 400,
      by: SeenBy.device,
      shelves: [
        SeenShelf(box: const PhotoBox(0, 0, 30, 300), books: [
          spine('THE GRAPES OF WRATH NABOKOV LOLITA',
              parts: ['THE GRAPES OF WRATH', 'NABOKOV LOLITA']),
        ]),
      ],
    );
    final matched = library.matchPhoto(photo);
    expect([for (final b in matched.photo.books) matched.matches[b]!.bookId],
        ['The Grapes of Wrath', 'Lolita']);
  });

  test('the poorer of two claims to one book becomes a question', () {
    final good = spine('THE GRAPES OF WRATH JOHN STEINBECK');
    final poor = spine('THE GRAPEB OE WRAIH STEINBECK');
    expect(library.match(poor).isSure, isTrue);
    final matched = library.matchPhoto(SeenPhoto(
      width: 100,
      height: 400,
      by: SeenBy.device,
      shelves: [
        SeenShelf(box: const PhotoBox(0, 0, 90, 300), books: [poor, good]),
      ],
    ));
    expect(matched.matches[good]!.isSure, isTrue);
    expect(matched.matches[poor]!.isSure, isFalse);
  });

  test("a model's title and author are enough", () {
    const seen = SeenBook(
      box: PhotoBox(0, 0, 1, 1),
      title: 'The Weird of the White Wolf',
      author: 'Moorcock',
    );
    expect(library.match(seen).bookId, 'The Weird of the White Wolf');
  });
}
