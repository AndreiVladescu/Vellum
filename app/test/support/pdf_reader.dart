import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/reader/reader_page.dart';
import 'package:vellum/reader/tts/tts_engine.dart';

import 'small_pdf.dart';

const a4 = Size(595, 842);

/// The real PDF reader over a real, small PDF: pdfium is loaded from the
/// package's own build hook, so pages have sizes, text and pictures.
class PdfReader {
  PdfReader._(this.tester, this.repo, this._dir);

  final WidgetTester tester;
  final LibraryRepository repo;
  final Directory _dir;

  /// Opens a book with one page per entry of [sizes], in a window of [window].
  static Future<PdfReader> open(
    WidgetTester tester, {
    required List<Size> sizes,
    Size window = const Size(1280, 800),
    double pixelRatio = 1,
    int? lastReadPage,
    int? initialPage,
    Map<String, Object> prefs = const {},
    int lines = 1,
    ThemeData? theme,
    Locale? locale,
    TtsEngine? speechEngine,
  }) async {
    tester.view.physicalSize = window * pixelRatio;
    tester.view.devicePixelRatio = pixelRatio;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(prefs);
    final dir = Directory.systemTemp.createTempSync('vellum_pdf_reader');
    late LibraryRepository repo;
    late Book book;
    late BookFile bookFile;
    final file = File('${dir.path}/x.pdf');
    await tester.runAsync(() async {
      await pdfrxInitialize();
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      writeSmallPdf(file, sizes, lines: lines);
      await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
          id: 'b', title: 'Dune', lastReadPage: Value(lastReadPage)));
      await repo.db.into(repo.db.bookFiles).insert(BookFilesCompanion.insert(
          id: 'f',
          bookId: 'b',
          format: 'pdf',
          path: 'x.pdf',
          sizeBytes: 1,
          sha256: 'x'));
      book = (await repo.watchBook('b').first)!;
      bookFile = (await repo.fileById('f'))!;
    });
    await tester.pumpWidget(RepaintBoundary(
      key: const Key('everything'),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        locale: locale,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: ReaderPage(
          book: book,
          file: file,
          bookFile: bookFile,
          repository: repo,
          initialPage: initialPage,
          speechEngine: speechEngine,
        ),
      ),
    ));
    final reader = PdfReader._(tester, repo, dir);
    for (var i = 0; i < 300; i++) {
      await reader.settle(1);
      if (reader.ready) break;
    }
    expect(reader.ready, isTrue, reason: 'the PDF never opened');
    await reader.settle();
    return reader;
  }

  PdfViewerController get controller =>
      tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
  bool get ready =>
      controller.isReady && find.byType(CircularProgressIndicator).evaluate().isEmpty;

  /// Lets animations, pdfium and the database get on: real time for the last
  /// two, test time for the first.
  Future<void> settle([int rounds = 25]) async {
    for (var i = 0; i < rounds; i++) {
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  Future<void> resize(Size window) async {
    tester.view.physicalSize = window * tester.view.devicePixelRatio;
    await settle();
  }

  int get page => controller.pageNumber!;
  Rect rectOf(int page) => controller.layout.pageLayouts[page - 1];

  /// Whether the whole of [page] is on screen.
  bool shows(int page) {
    final view = controller.visibleRect.inflate(1);
    final rect = rectOf(page);
    return view.contains(rect.topLeft) && view.contains(rect.bottomRight);
  }

  /// The pages with their middle on screen.
  List<int> get onScreen => [
        for (var p = 1; p <= controller.pageCount; p++)
          if (controller.visibleRect.contains(rectOf(p).center)) p,
      ];

  /// The place on the book, which is what syncs.
  Future<Book> book() async =>
      (await tester.runAsync(() => repo.watchBook('b').first))!;

  /// Closes the book, as going back from it does.
  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await settle(5);
    addTearDown(() => _dir.deleteSync(recursive: true));
  }

  Future<void> closeDatabase() async {
    await tester.runAsync(() => repo.db.close());
  }
}
