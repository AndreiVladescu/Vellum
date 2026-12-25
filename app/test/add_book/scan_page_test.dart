// The scanning flow (plan 5 #16), driven by an injected barcode stream instead
// of a camera: what happens on a good ISBN, a non-book barcode, a repeat, a
// duplicate of a book already owned, an undo, and a lookup that finds nothing.
//
// The metadata lookup is a MockClient, so no test here touches the network.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vellum/add_book/add_book_page.dart';
import 'package:vellum/add_book/cover/cover_text.dart';
import 'package:vellum/add_book/cover/scan_cover.dart';
import 'package:vellum/add_book/scan_page.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/data/metadata.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';

/// An Open Library search response for one work, keyed by the ISBN queried.
/// [known] maps `isbn:<n>` queries to a title; anything else answers empty, the
/// "no online match" case.
MockClient _metadataServer(Map<String, String> known) =>
    MockClient((req) async {
      if (req.url.host == 'openlibrary.org' && req.url.path == '/search.json') {
        final q = req.url.queryParameters['q'] ?? '';
        final isbn = q.startsWith('isbn:') ? q.substring(5) : '';
        final title = known[isbn];
        return http.Response(
          jsonEncode({
            'docs': [
              if (title != null)
                {
                  'key': '/works/OL1W',
                  'title': title,
                  'author_name': ['Frank Herbert'],
                  'first_publish_year': 1965,
                  'isbn': [isbn],
                },
            ],
          }),
          200,
        );
      }
      // Google Books fallback, and the work-description fetch: both empty.
      return http.Response('{}', 200);
    });

/// A cover as if it had just been photographed and read.
class _Cover extends CoverScanner {
  const _Cover(this.text);

  final CoverText? text;

  @override
  Future<bool> available() async => true;

  @override
  Future<CoverText?> scan(BuildContext context, {VoidCallback? onReading}) async {
    onReading?.call();
    return text;
  }
}

class _NoCovers extends CoverScanner {
  const _NoCovers();

