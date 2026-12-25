import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/import/csv_export.dart';
import 'package:vellum/import/csv_import.dart';
import 'package:vellum/import/folder_import_service.dart';

void main() {
  late Directory dir;
  final opened = <LibraryRepository>[];

  Future<LibraryRepository> library() async {
    final repo = await LibraryRepository.forTesting(
      VellumDatabase(NativeDatabase.memory()),
      Directory('${dir.path}/${opened.length}')..createSync(),
    );
    opened.add(repo);
    return repo;
  }

  setUp(() => dir = Directory.systemTemp.createTempSync('vellum_csv_export'));
  tearDown(() async {
    for (final repo in opened) {
      await repo.db.close();
    }
    opened.clear();
    dir.deleteSync(recursive: true);
  });

  Future<String> add(
    LibraryRepository repo,
    String title, {
    List<String> authors = const [],
    BooksCompanion? fields,
    List<String> genres = const [],
    String? series,
    double? index,
  }) async {
    final id =
        await repo.createCustomBook(title: title, authors: authors);
    if (fields != null) {
      await (repo.db.update(repo.db.books)..where((b) => b.id.equals(id)))
          .write(fields);
    }
    if (genres.isNotEmpty) await repo.setGenres(id, genres);
    if (series != null) {
      await repo.seriesService.setSeries(id, series, index);
    }
    return id;
  }

  /// Everything the importer reads, per title.
  Future<Map<String, Object>> snapshot(LibraryRepository repo) async {
    final books = await repo.db.select(repo.db.books).get();
    return {
      for (final b in books)
        b.title: [
          b.subtitle,
          (await repo.detailsFor(b.id)).authors,
          (await repo.detailsFor(b.id)).genres,
          await repo.seriesService.nameOf(b.id),
          b.seriesIndex,
          b.publishedYear,
          b.publisher,
          b.isbn,
          b.pageCount,
          b.language,
          b.description,
          b.status,
          b.rating,
          b.finishedAt,
          b.readCount,
          b.readerNotes,
        ],
    };
  }

  Future<LibraryRepository> reimport(List<int> bytes) async {
    final file = File('${dir.path}/export.csv')..writeAsBytesSync(bytes);
    final target = await library();
    final service = FolderImportService(target);
    final plan = await service.scanEntries(await CsvImport.readFile(file));
    await service.import(plan);
    return target;
  }

  test('export then import gives the same books back', () async {
    final source = await library();
    await add(
      source,
      'Amintiri din copilărie, "ediția" a doua',
      authors: ['Ion Creangă', 'Mihai Eminescu'],
      genres: ['Proză', 'Clasici'],
      series: 'Școala, partea întâi',
      index: 1.5,
      fields: BooksCompanion(
        subtitle: const Value('Țară, oameni; și "vorbe"'),
        publisher: const Value('Editura Ștefan & Fiii'),
        publishedYear: const Value(1892),
        pageCount: const Value(204),
        language: const Value('ro'),
        isbn: const Value('9789731234567'),
        description: const Value('Rândul unu.\nRândul doi, cu virgulă.\r\n"Trei"'),
        status: const Value('finished'),
        rating: const Value(4),
        finishedAt: Value(DateTime(2024, 3, 9)),
        readCount: const Value(2),
        readerNotes: const Value('-Ce carte.\n=1+1'),
      ),
    );
    await add(source, '=SUM(A1:A9)',
        authors: ['@handle'], genres: ['+Plus']);
    await add(source, "'= already quoted", authors: ['Le Guin, Ursula K.']);
    await add(source, 'One name with an ampersand',
        authors: ['Simon & Sons'], fields: const BooksCompanion(
          status: Value('wishlist'),
        ));
    await add(source, 'Two, one with a comma',
        authors: ['King, Jr.', 'Ana Blandiana']);
    await add(source, 'Bare');

    final target = await reimport(
        await CsvExport.build(source, includePrivateNotes: true));

    expect(await snapshot(target), await snapshot(source));
  });

  test('a half-star rating from elsewhere survives as the rounded one',
      () async {
    final target = await reimport(
        utf8.encode('title,my rating\nHalf,4.5\nOther,2.5\n'));
    final again = await reimport(await CsvExport.build(target));

    final ratings = {
      for (final b in await again.db.select(again.db.books).get())
        b.title: b.rating,
    };
    expect(ratings, {'Half': 5, 'Other': 3});
  });

  test('starts with a byte-order mark and guards formulas', () async {
    final source = await library();
    await add(source, '=HYPERLINK("x")');
    final bytes = await CsvExport.build(source);

    expect(bytes.take(3), [0xEF, 0xBB, 0xBF]);
    final rows = parseCsv(utf8.decode(bytes));
    expect(rows[1].first, "'=HYPERLINK(\"x\")");
  });

  test('uses the console export\'s column names', () async {
    final js = File('../server/web/console/export.js').readAsStringSync();
    final line = RegExp(r'const cols = \[(.*)\];').firstMatch(js)!.group(1)!;
    final console = [
      for (final m in RegExp("'([a-z_]+)'").allMatches(line)) m.group(1)!,
    ];
    expect(CsvExport.columns(privateNotes: false), containsAll(console));
  });

  test('leaves out the trash and private notes unless asked', () async {
    final source = await library();
    await add(source, 'Kept',
        fields: const BooksCompanion(readerNotes: Value('secret')));
    final gone = await add(source, 'Gone');
    await source.trashBook(gone);

    final plain = utf8.decode(await CsvExport.build(source));
    expect(plain, contains('Kept'));
    expect(plain, isNot(contains('Gone')));
    expect(plain, isNot(contains('secret')));
    expect(plain, isNot(contains('private notes')));

    final all = utf8.decode(await CsvExport.build(source,
        includeTrash: true, includePrivateNotes: true));
    expect(all, contains('Gone'));
    expect(all, contains('secret'));
  });

  test('exports only the books asked for', () async {
    final source = await library();
    final a = await add(source, 'Alpha');
    await add(source, 'Beta');

    final rows = parseCsv(utf8.decode(await CsvExport.build(source, ids: {a})));
    expect(rows.skip(1).map((r) => r.first), ['Alpha']);
  });
}
