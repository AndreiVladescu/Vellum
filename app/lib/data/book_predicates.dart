import 'package:drift/drift.dart';

import '../audio/audio_formats.dart';
import 'database.dart';
import 'search_index.dart';
import 'smart_rules.dart';
import 'title_match.dart';

/// `book_files.format` values that are audio, as an SQL list. Built from
/// [audioFormats] so the two cannot drift; the values are our own constants.
final audioFormatsSql = audioFormats.map((f) => "'$f'").join(', ');

/// A condition on a row of `books`, with what a live query has to watch for it.
class BookPredicate {
  const BookPredicate(this.sql, {this.vars = const [], this.tables = const {}});

  final String sql;
  final List<Variable> vars;

  /// Beyond `books` itself.
  final Set<ResultSetImplementation<dynamic, dynamic>> tables;
}

/// Every way the shelf narrows its books, once: the filters on the main screen
/// and the rules of a smart shelf are the same conditions, so a filter saved as
/// a shelf finds the same books.
class BookPredicates {
  BookPredicates(this.db);

  final VellumDatabase db;

  /// In the library: not in the trash, and not merely wished for.
  static const owned =
      "books.deleted_at IS NULL AND books.status <> 'wishlist'";

  /// One text variable per value, for an `IN (...)`.
  static (String, List<Variable>) _list(List<String> values) => (
        List.filled(values.length, '?').join(', '),
        [for (final v in values) Variable.withString(v)],
      );

  BookPredicate status(List<String> any) {
    final (marks, vars) = _list(any);
    return BookPredicate('books.status IN ($marks)', vars: vars);
  }

  /// Tagged with one of these genres, by exact name.
  BookPredicate genre(List<String> any) {
    final (marks, vars) = _list(any);
    return BookPredicate(
      'EXISTS (SELECT 1 FROM book_genres bg JOIN genres g '
      'ON g.id = bg.genre_id WHERE bg.book_id = books.id '
      'AND g.name IN ($marks))',
      vars: vars,
      tables: {db.bookGenres, db.genres},
    );
  }

  BookPredicate author(List<String> any) {
    final (marks, vars) = _list(any);
    return BookPredicate(
      'EXISTS (SELECT 1 FROM book_authors ba JOIN authors a '
      'ON a.id = ba.author_id WHERE ba.book_id = books.id '
      'AND a.name IN ($marks))',
      vars: vars,
      tables: {db.bookAuthors, db.authors},
    );
  }

  BookPredicate series(List<String> any) {
    final (marks, vars) = _list(any);
    return BookPredicate(
      'books.series_id IN (SELECT s.id FROM series s WHERE s.name IN ($marks))',
      vars: vars,
      tables: {db.series},
    );
  }

  /// In one of these languages, by code.
  BookPredicate language(List<String> any) {
    final (marks, vars) = _list([
      for (final code in any) code == RuleKind.languageNotKnown ? '' : code,
    ]);
    return BookPredicate("COALESCE(books.language, '') IN ($marks)",
        vars: vars);
  }

  /// On one of these shelves, by hand.
  BookPredicate onShelf(List<String> ids) {
    final (marks, vars) = _list(ids);
    return BookPredicate(
      'books.id IN (SELECT book_id FROM shelf_books WHERE shelf_id IN ($marks))',
      vars: vars,
      tables: {db.shelfBooks},
    );
  }

  /// Anything with an audio part, whether or not it also has text.
  BookPredicate get hasAudio => BookPredicate(
        'EXISTS (SELECT 1 FROM book_files af WHERE '
        'af.book_id = books.id AND af.format IN ($audioFormatsSql))',
        tables: {db.bookFiles},
      );

  BookPredicate _format(String format) => switch (format) {
        RuleKind.audioFormatValue => hasAudio,
        'paper' => BookPredicate(
            'EXISTS (SELECT 1 FROM physical_copies pc '
            'WHERE pc.book_id = books.id)',
            tables: {db.physicalCopies},
          ),
        _ => BookPredicate(
            'EXISTS (SELECT 1 FROM book_files bf '
            'WHERE bf.book_id = books.id AND bf.format = ?)',
            vars: [Variable.withString(format)],
            tables: {db.bookFiles},
          ),
      };