  @override
  Future<bool> available() async => false;
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('vellum_scan_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  /// Pumps enough interleaved real-async/fake-async rounds for the lookup and
  /// the database writes to land (see folder_import_page_test.dart).
  Future<void> settle(WidgetTester tester, {int rounds = 25}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// Builds the page over a repository whose metadata service is mocked.
  Future<({Widget app, LibraryRepository repo, StreamController<String> codes})>
      build(
    WidgetTester tester, {
    Map<String, String> known = const {'9780441013593': 'Dune'},
    bool initialWishlist = false,
    CoverScanner covers = const _NoCovers(),
    http.Client? client,
  }) async {
    late LibraryRepository repo;
    late StreamController<String> codes;
    late Widget app;
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
        VellumDatabase(NativeDatabase.memory()),
        dir,
        metadata: MetadataService(client: client ?? _metadataServer(known)),
      );
      codes = StreamController<String>();
      app = MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: ScanPage(
          repository: repo,
          barcodes: codes.stream,
          cameraAvailable: false,
          initialWishlist: initialWishlist,
          covers: covers,
        ),
      );
    });
    addTearDown(codes.close);
    return (app: app, repo: repo, codes: codes);
  }

  testWidgets('the viewfinder gets the middle of the screen', (tester) async {
    // "The scan block is up at the top": the camera used to take the top
    // three-fifths of the screen, and the scanner centres its box inside its
    // own preview — so the box sat a third of the way down, nowhere near where
    // the phone is pointed. The camera fills the screen now, with the controls
    // over the bottom of it.
    final t = await build(tester);
    await tester.pumpWidget(t.app);
    await settle(tester);

    final screen = tester.getRect(find.byType(Scaffold));
    final panel = tester.getRect(find.byType(SegmentedButton<bool>));
    expect(panel.top, greaterThan(screen.center.dy),
        reason: 'the controls stay below the middle, so the box is clear of '
            'them');

    // Nothing but the viewfinder behind the panel: no strip of chrome pushing
    // the preview (and its box) upwards, and nothing cutting it short.
    final body = tester.getRect(find.byKey(const Key('scanBody')));
    expect(body.bottom, screen.bottom);
    expect(body.height, greaterThan(screen.height * 0.85),
        reason: 'the preview is the screen, not a slice of it');
  });

  testWidgets('the Add button stays reachable with the keyboard up',
      (tester) async {
    // Reported: tapping the ISBN field raised the screen, and Add could not be
    // pressed until you dismissed the keyboard with the system back button.
    final t = await build(tester);
    await tester.pumpWidget(MediaQuery(
      // What a phone reports with a keyboard on screen.
      data: const MediaQueryData(
        size: Size(400, 800),
        viewInsets: EdgeInsets.only(bottom: 320),
      ),
      child: t.app,
    ));
    await settle(tester);

    final add = tester.getRect(find.widgetWithText(FilledButton, 'Add'));
    expect(add.bottom, lessThanOrEqualTo(800 - 320),
        reason: 'the panel rides above the keyboard, not under it');
    expect(add.top, greaterThanOrEqualTo(0.0));

    // And it is the button that gets the tap, not something over it.
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await settle(tester);
  });

  testWidgets('a long list of scans cannot push the viewfinder away',
      (tester) async {
    final t = await build(tester, known: {
      for (var i = 0; i < 12; i++)
        '978044101359${i % 10}': 'Book $i',
    });
    await tester.pumpWidget(t.app);
    await settle(tester);
    for (var i = 0; i < 12; i++) {
      t.codes.add('978044101359${i % 10}');
      await settle(tester);
    }

    final screen = tester.getRect(find.byType(Scaffold));
    final panel = tester.getRect(find.byType(SegmentedButton<bool>));
    expect(panel.top, greaterThan(screen.height * 0.5),
        reason: 'the panel is capped and its list scrolls inside it');
  });

  testWidgets('a scanned ISBN adds a book and lists it', (tester) async {
    final t = await build(tester);
    await tester.pumpWidget(t.app);
    await settle(tester);

    t.codes.add('9780441013593');
    await settle(tester);

    expect(find.text('Dune'), findsOneWidget);
    expect(find.text('1 added'), findsOneWidget);
    final books = await t.repo.db.select(t.repo.db.books).get();
    expect(books.single.title, 'Dune');
    expect(books.single.isbn, '9780441013593');
  });

  testWidgets('a non-book barcode is rejected without a lookup', (tester) async {
    final t = await build(tester);
    await tester.pumpWidget(t.app);
    await settle(tester);

    t.codes.add('4006381333931'); // valid EAN-13, not Bookland
    await settle(tester);

    expect(find.textContaining('isn’t a book'), findsOneWidget);
    expect(await t.repo.db.select(t.repo.db.books).get(), isEmpty);
    expect(find.text('1 added'), findsNothing);
  });

  testWidgets('the same barcode in the frame twice adds one book',
      (tester) async {
    // The camera re-reads a held-still book many times a second; without this
    // guard a shelf of 40 books would become hundreds of rows.
    final t = await build(tester);
    await tester.pumpWidget(t.app);
    await settle(tester);

    t.codes.add('9780441013593');
    await settle(tester);
    t.codes.add('9780441013593');
    await settle(tester);

    expect(await t.repo.db.select(t.repo.db.books).get(), hasLength(1));
    expect(find.text('1 added'), findsOneWidget);
  });

  testWidgets('a book already in the library is added but flagged',
      (tester) async {
    final t = await build(tester);
    await tester.runAsync(() async {
      final db = t.repo.db;
      await db.into(db.books).insert(BooksCompanion.insert(
            id: 'existing',
            title: 'Dune',
            isbn: const Value('9780441013593'),
          ));
    });
    await tester.pumpWidget(t.app);
    await settle(tester);

    t.codes.add('9780441013593');
    await settle(tester);

    expect(find.textContaining('Possible duplicate'), findsOneWidget);
    expect(await t.repo.db.select(t.repo.db.books).get(), hasLength(2),
        reason: 'owning two copies is legitimate — flag, never block');
  });

  testWidgets('undo removes the book it added', (tester) async {
    final t = await build(tester);
    await tester.pumpWidget(t.app);
    await settle(tester);
    t.codes.add('9780441013593');
    await settle(tester);
    expect(await t.repo.db.select(t.repo.db.books).get(), hasLength(1));

    await tester.tap(find.text('Undo'));
    await settle(tester);

    expect(await t.repo.db.select(t.repo.db.books).get(), isEmpty);
    expect(find.text('Dune'), findsNothing);
  });

  testWidgets('an ISBN with no online match says so instead of adding nothing '
      'silently', (tester) async {
    final t = await build(tester, known: const {});
    await tester.pumpWidget(t.app);
    await settle(tester);

    t.codes.add('9780441013593');
    await settle(tester);

    expect(find.textContaining('No online match'), findsOneWidget);
    expect(find.textContaining('978-0-4410-1359-3'), findsOneWidget,
        reason: 'the ISBN is shown so it can be typed into the manual form');
    expect(await t.repo.db.select(t.repo.db.books).get(), isEmpty);
  });

  testWidgets('the manual field drives the same path as the camera',
      (tester) async {
    // The permission-denied / desktop fallback: no camera, typed ISBN-10.
    final t = await build(tester);
    await tester.pumpWidget(t.app);
    await settle(tester);

    await tester.enterText(find.byType(TextField), '0-441-01359-7');
    await tester.tap(find.text('Add'));
    await settle(tester);

    expect(find.text('Dune'), findsOneWidget);
    expect(await t.repo.db.select(t.repo.db.books).get(), hasLength(1));
  });

  testWidgets('a typed non-ISBN is refused with a message', (tester) async {
    final t = await build(tester);
    await tester.pumpWidget(t.app);
    await settle(tester);

    await tester.enterText(find.byType(TextField), 'not an isbn');
    await tester.tap(find.text('Add'));
    await settle(tester, rounds: 3);

    expect(find.textContaining('doesn’t look like an ISBN'), findsOneWidget);
    expect(await t.repo.db.select(t.repo.db.books).get(), isEmpty);
  });

  testWidgets('in wishlist mode a scan is wanted, not owned', (tester) async {
    // The bookshop case (plan 5 #21a): you scan what you're holding to remember
    // it, and it must not turn up on the shelf as though you'd bought it.
    final t = await build(tester, initialWishlist: true);
    await tester.pumpWidget(t.app);
    await settle(tester);

    t.codes.add('9780441013593');
    await settle(tester);

    expect(find.text('Dune'), findsOneWidget);
    await tester.runAsync(() async {
      final wanted = await t.repo.wishlist.watchWishlist().first;
      expect([for (final b in wanted) b.title], ['Dune']);
      expect(await t.repo.watchAllBooks().first, isEmpty,
          reason: 'and it is not in the library');
    });
  });

  testWidgets('the toggle switches where the next scan goes', (tester) async {
    final t = await build(tester, known: const {
      '9780441013593': 'Dune',
      '9780575081581': 'Neuromancer',
    });
    await tester.pumpWidget(t.app);
    await settle(tester);

    t.codes.add('9780441013593');
    await settle(tester);
    await tester.runAsync(() async {
      expect(await t.repo.watchAllBooks().first, hasLength(1));
    });

    await tester.tap(find.text('I want it'));
    await settle(tester);
    t.codes.add('9780575081581');
    await settle(tester);

    await tester.runAsync(() async {
      expect(await t.repo.wishlist.watchWishlist().first, hasLength(1),
          reason: 'the second scan followed the toggle');
    });
  });

  group('a book no catalogue knows', () {
    const unknown = '9780441013593';

    testWidgets('is added by hand, and keeps its number', (tester) async {
      final t = await build(tester, known: const {});
      await tester.pumpWidget(t.app);
      await settle(tester);
      t.codes.add(unknown);
      await settle(tester);

      expect(find.text('Read the cover'), findsNothing,
          reason: 'this device cannot');
      await tester.tap(find.text('Add by hand'));
      await settle(tester);
      expect(find.textContaining('978-0-4410-1359-3'), findsWidgets);
      await tester.enterText(find.byType(TextField).first, 'O carte rară');
      await tester.tap(find.text('Create book'));
      await settle(tester);

      expect(find.byType(AddBookPage), findsNothing);
      expect(find.text('O carte rară'), findsOneWidget);
      expect(find.text('Add by hand'), findsNothing, reason: 'it is settled');
      final book = await t.repo.db.select(t.repo.db.books).getSingle();
      expect(book.isbn, unknown);
    });

    testWidgets('goes to the wishlist when that is where scans go',
        (tester) async {
      final t = await build(tester, known: const {}, initialWishlist: true);
      await tester.pumpWidget(t.app);
      await settle(tester);
      t.codes.add(unknown);
      await settle(tester);
      await tester.tap(find.text('Add by hand'));
      await settle(tester);
      await tester.enterText(find.byType(TextField).first, 'O carte rară');
      await tester.tap(find.text('Create book'));
      await settle(tester);

      await tester.runAsync(() async {
        final wanted = await t.repo.wishlist.watchWishlist().first;
        expect(wanted.single.isbn, unknown);
      });
    });

    testWidgets('a price barcode beside it does not take the offer away',
        (tester) async {
      final t = await build(tester, known: const {});
      await tester.pumpWidget(t.app);
      await settle(tester);
      t.codes.add(unknown);
      await settle(tester);
      t.codes.add('4006381333931');
      await settle(tester);

      expect(find.text('Add by hand'), findsOneWidget);
    });

    testWidgets('scanning it again later offers the same again',
        (tester) async {
      final t = await build(tester, known: const {'9780575081581': 'Other'});
      await tester.pumpWidget(t.app);
      await settle(tester);
      t.codes.add(unknown);
      await settle(tester);
      t.codes.add('9780575081581');
      await settle(tester);
      expect(find.text('Add by hand'), findsNothing);

      t.codes.add(unknown);
      await settle(tester);
      expect(find.text('Add by hand'), findsOneWidget);
    });
  });

  testWidgets('offline is said, and the same book can be scanned again',
      (tester) async {
    var online = false;
    final server = _metadataServer(const {'9780441013593': 'Dune'});
    final t = await build(
      tester,
      client: MockClient((req) async {
        if (!online) throw const SocketException('offline');
        return http.Response.fromStream(await server.send(
            http.Request('GET', req.url)));
      }),
    );
    await tester.pumpWidget(t.app);
    await settle(tester);
    t.codes.add('9780441013593');
    await settle(tester);
    expect(find.textContaining('Couldn’t reach'), findsOneWidget);
    expect(find.text('Add by hand'), findsNothing);

    online = true;
    t.codes.add('9780441013593');
    await settle(tester);
    expect(find.text('Dune'), findsOneWidget);
  });

  testWidgets('a book whose record lacks the number is marked', (tester) async {
    final t = await build(
      tester,
      client: MockClient((req) async => req.url.path == '/search.json'
          ? http.Response(
              jsonEncode({
                'docs': [
                  {'key': '/works/OL1W', 'title': 'Dune'},
                ],
              }),
              200)
          : http.Response('{}', 200)),
    );
    await tester.pumpWidget(t.app);
    await settle(tester);
    t.codes.add('9780441013593');
    await settle(tester);

    expect(find.textContaining('without its ISBN'), findsOneWidget);
  });

  group('reading a cover', () {
    /// Knows one book by its words, and one by its number.
    MockClient byWords() => MockClient((req) async {
          final q = req.url.queryParameters['q'] ?? '';
          final hit = req.url.path == '/search.json' &&
              q.toLowerCase().contains('dune');
          final exact = q == 'isbn:9780441013593';
          return http.Response(
              jsonEncode({
                'docs': [
                  if (hit || exact)
                    {
                      'key': '/works/OL1W',
                      'title': 'Dune',
                      'author_name': ['Frank Herbert'],
                      'isbn': ['9780441013593'],
                    },
                ],
              }),
              200);
        });

    testWidgets('fills the form and searches; a tap adds the book',
        (tester) async {
      final t = await build(
        tester,
        client: byWords(),
        covers: const _Cover(CoverText(
            title: 'Dune', author: 'Frank Herbert', lines: ['DUNE'])),
      );
      await tester.pumpWidget(t.app);
      await settle(tester);
      await tester.tap(find.byTooltip('Read the cover'));
      await settle(tester, rounds: 90);

      expect(find.textContaining('Read from the cover'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Frank Herbert'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, 'Dune'));
      await settle(tester, rounds: 40);

      expect(find.byType(AddBookPage), findsNothing);
      expect(find.text('1 added'), findsOneWidget);
    });

    testWidgets('a number printed on it is looked up like a scan',
        (tester) async {
      final t = await build(
        tester,
        client: byWords(),
        covers: const _Cover(
            CoverText(title: 'x', author: '', isbn13: '9780441013593')),
      );
      await tester.pumpWidget(t.app);
      await settle(tester);
      await tester.tap(find.byTooltip('Read the cover'));
      await settle(tester);

      expect(find.byType(AddBookPage), findsNothing);
      expect(find.text('Dune'), findsOneWidget);
    });

    testWidgets('says so when there was nothing to read', (tester) async {
      final t = await build(tester,
          covers: const _Cover(CoverText(title: '', author: '')));
      await tester.pumpWidget(t.app);
      await settle(tester);
      await tester.tap(find.byTooltip('Read the cover'));
      await settle(tester);

      expect(find.textContaining('No text found'), findsOneWidget);
    });
  });
}
