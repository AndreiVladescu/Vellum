// The book's own page: the jacket on its board, the sections below it in one,
// two or four columns, and every action on the bar or under More.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/audio/player_page.dart';
import 'package:vellum/book_detail/annotations_section.dart';
import 'package:vellum/book_detail/book_detail_page.dart';
import 'package:vellum/book_detail/book_heading.dart';
import 'package:vellum/book_detail/book_jacket.dart';
import 'package:vellum/book_detail/formats_section.dart';
import 'package:vellum/book_detail/read_button.dart';
import 'package:vellum/book_detail/reader_notes_section.dart';
import 'package:vellum/book_detail/reading_stats_section.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/data/smart_rules.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/reader/annotations/annotation_locator.dart';
import 'package:vellum/server/connection_store.dart';
import 'package:vellum/server/server_client.dart';
import 'package:vellum/settings/app_look.dart';
import 'package:vellum/settings/app_settings.dart';
import 'package:vellum/settings/appearance.dart';
import 'package:vellum/widgets/page_bar.dart';

const _secureStorageChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

const _longTitle = 'The Strange and Surprising Adventures of a Librarian of '
    'Constantinople, Who Lived Eight and Twenty Years Alone';

void main() {
  late Directory dir;
  late LibraryRepository repo;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_book_page');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, (call) async => null);
  });

  tearDown(() {
    dir.deleteSync(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, null);
  });

  /// Lets drift answer on the real clock, then draws what came back.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 60));
    }
    // Whatever was opening or closing has finished by now.
    await tester.pump(const Duration(seconds: 1));
  }

  /// Opens the page over a stand-in for whatever was underneath.
  ///
  /// [full] is a book with something in every section; without it there is a
  /// title and nothing else.
  Future<void> open(
    WidgetTester tester, {
    required Size size,
    double scale = 1,
    Locale locale = const Locale('en'),
    String title = 'Piranesi',
    bool full = true,
    List<String> formats = const ['pdf', 'epub'],
    bool fromShelf = true,
    bool canRevert = false,
    bool connected = false,
    int shelves = 0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Book book;
    late AppSettingsStore settings;
    late ServerConnection connection;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      final db = repo.db;
      await db.into(db.books).insert(BooksCompanion.insert(
            id: 'b',
            title: title,
            needsPush: const Value(false),
            readerNotesNeedsPush: const Value(false),
            sourceMetadata: Value(canRevert ? '{"title":"Old"}' : null),
            subtitle: Value(full ? 'A novel of the House and its tides' : null),
            description: Value(full ? 'The House is vast. ' * 60 : null),
            publisher: Value(full ? 'Bloomsbury Publishing of London' : null),
            publishedYear: Value(full ? 2020 : null),
            pageCount: Value(full ? 272 : null),
            isbn: Value(full ? '9781635575637' : null),
            addedBy: Value(full ? 'Alexandrina Constantinescu' : null),
            readingProgress: Value(full ? 0.42 : null),
            lastReadPage: Value(full ? 114 : null),
            status: Value(full ? 'reading' : 'unread'),
          ));
      if (full) {
        for (final format in formats) {
          await db.into(db.bookFiles).insert(BookFilesCompanion.insert(
                id: format,
                bookId: 'b',
                format: format,
                path: 'x.$format',
                sizeBytes: 123456,
                sha256: format,
              ));
        }
        await db.into(db.readingSessions).insert(
              ReadingSessionsCompanion.insert(
                id: 's',
                bookId: 'b',
                startedAt: DateTime(2026, 7, 1, 9),
                endedAt: DateTime(2026, 7, 1, 9, 50),
              ),
            );
        for (var page = 1; page <= 5; page++) {
          await repo.annotations.add(
            bookId: 'b',
            kind: AnnotationKind.highlight,
            page: page,
            locator: PdfTextLocator(page: page, start: 0, end: 5),
            quotedText: 'The beauty of the House is immeasurable, $page',
          );
        }
        await repo.addPhysicalCopy('b', location: 'Living room');
        await repo.addGenre('b', 'Fantasy');
        await repo.setAuthors('b', ['Susanna Clarke', 'A. N. Other']);
      }
      if (shelves > 0) {
        await repo.createShelf('Fills itself',
            rules: const SmartRules(limit: 5));
      }
      for (var i = 1; i <= shelves; i++) {
        await repo.createShelf('Shelf $i');
      }
      book = (await repo.watchBook('b').first)!;
      SharedPreferences.setMockInitialValues({
        if (connected) ...{
          'server.url': 'http://server.test',
          'server.token': 'tok',
          'server.email': 'reader@example.com',
        },
      });
      settings = await AppSettingsStore.load();
      connection = await ServerConnection.load();
      if (connected) {
        connection.applyCapabilities(Capabilities(
          serverVersion: '0.1.0',
          syncProtocol: 1,
          features: const ['borrow_requests', 'send_to_device'],
        ));
      }
    });
    final themes = vellumThemes(
      seed: SeedPreset.fallback.color,
      look: AppLook.vellum,
      title: TitleFace.serif,
    );
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      theme: themes.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => BookDetailPage(
                  book: book,
                  repository: repo,
                  settings: settings,
                  connection: connection,
                  onGenreTap: fromShelf ? (_) {} : null,
                ),
              ),
            ),
            child: const Text('underneath'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('underneath'));
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(repo.db.close);
  }

  final pageScroll = find
      .descendant(
        of: find.byType(BookDetailPage),
        matching: find.byWidgetPredicate((w) =>
            w is Scrollable && w.axisDirection == AxisDirection.down),
      )
      .first;

  testWidgets('wide: the title beside the jacket, four columns below',
      (tester) async {
    await open(tester, size: const Size(1440, 900));
    final jacket = tester.getRect(find.byType(BookJacket));
    final heading = tester.getRect(find.byType(BookHeading));
    expect(heading.left, greaterThan(jacket.right));
    expect(heading.top, lessThanOrEqualTo(jacket.top),
        reason: 'the text starts at the top; the book stands at the bottom');

    final columns = [
      for (final type in [
        DigitalFormatsSection,
        ReadingStatsSection,
        AnnotationsSection,
        ReaderNotesSection,
      ])
        tester.getRect(find.byType(type)),
    ];
    for (final (i, column) in columns.indexed) {
      expect(column.top, columns.first.top, reason: 'column $i, one row');
      expect(column.top, greaterThan(jacket.bottom), reason: 'under the board');
      if (i > 0) expect(column.left, greaterThan(columns[i - 1].right));
    }
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('between: two columns', (tester) async {
    await open(tester, size: const Size(1000, 800));
    final formats = tester.getRect(find.byType(DigitalFormatsSection));
    final reading = tester.getRect(find.byType(ReadingStatsSection));
    final annotations = tester.getRect(find.byType(AnnotationsSection));
    final notes = tester.getRect(find.byType(ReaderNotesSection));
    expect(reading.left, formats.left);
    expect(notes.left, annotations.left);
    expect(annotations.left, greaterThan(formats.right));
    expect(annotations.top, formats.top);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('phone: jacket, title, then the sections, in one column',
      (tester) async {
    await open(tester, size: const Size(420, 900));
    var above = tester.getRect(find.byType(BookJacket));
    for (final type in [
      BookHeading,
      DigitalFormatsSection,
      ReadingStatsSection,
      AnnotationsSection,
      ReaderNotesSection,
    ]) {
      final rect = tester.getRect(find.byType(type));
      expect(rect.left, 20, reason: '$type');
      expect(rect.top, greaterThan(above.top), reason: '$type');
      above = rect;
    }
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('a phone on its side shows the book before any scrolling',
      (tester) async {
    await open(tester, size: const Size(891, 411), full: false);
    expect(tester.getRect(find.byType(BookJacket)).bottom, lessThan(411));
    await close(tester);
  });

  testWidgets('a bare book has no empty reading or annotations column',
      (tester) async {
    for (final size in const [Size(1440, 900), Size(1000, 800)]) {
      await open(tester, size: size, full: false);
      expect(find.byType(ReadingStatsSection), findsNothing);
      expect(find.byType(AnnotationsSection), findsNothing);
      expect(find.byType(ReaderNotesSection), findsOneWidget);
      expect(find.text('No cover'), findsOneWidget);
      expect(find.text('Published'), findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
    }
  });

  // Every size, in each language, at normal and double text: the page is
  // walked end to end, and any overflow fails the test.
  for (final size in const [
    Size(360, 640),
    Size(420, 900),
    Size(640, 360), // a small phone on its side
    Size(891, 411), // a phone on its side, wide enough for the two columns
    Size(1000, 800),
    Size(1440, 900),
    Size(1920, 1080),
  ]) {
    for (final scale in [1.0, 2.0]) {
      for (final locale in const [Locale('en'), Locale('ro')]) {
        final at = '${size.width.toInt()}x${size.height.toInt()}, ${scale}x, '
            '$locale';
        testWidgets('nothing overflows at $at', (tester) async {
          for (final full in [true, false]) {
            await open(
              tester,
              size: size,
              scale: scale,
              locale: locale,
              full: full,
              title: full ? _longTitle : 'Piranesi',
              formats: const ['pdf', 'epub', 'mp3'],
              connected: true,
              canRevert: true,
            );
            expect(tester.takeException(), isNull, reason: 'at the top');
            for (var i = 0; i < 10; i++) {
              await tester.drag(pageScroll, Offset(0, -size.height * 0.6),
                  warnIfMissed: false);
              await tester.pump(const Duration(milliseconds: 50));
              expect(tester.takeException(), isNull, reason: 'step $i');
            }
            // The bar leaves most of the height to the page.
            expect(tester.getSize(find.byType(PageBar)).height,
                lessThan(size.height * 0.3));
            await tester.tap(find.byIcon(Icons.more_horiz));
            await tester.pump(const Duration(milliseconds: 300));
            expect(tester.takeException(), isNull, reason: 'the open menu');
            await close(tester);
          }
        });
      }
    }
  }

  testWidgets('wide: every action is on the bar with its name', (tester) async {
    // Wider than it would take in real life: the test font is.
    await open(tester, size: const Size(2200, 900));
    final bar = find.byType(PageBar);
    for (final name in [
      'Shelf',
      'Resume',
      'Lend or return',
      'Add to shelf',
      'Find my copy',
      'Syncing',
      'Edit details',
      'Move to trash',
    ]) {
      expect(find.descendant(of: bar, matching: find.text(name)),
          findsOneWidget,
          reason: name);
    }
    for (final tooltip in [
      'Back to shelf',
      'Resume reading, 42% (page 114)',
      'Open in another app',
      'Syncing with the server',
    ]) {
      expect(find.byTooltip(tooltip), findsOneWidget, reason: tooltip);
    }
    expect(find.text('More'), findsNothing, reason: 'nothing to put in it');
    await close(tester);
  });

  testWidgets('between: the names give way to icons with tooltips',
      (tester) async {
    await open(tester, size: const Size(900, 800), canRevert: true);
    for (final tooltip in [
      'Lend or return',
      'Add to shelf',
      'Find my copy',
      'Syncing with the server',
      'Edit details',
      'More',
      'Move to trash',
    ]) {
      final button = find.byTooltip(tooltip);
      expect(button.hitTestable(), findsOneWidget, reason: tooltip);
      expect(tester.getSize(button).width, greaterThanOrEqualTo(44),
          reason: tooltip);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(44),
          reason: tooltip);
    }
    await close(tester);
  });

  testWidgets('phone: Read, lend and shelf on the bar, the rest under More',
      (tester) async {
    await open(tester,
        size: const Size(420, 900), connected: true, canRevert: true);
    for (final tooltip in [
      'Back to shelf',
      'Open in another app',
      'Lend or return',
      'Add to shelf',
    ]) {
      expect(find.byTooltip(tooltip).hitTestable(), findsOneWidget,
          reason: tooltip);
    }
    expect(find.byType(ReadButton).hitTestable(), findsOneWidget);
    expect(find.text('Edit details'), findsNothing);

    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    for (final name in [
      'Find my copy',
      'Syncing with the server',
      'Edit details',
      'Ask to borrow',
      'Ask to edit',
      'Send to a device',
      'Revert to library defaults',
      'Move to trash',
    ]) {
      expect(find.text(name).hitTestable(), findsOneWidget, reason: name);
    }
    await tester.tap(find.text('Syncing with the server'));
    await settle(tester);
    final excluded = await tester
        .runAsync(() async => (await repo.watchBook('b').first)!.syncExcluded);
    expect(excluded, isTrue);
    await close(tester);
  });

  testWidgets('phone: trash is under More, asks, and closes the page',
      (tester) async {
    await open(tester, size: const Size(420, 900));
    await tester.tap(find.byTooltip('More'));
    await settle(tester);
    await tester.tap(find.text('Move to trash'));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Move to trash'));
    await settle(tester);
    expect(find.byType(BookDetailPage), findsNothing);
    expect(find.text('underneath'), findsOneWidget);
    expect(find.text('“Piranesi” moved to the trash'), findsOneWidget);
    await close(tester);
  });

  testWidgets('an audiobook alone has Listen and no greyed-out Read',
      (tester) async {
    await open(tester, size: const Size(420, 900), formats: const ['mp3']);
    expect(
        find.descendant(
            of: find.byType(ListenButton), matching: find.byType(FilledButton)),
        findsOneWidget);
    expect(find.text('Resume'), findsNothing);
    expect(find.text('Audiobook'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a book with no file says why Read is off', (tester) async {
    await open(tester, size: const Size(420, 900), full: false);
    expect(find.byTooltip('Read (no digital copy yet)'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.descendant(
                of: find.byType(ReadButton),
                matching: find.byType(FilledButton)))
            .onPressed,
        isNull);
    await close(tester);
  });

  testWidgets('the back button only promises the shelf when that is behind it',
      (tester) async {
    await open(tester, size: const Size(1000, 800), fromShelf: false);
    expect(find.text('Shelf'), findsNothing);
    await tester.tap(find.text('Back'));
    await settle(tester);
    expect(find.byType(BookDetailPage), findsNothing);
    await close(tester);
  });

  testWidgets('unsaved notes survive a change of layout', (tester) async {
    await open(tester, size: const Size(420, 900));
    final field = find.descendant(
        of: find.byType(ReaderNotesSection), matching: find.byType(TextField));
    await tester.ensureVisible(field);
    await tester.enterText(field, 'The tides!');
    await tester.pump();
    for (final size in const [Size(900, 420), Size(1440, 900)]) {
      tester.view.physicalSize = size;
      await settle(tester);
      expect(find.text('The tides!'), findsOneWidget, reason: '$size');
      expect(find.text('Save'), findsOneWidget, reason: '$size');
    }
    await tester.tap(find.text('Save'));
    await settle(tester);
    final saved = await tester
        .runAsync(() async => (await repo.watchBook('b').first)!.readerNotes);
    expect(saved, 'The tides!');
    await close(tester);
  });

  testWidgets('a long description is cut beside the jacket, whole on a phone',
      (tester) async {
    await open(tester, size: const Size(1440, 900));
    await tester.tap(find.text('Show all of it'));
    await settle(tester);
    expect(find.widgetWithText(AlertDialog, 'About'), findsOneWidget);
    await close(tester);

    await open(tester, size: const Size(420, 900));
    expect(find.text('Show all of it'), findsNothing);
    await close(tester);
  });

  testWidgets('three annotations here, the rest behind a button',
      (tester) async {
    await open(tester, size: const Size(1440, 900));
    expect(find.text('5 annotations'), findsOneWidget);
    expect(find.text('Highlight, page 3'), findsOneWidget);
    expect(find.text('Highlight, page 4'), findsNothing);

    await tester.ensureVisible(find.text('Show all 5 annotations'));
    await tester.tap(find.text('Show all 5 annotations'));
    await settle(tester);
    expect(find.text('The beauty of the House is immeasurable, 5'),
        findsOneWidget);
    await close(tester);
  });

  for (final size in const [Size(412, 800), Size(1280, 720), Size(800, 360)]) {
    testWidgets('every shelf and "New shelf" can be reached at $size',
        (tester) async {
      await open(tester, size: size, full: false, shelves: 12);
      await tester.tap(find.byIcon(Icons.bookmark_add_outlined));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('New shelf…').hitTestable(), findsOneWidget);

      // The first in the list, if it were there: it picks its own books.
      expect(find.text('Fills itself'), findsNothing);
      final last = find.text('Shelf 12');
      await tester.scrollUntilVisible(last, 100,
          scrollable: find.descendant(
              of: find.byType(BottomSheet), matching: find.byType(Scrollable)));
      await settle(tester);
      await tester.tap(last);
      await settle(tester);
      final on = await tester.runAsync(() => repo.watchShelfIdsFor('b').first);
      expect(on, hasLength(1));
      await close(tester);
    });
  }

  for (final fromShelf in [true, false]) {
    testWidgets(
        'a book deleted while its page is open leaves a way back '
        '(from the shelf: $fromShelf)', (tester) async {
      await open(tester, size: const Size(412, 800), fromShelf: fromShelf);
      final book = (await tester.runAsync(() => repo.watchBook('b').first))!;
      // What a sync does with a book deleted on another device.
      await tester.runAsync(
          () => repo.deleteBook(book, recordTombstone: false));
      await settle(tester);
      expect(find.text('This book was removed from your library.'),
          findsOneWidget);
      expect(find.text('Piranesi'), findsNothing);

      await tester.tap(find.text(fromShelf ? 'Shelf' : 'Back'));
      await settle(tester);
      expect(find.byType(BookDetailPage), findsNothing);
      expect(find.text('underneath').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }
}
