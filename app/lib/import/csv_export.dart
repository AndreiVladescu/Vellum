import 'dart:convert';

import '../data/database.dart';
import '../data/library_repository.dart';
import 'csv_import.dart';

/// Writes the library as CSV, under the column names [CsvImport] reads, so an
/// export imports back as the same books. Where the console's export
/// (`server/web/console/export.js`) has a column, the name is the console's.
///
/// What the importer ignores comes last and is there for a spreadsheet.
class CsvExport {
  static const _personalColumn = 'private notes';

  static List<String> columns({required bool privateNotes}) => [
        'title',
        'subtitle',
        'authors',
        'published_year',
        'publisher',
        'isbn',
        'page_count',
        'language',
        'series',
        'series_index',
        'tags',
        'description',
        'status',
        'rating',
        'date_read',
        'read_count',
        if (privateNotes) _personalColumn,
        // Ignored by the importer.
        'date_started',
        'formats',
        'file_count',
        'physical_copies',
        'has_cover',
        'created_at',
      ];

  /// The file's bytes for the books with [ids] (all of them when null).
  ///
  /// Books in the trash and private notes are left out unless asked for.
  /// Starts with a byte-order mark, without which Excel reads "ă" as "Ä".
  static Future<List<int>> build(
    LibraryRepository repository, {
    Set<String>? ids,
    bool includeTrash = false,
    bool includePrivateNotes = false,
  }) async {
    final db = repository.db;
    final books = [
      for (final book in await db.select(db.books).get())
        if ((ids == null || ids.contains(book.id)) &&
            (includeTrash || book.deletedAt == null))
          book,
    ]..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));

    final authors = await repository.queries.watchAuthorsByBook().first;
    final genres = await repository.queries.watchGenresByBook().first;
    final series = {
      for (final s in await db.select(db.series).get()) s.id: s.name,
    };
    final formats = <String, List<String>>{};
    for (final f in await db.select(db.bookFiles).get()) {
      (formats[f.bookId] ??= []).add(f.format);
    }
    final copies = <String, int>{};
    for (final c in await db.select(db.physicalCopies).get()) {
      copies[c.bookId] = (copies[c.bookId] ?? 0) + 1;
    }

    final names = columns(privateNotes: includePrivateNotes);
    final out = StringBuffer('\uFEFF');
    void row(Iterable<String> cells) =>
        out.write('${cells.map(_quoted).join(',')}\r\n');
    row(names);
    for (final book in books) {
      final cells = _cells(
        book,
        authors: authors[book.id] ?? const [],
        genres: genres[book.id] ?? const [],
        series: series[book.seriesId],
        formats: formats[book.id] ?? const [],
        copies: copies[book.id] ?? 0,
      );
      row([for (final name in names) cells[name] ?? '']);
    }
    return utf8.encode(out.toString());
  }

  static Map<String, String> _cells(
    Book book, {
    required List<String> authors,
    required List<String> genres,
    required String? series,
    required List<String> formats,
    required int copies,
  }) {
    // Only text someone typed or imported can look like a formula.
    String text(String? value) => csvGuard(value ?? '');
    final index = book.seriesIndex;
    return {
      'title': text(book.title),
      'subtitle': text(book.subtitle),
      'authors': text(joinList(authors, ', ')),
      'published_year': '${book.publishedYear ?? ''}',
      'publisher': text(book.publisher),
      'isbn': text(book.isbn),
      'page_count': '${book.pageCount ?? ''}',
      'language': book.language ?? '',
      'series': text(series),
      'series_index': series == null || index == null
          ? ''
          : (index == index.roundToDouble() ? '${index.round()}' : '$index'),
      'tags': text(joinList(genres, '; ')),
      'description': text(book.description),
      'status': book.status,
      'rating': '${book.rating ?? ''}',
      'date_read': _date(book.finishedAt),
      'read_count': book.readCount == 0 ? '' : '${book.readCount}',
      _personalColumn: text(book.readerNotes),
      'date_started': _date(book.startedAt),
      'formats': formats.join('; '),
      'file_count': '${formats.length}',
      'physical_copies': '$copies',
      'has_cover': book.coverPath == null ? 'no' : 'yes',
      'created_at': book.createdAt.toUtc().toIso8601String(),
    };
  }

  /// One cell for a list. [usual] is what the console writes between entries;
  /// a name holding a separator of its own switches to semicolons, which the
  /// importer then takes as the only one.
  static String joinList(List<String> items, String usual) {
    final separator = RegExp(r'[;,]|\s+&\s+');
    if (!items.any(separator.hasMatch)) return items.join(usual);
    final clean = [for (final i in items) i.replaceAll(';', ',')];
    return clean.length == 1 ? '${clean.single};' : clean.join('; ');
  }

  static String _date(DateTime? d) {
    if (d == null) return '';
    String two(int n) => '$n'.padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  static String _quoted(String value) =>
      value.contains(RegExp('[",\r\n]'))
          ? '"${value.replaceAll('"', '""')}"'
          : value;
}