  /// What typing [query] in the search box finds: title, subtitle, author,
  /// genre, publisher or ISBN by the start of each word, or `genre:<name>`.
  /// Null when there is nothing to look for.
  BookPredicate? search(String query) {
    final q = query.trim();
    final byGenre = q.toLowerCase().startsWith('genre:');
    final match = byGenre
        ? ftsMatchQuery(q.toLowerCase().substring('genre:'.length).trim(),
            column: 'genres')
        : ftsMatchQuery(q);
    if (match == null) return null;
    return BookPredicate(
      'books.id IN (SELECT book_id FROM book_search WHERE book_search MATCH ?)',
      vars: [Variable.withString(match)],
      tables: {db.bookAuthors, db.authors, db.bookGenres, db.genres},
    );
  }

  /// [text] anywhere in the title, capitals and accents aside.
  BookPredicate titleContains(String text) => BookPredicate(
        'books.title GLOB ?',
        vars: [Variable.withString(containsPattern(text))],
      );

  BookPredicate get onLoan => BookPredicate(
        'EXISTS (SELECT 1 FROM physical_copies pc JOIN loans l '
        'ON l.copy_id = pc.id WHERE pc.book_id = books.id '
        'AND l.returned_at IS NULL)',
        tables: {db.physicalCopies, db.loans},
      );

  BookPredicate _missing(String what) => switch (what) {
        'cover' => const BookPredicate('books.cover_path IS NULL'),
        'isbn' => const BookPredicate("COALESCE(books.isbn, '') = ''"),
        'author' => BookPredicate(
            'NOT EXISTS (SELECT 1 FROM book_authors ba '
            'WHERE ba.book_id = books.id)',
            tables: {db.bookAuthors},
          ),
        'genre' => BookPredicate(
            'NOT EXISTS (SELECT 1 FROM book_genres bg '
            'WHERE bg.book_id = books.id)',
            tables: {db.bookGenres},
          ),
        'pages' => const BookPredicate('books.page_count IS NULL'),
        'year' => const BookPredicate('books.published_year IS NULL'),
        'language' =>
          const BookPredicate("COALESCE(books.language, '') = ''"),
        'rating' => const BookPredicate('books.rating IS NULL'),
        _ => throw ArgumentError.value(what, 'what'),
      };

  static BookPredicate _number(String column, SmartRule rule) {
    final op = switch (rule.compare!) {
      RuleCompare.atLeast => '>=',
      RuleCompare.atMost => '<=',
      RuleCompare.under || RuleCompare.before => '<',
      RuleCompare.over || RuleCompare.after => '>',
      RuleCompare.exactly => '=',
    };
    return BookPredicate('$column $op ?',
        vars: [Variable.withInt(rule.number!)]);
  }

  /// Since midnight that many days ago, so it changes once a day and not with
  /// every look at it.
  static BookPredicate _since(String column, int days, DateTime now) =>
      BookPredicate('$column >= ?', vars: [
        Variable.withDateTime(DateTime(now.year, now.month, now.day - days)),
      ]);

  static BookPredicate _join(Iterable<BookPredicate> parts, String word) =>
      BookPredicate(
        parts.map((p) => '(${p.sql})').join(' $word '),
        vars: [for (final p in parts) ...p.vars],
        tables: {for (final p in parts) ...p.tables},
      );

  BookPredicate _rule(SmartRule rule, DateTime now) {
    final values = rule.values;
    final is_ = switch (rule.kind) {
      RuleKind.status => status(values),
      RuleKind.rating => _number('books.rating', rule),
      RuleKind.genre => genre(values),
      RuleKind.author => author(values),
      RuleKind.series => series(values),
      RuleKind.language => language(values),
      RuleKind.format => _join(values.map(_format), 'OR'),
      RuleKind.pages => _number('books.page_count', rule),
      RuleKind.year => _number('books.published_year', rule),
      RuleKind.added => _since('books.created_at', rule.number!, now),
      RuleKind.finished => _since('books.finished_at', rule.number!, now),
      RuleKind.everFinished => const BookPredicate(
          "books.status = 'finished' OR books.finished_at IS NOT NULL "
          'OR books.read_count > 0'),
      RuleKind.onLoan => onLoan,
      RuleKind.shelf => onShelf(values),
      RuleKind.title => titleContains(rule.text!),
      RuleKind.search => search(rule.text!) ?? const BookPredicate('1'),
      RuleKind.missing => _join(values.map(_missing), 'OR'),
    };
    if (!rule.negated) return is_;
    // An answer nobody knows (a book in no series) is a "no" and so passes a
    // "not", where SQL's NOT NULL would drop the book.
    return BookPredicate('NOT COALESCE((${is_.sql}), 0)',
        vars: is_.vars, tables: is_.tables);
  }

