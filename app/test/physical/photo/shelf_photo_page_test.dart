// The two photo pages, with a stand-in for the camera, the recogniser and the
// model: what goes out and when, what is said about it, and that nothing is
// written before somebody taps.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vellum/add_book/cover/cover_reader.dart';
import 'package:vellum/data/database.dart';
import 'package:vellum/data/library_repository.dart';
import 'package:vellum/l10n/delegates.dart';
import 'package:vellum/l10n/gen/app_localizations.dart';
import 'package:vellum/physical/photo/photo_room_page.dart';
import 'package:vellum/physical/photo/seen_shelf.dart';
import 'package:vellum/physical/photo/shelf_model.dart';
import 'package:vellum/physical/photo/shelf_photo_page.dart';
import 'package:vellum/physical/physical_libraries_page.dart';
import 'package:vellum/reader/ai/ai_settings.dart';
import 'package:vellum/settings/app_settings.dart';

SeenBook spine(String text, double x, {double sure = 0.9}) => SeenBook(
      box: PhotoBox(x, 20, x + 30, 280),
      text: text,
      readings: [
        LineReading.of([for (final w in text.split(' ')) (w, sure)])!,
      ],
    );

class _Source extends ShelfPhotoSource {
  _Source(this.path, this.ai, {this.canRead = true, this.answer});

  final String path;
  final AiSettings ai;
  final bool canRead;

  /// What the model's server says; it is an error to ask when null.
  final Future<http.Response> Function(http.Request)? answer;
  final sent = <http.Request>[];
  var readings = 0;

  SeenPhoto photo = SeenPhoto(width: 600, height: 300, by: SeenBy.device, shelves: [
    SeenShelf(box: const PhotoBox(0, 20, 600, 280), books: [
      spine('THE GRAPES OF WRATH STEINBECK', 20),
      spine('LOLITA NABOKOV', 60),
      spine('ELRIC OF MELNIBONE', 100),
      spine('GARDENS OF THE MOON', 140),
      spine('oo ii', 180, sure: 0.3),
    ]),
  ]);

  @override
  bool get hasCamera => false;
  @override
  Future<String?> pick({required bool camera}) async => path;
  @override
  Future<bool> canReadHere() async => canRead;
  @override
  Future<AiSettings> aiSettings() async => ai;
  @override
  Future<SeenPhoto> readHere(String path) async {
    readings++;
    return photo;
  }

  @override
  Future<PhotoToSend> prepare(String path) async =>
      (jpeg: utf8.encode('jpeg'), jpegWidth: 600, width: 600, height: 300);

