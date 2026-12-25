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

  /// Nothing on it could be read, or too little to say which book it is.
  unread,
}

class ShelfCheck {
  ShelfCheck._(
      this.matched, List<Book> library, this._expected, this._saysEnough)
      : _library = {for (final b in library) b.id: b};

  /// Looks every book of [photo] up in [library].
  ///
  /// [expected] are the books the room says stand here. A spine that fits
  /// nothing well is held against those of them that were not seen: it takes
  /// less to ask "is this the one?" than to find a book among all of them.
  factory ShelfCheck.of(
    SeenPhoto photo,
    List<Book> library,
    Map<String, List<String>> authors, {
    Set<String> expected = const {},
  }) {
    final matcher = SpineMatcher([
      for (final b in library)
        LibraryTitle(
          id: b.id,
          title: b.title,
          subtitle: b.subtitle,
          authors: authors[b.id] ?? const [],
        ),
    ]);
    final matched = matcher.matchPhoto(photo);
    final found = <String>{};
    final leftovers = <SeenBook>[];
    for (final seen in matched.photo.books) {
      final match = matched.matches[seen] ?? SpineMatch.none;
      final offered = [
        for (final c in match.candidates.take(_mostOffered)) c.bookId,
      ];
      if (match.bookId case final id?) {
        found.add(id);
      } else if (offered.any(expected.contains)) {
        found.addAll(offered);
      } else {
        leftovers.add(seen);
      }
    }
    return ShelfCheck._(
      matched,
      library,
      matcher.askAbout(leftovers, expected.difference(found)),
      {
        for (final seen in matched.photo.books)
          if (matcher.saysEnough(seen)) seen,
      },
    );
  }

  static const _mostOffered = 3;

  final MatchedPhoto matched;
  final Map<String, Book> _library;

  /// Which expected book a spine may be, for those that say too little to be
  /// found in the whole library.
  final Map<SeenBook, String> _expected;
  final Set<SeenBook> _saysEnough;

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
    // After "none of these" the person has looked at it, and may want to add it.
    final legible =
        _said.containsKey(seen) ? seen.isReadable : _saysEnough.contains(seen);
    return legible ? SpineState.unknown : SpineState.unread;
  }

  /// The book [seen] is asked about only because the room has it here. Null
  /// once that book turned out to be another spine.
  Book? expectedFor(SeenBook seen) {
    final id = _expected[seen];
    if (id == null) return null;
    final taken = photo.books.any((b) => b != seen && bookOf(b)?.id == id);
    return taken ? null : _library[id];
  }

  /// The few books [seen] may be, best first.
  List<Book> candidatesFor(SeenBook seen) {
    final expected = expectedFor(seen);
    return [
      ?expected,
      for (final c
          in (matched.matches[seen] ?? SpineMatch.none).candidates)
        if (c.bookId != expected?.id) ?_library[c.bookId],
    ].take(_mostOffered).toList();
  }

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
    Map<String, String> borrowers = const {},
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
      borrowers: borrowers,
    );
  }
}
