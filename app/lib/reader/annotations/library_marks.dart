import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/database.dart';
import '../../data/library_repository.dart';
import '../../data/title_match.dart';
import 'highlight_palette.dart';

/// What the all-highlights page lists. Pen marks have no words to list or
/// search, so they are not among them.
enum MarkKind { highlight, note, bookmark, privateNote }

/// One highlight, note, bookmark or private book note, with its book.
class LibraryMark {
  LibraryMark({
    required this.kind,
    required this.bookId,
    required this.title,
    required this.authors,
    required this.date,
    this.annotation,
    this.quote,
    this.note,
  });

  final MarkKind kind;
  final String bookId;
  final String title;
  final List<String> authors;

  /// When it was made; for a private note, when it was last written.
  final DateTime date;

  /// Null for a private note, which belongs to the book and not to a place.
  final Annotation? annotation;
  final String? quote;
  final String? note;

  String get id => annotation?.id ?? 'note:$bookId';

  /// The highlighter colour, or null for a mark that has none.
  HighlightColor? get colour {
    if (kind == MarkKind.highlight) {
      return HighlightColor.fromArgb(annotation?.color);
    }
    final argb = annotation?.color;
    return argb == null ? null : HighlightColor.fromArgb(argb);
  }

  /// What a search looks in, folded once on the first search.
  late final String haystack = foldAccents(
      [quote, note, title, ...authors].nonNulls.join('\n'));

  /// The book's title folded, for ordering by book.
  late final String titleKey = foldAccents(title);
}

/// The marks to show, in order. Every word of [query] has to appear, with
/// accents ignored. Choosing colours leaves only marks of those colours.
List<LibraryMark> filterMarks(
  List<LibraryMark> marks, {
  required Set<MarkKind> kinds,
  Set<HighlightColor> colours = const {},
  String query = '',
  bool byBook = false,
}) {
  final words = [
    for (final w in foldAccents(query).split(RegExp(r'\s+')))
      if (w.isNotEmpty) w,
  ];
  final shown = [
    for (final m in marks)
      if (kinds.contains(m.kind) &&
          (colours.isEmpty || colours.contains(m.colour)) &&
          words.every((w) => m.haystack.contains(w)))
        m,
  ];
  int newest(LibraryMark a, LibraryMark b) => b.date.compareTo(a.date);
  if (!byBook) return shown..sort(newest);
  int number(int? a, int? b) => (a ?? -1).compareTo(b ?? -1);
  return shown
    ..sort((a, b) {
      var c = a.titleKey.compareTo(b.titleKey);
      if (c == 0) c = a.bookId.compareTo(b.bookId);
      // In reading order; the note about the whole book comes first.
      if (c == 0) c = number(a.annotation?.page, b.annotation?.page);
      if (c == 0) c = number(a.annotation?.chapter, b.annotation?.chapter);
      return c != 0 ? c : newest(b, a);
    });
}

typedef _BookRow = ({String id, String title, String? notes, DateTime date});

/// Every mark in the library, live. Books in the trash are left out.
///
/// The books are read apart from the annotations and compared before use: a
/// page turn writes to `books`, and must not rebuild thousands of marks.
Stream<List<LibraryMark>> watchLibraryMarks(LibraryRepository repository) {
  final db = repository.db;
  final books = db
      .customSelect(
        'SELECT id, title, reader_notes, reader_notes_updated_at, created_at '
        'FROM books WHERE deleted_at IS NULL',
        readsFrom: {db.books},
      )
      .watch()
      .map((rows) => <_BookRow>[
            for (final r in rows)
              (
                id: r.read<String>('id'),
                title: r.read<String>('title'),
                notes: r.read<String?>('reader_notes'),
                date: r.read<DateTime?>('reader_notes_updated_at') ??
                    r.read<DateTime>('created_at'),
              ),
          ])
      .distinct(listEquals);
  final annotations = (db.select(db.annotations)
        ..where((a) => a.kind.isNotValue(AnnotationKind.ink.name)))
      .watch();
  final authors = repository.queries.watchAuthorsByBook();

  List<_BookRow>? lastBooks;
  List<Annotation>? lastAnnotations;
  Map<String, List<String>>? lastAuthors;
  final subscriptions = <StreamSubscription<Object?>>[];
  late final StreamController<List<LibraryMark>> controller;

  void emit() {
    final rows = lastBooks, marks = lastAnnotations, names = lastAuthors;
    if (rows == null || marks == null || names == null) return;
    final byId = {for (final b in rows) b.id: b};
    controller.add([
      for (final a in marks)
        if (byId[a.bookId] case final book?)
          LibraryMark(
            kind: switch (AnnotationKind.parse(a.kind)) {
              AnnotationKind.bookmark => MarkKind.bookmark,
              AnnotationKind.note => MarkKind.note,
              _ => MarkKind.highlight,
            },
            bookId: a.bookId,
            title: book.title,
            authors: names[a.bookId] ?? const [],
            date: a.createdAt,
            annotation: a,
            quote: a.quotedText,
            note: a.note,
          ),
      for (final b in rows)
        if (b.notes?.trim().isNotEmpty ?? false)
          LibraryMark(
            kind: MarkKind.privateNote,
            bookId: b.id,
            title: b.title,
            authors: names[b.id] ?? const [],
            date: b.date,
            note: b.notes!.trim(),
          ),
    ]);
  }

  controller = StreamController<List<LibraryMark>>(
    onListen: () {
      subscriptions.addAll([
        books.listen((v) {
          lastBooks = v;
          emit();
        }, onError: controller.addError),
        annotations.listen((v) {
          lastAnnotations = v;
          emit();
        }, onError: controller.addError),
        authors.listen((v) {
          lastAuthors = v;
          emit();
        }, onError: controller.addError),
      ]);
    },
    onCancel: () async {
      for (final s in subscriptions) {
        await s.cancel();
      }
    },
  );
  return controller.stream;
}