  @override
  ShelfModel model(AiSettings settings) => ShelfModel(
        baseUrl: settings.baseUrl,
        model: settings.model,
        client: MockClient((r) {
          sent.add(r);
          return answer!(r);
        }),
      );
}

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late AppSettingsStore settings;
  late AiSettings ai;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('vellum_photo_page');
    path = '${dir.path}/shelf.png';
    File(path).writeAsBytesSync(img.encodePng(img.fill(
        img.Image(width: 600, height: 300),
        color: img.ColorRgb8(120, 90, 60))));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<T> db<T>(WidgetTester tester, Future<T> Function() body) async =>
      (await tester.runAsync(body)) as T;

  Future<void> start(WidgetTester tester,
      {String? aiUrl, Size size = const Size(420, 1600)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      repo = await LibraryRepository.forTesting(
          VellumDatabase(NativeDatabase.memory()), dir);
      for (final (id, title, author) in [
        ('grapes', 'The Grapes of Wrath', 'John Steinbeck'),
        ('lolita', 'Lolita', 'Vladimir Nabokov'),
        ('elric', 'Elric', 'Michael Moorcock'),
        ('dune', 'Dune', 'Frank Herbert'),
      ]) {
        await repo.db.into(repo.db.books).insert(BooksCompanion.insert(
            id: id, title: title, pageCount: const Value(400),
            needsPush: const Value(false)));
        await repo.db.into(repo.db.authors).insert(
            AuthorsCompanion.insert(id: 'by-$id', name: author));
        await repo.db.into(repo.db.bookAuthors).insert(
            BookAuthorsCompanion.insert(bookId: id, authorId: 'by-$id'));
      }
      SharedPreferences.setMockInitialValues({
        if (aiUrl != null) ...{
          'reader.ai.url': aiUrl, 'reader.ai.model': 'seer', //
        },
      });
      settings = await AppSettingsStore.load();
      ai = AiSettings.forTesting(await SharedPreferences.getInstance());
    });
  }

  Future<void> show(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: page,
    ));
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.pump();
    await tester.tap(what);
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    await tester.runAsync(() => repo.db.close());
  }

  /// Everything a photo could wrongly change.
  Future<String> state(WidgetTester tester) => db(tester, () async => '${[
        await repo.db.select(repo.db.books).get(),
        await repo.db.select(repo.db.physicalCopies).get(),
        await repo.db.select(repo.db.bookPlacements).get(),
        await repo.db.select(repo.db.physicalShelves).get(),
        await repo.db.select(repo.db.physicalEnvironments).get(),
      ]}');

  testWidgets('from the list of rooms, with no room at all', (tester) async {
    await start(tester);
    // The page asks this machine for its recogniser; the answer is remembered.
    await tester.runAsync(coverReaderAvailable);
    await show(tester,
        PhysicalLibrariesTab(repository: repo, settings: settings));
    await tap(tester, find.text('Photograph a shelf'));
    expect(find.byType(ShelfPhotoPage), findsOneWidget);
    await close(tester);
  });

  testWidgets('read here: found, asked about, unknown; the person settles it',
      (tester) async {
    await start(tester);
    final source = _Source(path, ai);
    await show(tester,
        ShelfPhotoPage(repository: repo, settings: settings, source: source));
    await tap(tester, find.text('Choose a photo'));
    expect(source.readings, 0, reason: 'nothing is read before the button');
    final before = await state(tester);
    await tap(tester, find.text('Read it on this device'));

    expect(find.text('2 of your books recognised.'), findsOneWidget);
    expect(find.textContaining('1 more spine could not be read.'), findsOneWidget);
    expect(find.text('Which book is this? (1)'), findsOneWidget);
    expect(find.text('Not in your library (1)'), findsOneWidget);
    expect(find.textContaining('Not seen'), findsNothing,
        reason: 'nothing is expected where there is no room');

    await tap(tester, find.widgetWithText(OutlinedButton, 'Elric'));
    expect(find.text('3 of your books recognised.'), findsOneWidget);
    expect(find.textContaining('Which book is this?'), findsNothing);
    expect(await state(tester), before);
    await close(tester);
  });

  testWidgets('in a room: not seen is said carefully, and removed by hand only',
      (tester) async {
    await start(tester);
    late String room;
    await tester.runAsync(() async {
      room = await repo.layout.createEnvironment('Study');
      await repo.layout.placeBook(room, 'grapes', x: 0, y: 0);
      await repo.layout.placeBook(room, 'dune', x: 0.1, y: 0);
      await repo.layout.placeBook(room, 'elric', x: 0.2, y: 0);
    });
    await show(tester, ShelfPhotoPage(
      repository: repo, settings: settings, source: _Source(path, ai), //
      environmentId: room, environmentName: 'Study',
    ));
    await tap(tester, find.text('Choose a photo'));
    await tap(tester, find.text('Read it on this device'));
    // Dune; not Elric, about which there is still a question.
    expect(find.text('Not seen in the photo (1)'), findsOneWidget);
    expect(find.text('Dune'), findsOneWidget);

    final before = await state(tester);
    await tap(tester, find.text('Remove from map'));
    await tap(tester, find.text('Cancel'));
    expect(await state(tester), before);
    await close(tester);
  });

  testWidgets('in a room: a lent book is not missing, and removing it names who',
      (tester) async {
    await start(tester);
    late String room;
    await tester.runAsync(() async {
      room = await repo.layout.createEnvironment('Study');
      await repo.layout.placeBook(room, 'dune', x: 0.1, y: 0);
      final copy = await repo.db.select(repo.db.physicalCopies).getSingle();
      await repo.physical.lendCopy(copy.id, 'Ana');
      repo.layout.openHistory(room);
    });
    await show(tester, ShelfPhotoPage(
      repository: repo, settings: settings, source: _Source(path, ai), //
      environmentId: room, environmentName: 'Study',
    ));
    await tap(tester, find.text('Choose a photo'));
    await tap(tester, find.text('Read it on this device'));
    expect(find.textContaining('Not seen in the photo'), findsNothing);
    expect(find.text('Lent out (1)'), findsOneWidget);
    expect(find.text('Lent to Ana'), findsOneWidget);

    final before = await state(tester);
    await tap(tester, find.text('Remove from map'));
    expect(find.textContaining('This copy is lent to Ana.'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect(await state(tester), before);
    await tap(tester, find.text('Remove from map'));
    await tap(tester, find.text('Remove'));
    expect(find.text('Lent out (1)'), findsNothing);
    // One step of the room it was opened from.
    Future<int> placed() async => (await db(
            tester, () => repo.db.select(repo.db.bookPlacements).get()))
        .length;
    expect(await placed(), 0);
    await db(tester, () => repo.layout.undo(room));
    expect(await placed(), 1);
    await db(tester, () => repo.layout.redo(room));
    expect(await placed(), 0);
    // The copy and its loan were never touched, there or back.
    expect(await db(tester, () => repo.physical.borrowers()), hasLength(1));
    await tester.runAsync(() async => repo.layout.closeHistory(room));
    await close(tester);
  });

  testWidgets('a spine that half fits a book of the room is asked about',
      (tester) async {
    await start(tester);
    late String room;
    await tester.runAsync(() async {
      room = await repo.layout.createEnvironment('Study');
      await repo.layout.placeBook(room, 'dune', x: 0.1, y: 0);
      await repo.layout.placeBook(room, 'lolita', x: 0.2, y: 0);
    });
    final source = _Source(path, ai)
      ..photo = SeenPhoto(width: 600, height: 300, by: SeenBy.device, shelves: [
        SeenShelf(box: const PhotoBox(0, 20, 600, 280), books: [
          spine('LOLITA NABOKOV', 60),
          spine('FRANK HERBERT', 100),
        ]),
      ]);
    await show(tester, ShelfPhotoPage(
      repository: repo, settings: settings, source: source, //
      environmentId: room, environmentName: 'Study',
    ));
    await tap(tester, find.text('Choose a photo'));
    final before = await state(tester);
    await tap(tester, find.text('Read it on this device'));
    expect(find.text('Is this “Dune”? The room has it here.'), findsOneWidget);
    expect(find.textContaining('Not seen in the photo'), findsNothing);
    expect(find.text('1 of your books recognised.'), findsOneWidget);
    await tap(tester, find.text('Yes'));
    expect(find.text('2 of your books recognised.'), findsOneWidget);
    expect(find.textContaining('Is this “Dune”'), findsNothing);
    expect(await state(tester), before);
    await close(tester);
  });

  testWidgets('the model: names the host, sends on the button, no library words',
      (tester) async {
    await start(tester, aiUrl: 'https://api.example.com/v1');
    final source = _Source(path, ai, answer: (r) async => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': '```json\n{"shelves":[{"books":['
                      '{"title":"Lolita","author":"Nabokov"}]}]}\n```',
                },
              },
            ],
          }),
          200,
        ));
    await show(tester,
        ShelfPhotoPage(repository: repo, settings: settings, source: source));
    await tap(tester, find.text('Choose a photo'));
    expect(find.textContaining('will be sent to api.example.com'), findsOneWidget);
    expect(source.sent, isEmpty);
    await tap(tester, find.text('Ask a model'));
    expect(source.sent.single.url.host, 'api.example.com');
    for (final word in ['Grapes', 'Lolita', 'Elric', 'Dune']) {
      expect(source.sent.single.body, isNot(contains(word)));
    }
    expect(find.text('1 of your books recognised.'), findsOneWidget);
    expect(find.textContaining('Read by seer.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a model on this machine is said to be on this machine',
      (tester) async {
    await start(tester, aiUrl: 'http://localhost:11434/v1');
    await show(tester, ShelfPhotoPage(
        repository: repo, settings: settings,
        source: _Source(path, ai, canRead: false)));
    await tap(tester, find.text('Choose a photo'));
    expect(find.textContaining('goes to seer on this machine'), findsOneWidget);
    expect(find.textContaining('will be sent'), findsNothing);
    expect(find.text('Read it on this device'), findsNothing);
    expect(find.textContaining('tesseract'), findsOneWidget);
    await close(tester);
  });

  testWidgets('an error is shown and the photo stays; a cancelled answer is lost',
      (tester) async {
    await start(tester, aiUrl: 'http://localhost:11434/v1');
    final late_ = Completer<http.Response>();
    var calls = 0;
    final source = _Source(path, ai, answer: (r) async {
      calls++;
      if (calls == 1) {
        return http.Response('{"error":"does not support images"}', 400);
      }
      return late_.future;
    });
    await show(tester,
        ShelfPhotoPage(repository: repo, settings: settings, source: source));
    await tap(tester, find.text('Choose a photo'));
    await tap(tester, find.text('Ask a model'));
    expect(find.textContaining('can’t look at pictures'), findsOneWidget);

    await tester.tap(find.text('Ask a model'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('Waiting for seer'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    late_.complete(http.Response(
        '{"choices":[{"message":{"content":"{\\"shelves\\":[{\\"books\\":'
        '[{\\"title\\":\\"Dune\\"}]}]}"}}]}', 200));
    await settle(tester);
    expect(find.textContaining('recognised'), findsNothing);
    expect(find.text('Ask a model'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a room from the photo: preview, leave one out, then create',
      (tester) async {
    await start(tester, size: const Size(1280, 900));
    await show(tester, ShelfPhotoPage(
        repository: repo, settings: settings, source: _Source(path, ai)));
    await tap(tester, find.text('Choose a photo'));
    await tap(tester, find.text('Read it on this device'));
    final before = await state(tester);
    await tap(tester, find.text('Make a room from this'));
    expect(find.byType(RoomPreview), findsOneWidget);
    expect(find.text('2 books on 1 shelf'), findsOneWidget);
    expect(find.textContaining('Replace what is in'), findsNothing);

    await tap(tester, find.descendant(
        of: find.byType(RoomPreview), matching: find.byTooltip('Lolita')));
    await tap(tester, find.text('Leave it out'));
    expect(find.text('1 book on 1 shelf'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '9999');
    await tester.pump();
    expect(find.text('From 20 to 600'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '75,5');
    await tester.pump();
    expect(await state(tester), before, reason: 'only a preview so far');

    await tap(tester, find.text('Create as a new room'));
    await tap(tester, find.widgetWithText(FilledButton, 'Create as a new room').last);
    final (rooms, placed) = await db(tester, () async => (
          await repo.db.select(repo.db.physicalEnvironments).get(),
          await repo.db.select(repo.db.bookPlacements).get(),
        ));
    expect(rooms.single.name, 'Bookcase');
    expect(rooms.single.backdropPath, isNull);
    expect(placed, hasLength(1));
    await close(tester);
  });

  testWidgets('replacing a room asks first; the photo goes behind it if wanted',
      (tester) async {
    await start(tester, size: const Size(1280, 900));
    late String room;
    await tester.runAsync(() async {
      room = await repo.layout.createEnvironment('Study');
      await repo.layout.placeBook(room, 'dune', x: 0, y: 0);
    });
    await show(tester, ShelfPhotoPage(
      repository: repo, settings: settings, source: _Source(path, ai), //
      environmentId: room, environmentName: 'Study', arrange: true,
    ));
    await tap(tester, find.text('Choose a photo'));
    await tap(tester, find.text('Read it on this device'));
    await tap(tester, find.text('Make a room from this'));
    final before = await state(tester);
    await tap(tester, find.text('Show the photo behind the room'));
    await tap(tester, find.text('Replace what is in Study'));
    await tap(tester, find.text('Cancel'));
    expect(await state(tester), before);

    await tap(tester, find.text('Replace what is in Study'));
    await tap(tester, find.widgetWithText(FilledButton, 'Replace'));
    await settle(tester);
    final (env, copies, placed) = await db(tester, () async => (
          (await repo.layout.environment(room))!,
          await repo.db.select(repo.db.physicalCopies).get(),
          await repo.db.select(repo.db.bookPlacements).get(),
        ));
    expect(placed, hasLength(2));
    expect(copies, hasLength(3), reason: 'the copy of Dune is kept');
    expect(File('${dir.path}/${env.backdropPath}').existsSync(), isTrue);
    expect(env.backdropScale, greaterThan(0));
    await close(tester);
  });
}