  /// On the smart shelf [smart]. Always [owned] books only.
  BookPredicate rules(SmartRules smart, {DateTime? now}) {
    if (!smart.canFill) return const BookPredicate('0');
    final at = now ?? DateTime.now();
    final known = [
      for (final r in smart.rules)
        if (r is SmartRule) _rule(r, at),
    ];
    final matching = known.isEmpty
        ? const BookPredicate(owned)
        : _join([
            const BookPredicate(owned),
            _join(known, smart.matchAll ? 'AND' : 'OR'),
          ], 'AND');
    final limit = smart.limit;
    if (limit == null) return matching;
    // The first few of the shelf, before any filter on the main screen: those
    // narrow the 20 newest, they don't look for 20 others.
    return BookPredicate(
      'books.id IN (SELECT books.id FROM books WHERE ${matching.sql} '
      'ORDER BY ${orderBy(smart.sort)} LIMIT $limit)',
      vars: matching.vars,
      tables: {
        ...matching.tables,
        if (smart.sort == SmartSort.author) ...[db.bookAuthors, db.authors],
        if (smart.sort == SmartSort.series) db.series,
      },
    );
  }

  /// The first author's name, by position.
  static const firstAuthor = '(SELECT LOWER(a.name) FROM book_authors ba '
      'JOIN authors a ON a.id = ba.author_id '
      'WHERE ba.book_id = books.id ORDER BY ba.position LIMIT 1)';

  static const seriesName =
      '(SELECT LOWER(s.name) FROM series s WHERE s.id = books.series_id)';

  /// An `ORDER BY`. Books without the thing they are sorted by come last, and
  /// ties go by title. [author] and [series] may name columns a query already
  /// selected, to not work them out again.
  static String orderBy(
    SmartSort sort, {
    String author = firstAuthor,
    String series = seriesName,
  }) {
    final by = switch (sort) {
      SmartSort.title => '',
      SmartSort.author => '$author IS NULL, $author, ',
      SmartSort.series => '$series IS NULL, $series, '
          'books.series_index IS NULL, books.series_index, ',
      SmartSort.year =>
        'books.published_year IS NULL, books.published_year, ',
      SmartSort.yearNewest =>
        'books.published_year IS NULL, books.published_year DESC, ',
      SmartSort.addedNewest => 'books.created_at DESC, ',
      SmartSort.addedOldest => 'books.created_at, ',
      SmartSort.finishedNewest =>
        'books.finished_at IS NULL, books.finished_at DESC, ',
      SmartSort.ratingHighest => 'books.rating IS NULL, books.rating DESC, ',
      SmartSort.pagesFewest => 'books.page_count IS NULL, books.page_count, ',
      SmartSort.pagesMost => 'books.page_count IS NULL, books.page_count DESC, ',
    };
    return '${by}LOWER(books.title), books.id';
  }
}

/// A `GLOB` pattern for [text] anywhere, whatever its capitals and accents.
///
/// SQLite's own `LOWER` and `LIKE` only know the English alphabet, so "Știință"
/// would not be found as "știință". A pattern that lists the forms of each
/// letter, `[sSșȘ]`, needs no function of ours inside the database.
String containsPattern(String text) {
  final out = StringBuffer('*');
  for (final rune in text.trim().runes) {
    final char = String.fromCharCode(rune);
    final forms = letterForms(char);
    if (forms.length > 1 || '*?['.contains(char)) {
      out.write('[${forms.join()}]');
    } else if (forms.isNotEmpty) {
      out.write(char);
    }
  }
  out.write('*');
  return out.toString();
}
