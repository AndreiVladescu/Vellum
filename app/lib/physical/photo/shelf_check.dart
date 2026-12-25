/// A read photo, the library's guesses, and what the person has said about
/// them. The state behind both photo pages; pure, and nothing here writes to
/// the library.
library;

import '../../data/database.dart';
import '../layout_repository.dart' show PlacedBook;
import '../stocktake.dart';
import 'seen_shelf.dart';
import 'spine_match.dart';

/// Where a seen book stands with the library.
enum SpineState {
  /// It is a book of the library.
  known,

  /// It may be one of a few; the person has to say.
  unsure,

  /// Its spine was read, and it is no book of the library.
  unknown,

  /// Nothing on it could be read.
  unread,
}

class ShelfCheck {
  ShelfCheck(this.matched, List<Book> library)
      : _library = {for (final b in library) b.id: b};

  /// Looks every book of [photo] up in [library].
  factory ShelfCheck.of(
    SeenPhoto photo,
    List<Book> library,
    Map<String, List<String>> authors,
  ) =>
      ShelfCheck(
        SpineMatcher([
          for (final b in library)
            LibraryTitle(
              id: b.id,
              title: b.title,
              subtitle: b.subtitle,
              authors: authors[b.id] ?? const [],
            ),
        ]).matchPhoto(photo),
        library,
      );

  final MatchedPhoto matched;
  final Map<String, Book> _library;

  /// What the person said: a book, or null for "none of the library's".
  final _said = <SeenBook, Book?>{};

  SeenPhoto get photo => matched.photo;

  void settle(SeenBook seen, Book? book) => _said[seen] = book;

  Book? bookOf(SeenBook seen) {
    if (_said.containsKey(seen)) return _said[seen];
    return _library[matched.matches[seen]?.bookId];
  }

  SpineState stateOf(SeenBook seen) {
    if (bookOf(seen) != null) return SpineState.known;
    if (!_said.containsKey(seen) && candidatesFor(seen).isNotEmpty) {
      return SpineState.unsure;
    }
    return seen.isReadable ? SpineState.unknown : SpineState.unread;
  }

  /// The few books [seen] may be, best first.
  List<Book> candidatesFor(SeenBook seen) => [
        for (final c in (matched.matches[seen] ?? SpineMatch.none)
            .candidates
            .take(3))
          ?_library[c.bookId],
      ];

  List<SeenBook> inState(SpineState state) => [
        for (final b in photo.books)
          if (stateOf(b) == state) b,
      ];

  /// Every seen book that is one of the library's.
  Map<SeenBook, Book> get known => {
        for (final b in photo.books)
          b: ?bookOf(b),
      };

  /// Against what a room says stands here. A book somebody still has to decide
  /// about is not called missing.
  StocktakeResult against(
    List<PlacedBook> placed, {
    String? Function(String bookId)? locationOf,
  }) {
    final open = {
      for (final seen in inState(SpineState.unsure))
        for (final b in candidatesFor(seen)) b.id,
    };
    final found = {for (final b in known.values) b.id};
    return reconcile(
      placed: [
        for (final p in placed)
          if (found.contains(p.book.id) || !open.contains(p.book.id)) p,
      ],
      foundBookIds: found,
      library: _library.values.toList(),
      locationOf: locationOf,
    );
  }
}
