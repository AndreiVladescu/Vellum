// Asking a model about a photo, against a real server on this machine that
// answers the way servers and models do: well, badly, and with intent.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:vellum/physical/photo/seen_shelf.dart';
import 'package:vellum/physical/photo/shelf_model.dart';
import 'package:vellum/physical/photo/shelf_reader.dart' show UnreadablePhoto;
import 'package:vellum/physical/room_prop.dart';
import 'package:vellum/reader/ai/ai_client.dart';

const two = '{"shelves":[{"box":[0,0,1000,500],"books":['
    '{"title":"Dune","author":"Frank Herbert","pose":"upright","box":[0,10,100,490]},'
    '{"title":"","author":"","pose":"upright","box":[100,10,200,490]},'
    '{"title":"Moromeții","author":"Marin Preda","pose":"flat","box":[300,400,600,490]}],'
    '"dividers":[700],"ornaments":[{"kind":"Plant","box":[800,100,900,490]}]}]}';

SeenPhoto parse(String text, {bool cutOff = false}) =>
    seenPhotoFromAnswer(text, width: 2000, height: 1000, cutOff: cutOff);

List<String> titles(SeenPhoto photo) => [for (final b in photo.books) b.title];

void main() {
  group('the answer', () {
    test('as asked for: places, poses, dividers and ornaments', () {
      final photo = parse(two);
      expect(titles(photo), ['Dune', '', 'Moromeții']);
      expect(photo.by, SeenBy.model);
      expect('${photo.books.first.box}', '[0,10 200,490]');
      expect(photo.books.last.pose, SeenPose.flat);
      expect(photo.shelves.single.dividers, [1400]);
      expect(photo.shelves.single.ornaments.single.kind, 'plant');
    });

    test('what is around the shelves, wherever in the answer it stands', () {
      final photo = parse('{"around":[{"kind":"floorLamp","box":[900,0,1000,1000]},'
          '{"kind":7},"lamp",{"kind":"wallClock"}],'
          '"shelves":[{"books":[{"title":"Dune","box":[0,0,100,500]}]}]}');
      expect(photo.around.single.kind, 'floorlamp');
      expect(titles(photo), ['Dune']);
    });

    test('the question names every kind the app can draw', () {
      for (final kind in PropKind.values) {
        expect(ShelfModel.prompt, contains('${kind.name}: ${kind.about}'));
      }
    });

    test('in a fence, after thinking aloud, with a trailing comma', () {
      expect(titles(parse('Here you are:\n```json\n$two\n```\nAnything else?')),
          hasLength(3));
      expect(
          titles(parse('<think>{"shelves":[{"books":[{"title":"Wrong"}]}]} '
              'hmm</think>$two')),
          ['Dune', '', 'Moromeții']);
      expect(
          titles(parse('{"shelves":[{"books":[{"title":"Dune"},]},]}')), ['Dune']);
    });

    test('boxes by other names and on other scales', () {
      Object box(String json) =>
          '${parse('{"shelves":[{"books":[{"title":"Dune",$json}]}]}').books.single.box}';
      expect(box('"bbox":[0.1,0.2,0.3,0.4]'), '[200,200 600,400]');
      expect(box('"box_2d":[200,100,400,300]'), '[200,200 600,400]');
      expect(box('"box":[300,400,100,200]'), '[200,200 600,400]',
          reason: 'corners the wrong way round');
    });

    test('a book without a place gets the one its turn gives it', () {
      final photo = parse(
          '{"shelves":[{"box":[0,0,1000,1000],"books":["x",{"title":"A"},{"title":"B"}]}]}');
      expect([for (final b in photo.books) b.box.centerX], [500, 1500]);
    });

    test('cut off: the whole books are kept', () {
      final cut = two.substring(0, two.indexOf('"flat"'));
      expect(titles(parse(cut, cutOff: true)), ['Dune', '']);
    });

    test('nonsense of every kind is dropped, not drawn', () {
      final photo = parse('{"shelves":[null,7,{"books":"none"},'
          '{"box":["a",null,3,4],"books":[{"title":5,"box":[1,2]},'
          '{"title":{"a":1}},[],{"title":"Real","box":[-50,1e300,900,2],'
          '"pose":["flat"]}],"dividers":["x",{}],"ornaments":[3,{"kind":9}]}]}');
      expect(photo.books.last.title, 'Real');
      for (final b in photo.books) {
        expect(b.box.left, inInclusiveRange(0, 2000));
        expect(b.box.bottom, inInclusiveRange(0, 1000));
        expect(b.box.width.isFinite && b.box.height.isFinite, isTrue);
      }
    });

    test('titles lose control characters, tricks with direction, and length', () {
      final photo = parse(jsonEncode({
        'shelves': [
          {
            'books': [
              {'title': 'Du\u0000ne\n\u202Eevil\u200b'},
              {'title': 'x' * 5000},
              {'title': 'unreadable'},
            ],
          },
        ],
      }));
      expect(photo.books[0].title, 'Du ne evil');
      expect(photo.books[1].title, hasLength(200));
      expect(photo.books[2].title, isEmpty);
    });

    test('no end of books, and one said over and over', () {
      final many = parse(jsonEncode({
        'shelves': [
          for (var s = 0; s < 100; s++)
            {
              'books': [for (var i = 0; i < 400; i++) {'title': 'Book $s $i'}],
            },
        ],
      }));
      expect(many.books.length, lessThanOrEqualTo(1000));
      final stuck = parse(jsonEncode({
        'shelves': [
          {
            'books': [
              {'title': 'Dune'},
              for (var i = 0; i < 90; i++) {'title': 'Emma'},
            ],
          },
        ],
      }));
      expect(titles(stuck), ['Dune', 'Emma']);
    });

    test('brackets without end are given up on', () {
      expect(() => parse('{"shelves":${'[' * 100000}'), throwsException);
      expect(() => parse('[{' * 50000), throwsException);
    });
  });

  group('over the network', () {
    late HttpServer server;
    late List<Map<String, dynamic>> asked;
    late List<HttpHeaders> headers;
    late Future<void> Function(HttpRequest request, int n) reply;

    setUp(() async {
      asked = [];
      headers = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        headers.add(request.headers);
        final body = await utf8.decodeStream(request);
        asked.add(body.isEmpty ? {} : jsonDecode(body) as Map<String, dynamic>);
        try {
          await reply(request, asked.length);
        } on Object {
          // The other side hung up.
        }
      });
    });
    tearDown(() => server.close(force: true));

    Future<void> say(HttpRequest r, Object body, {int status = 200}) async {
      r.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(body is String ? body : jsonEncode(body));
      await r.response.close();
    }

    Map<String, Object?> chat(Object? content, {String finish = 'stop'}) => {
          'choices': [
            {
              'message': {'role': 'assistant', 'content': content},
              'finish_reason': finish,
            },
          ],
        };

    final photo = (
      jpeg: Uint8List.fromList([1, 2, 3]),
      jpegWidth: 1000, width: 2000, height: 1000, //
    );

    ShelfModel model({String? key, Duration? timeout}) {
      final m = ShelfModel(
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        model: 'a-model',
        apiKey: key,
        timeout: timeout ?? const Duration(seconds: 20),
      );
      addTearDown(m.close);
      return m;
    }

    Matcher failsWith(String part) => throwsA(isA<AiException>()
        .having((e) => e.message, 'message', contains(part)));

    test('sends the picture, the question, and nothing else', () async {
      reply = (r, _) => say(r, chat(two));
      final seen = await model(key: 'secret').read(photo);
      expect(seen.books, hasLength(3));
      expect(asked.single.keys, unorderedEquals(['model', 'stream', 'messages']));
      final content = (asked.single['messages'] as List).single['content'] as List;
      expect(content, [
        {'type': 'text', 'text': ShelfModel.prompt},
        {
          'type': 'image_url',
          'image_url': {'url': 'data:image/jpeg;base64,AQID'},
        },
      ]);
      expect(headers.single.value('authorization'), 'Bearer secret');
    });

    test('an answer in parts', () async {
      reply = (r, _) => say(r, chat([{'type': 'text', 'text': two}]));
      expect((await model().read(photo)).books, hasLength(3));
    });

    test('asks once more after an answer it cannot use, and no more', () async {
      reply = (r, n) => say(r, chat(n == 1 ? 'A lovely shelf.' : two));
      expect((await model().read(photo)).books, hasLength(3));
      expect(asked, hasLength(2));

      reply = (r, n) => say(r, chat('A lovely shelf.'));
      await expectLater(model().read(photo), failsWith('could not be understood'));
      expect(asked, hasLength(4));
    });

    test('says when the model cannot see, without asking again', () async {
      reply = (r, _) => say(
          r, {'error': {'message': 'image input is not supported'}}, status: 500);
      await expectLater(model().read(photo), failsWith('cannot look at pictures'));
      reply = (r, _) => say(r, chat("I'm sorry, I can't view images."));
      await expectLater(model().read(photo), failsWith('cannot look at pictures'));
      expect(asked, hasLength(2));
    });

    test('says when the answer stopped before the first book', () async {
      reply = (r, _) => say(r, chat('{"shelves":[{"box":[0,0', finish: 'length'));
      await expectLater(model().read(photo), failsWith('cut off'));
    });

    test('refusals: the key, the address, the size, and in its own words', () async {
      for (final (status, body, part) in [
        (401, 'no', 'refused the key'),
        (404, '<html>', 'No model endpoint'),
        (413, '', 'too large'),
        (429, '{"error":{"message":"Slow down"}}', 'Slow down'),
        (503, '[]', '503'),
      ]) {
        reply = (r, _) => say(r, body, status: status);
        await expectLater(model().read(photo), failsWith(part));
      }
      expect(asked, hasLength(5));
    });

    test('the photo follows no redirect', () async {
      final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => other.close(force: true));
      var reached = false;
      other.listen((r) {
        reached = true;
        r.response.close();
      });
      for (final status in [302, 307, 308]) {
        reply = (r, _) async {
          r.response
            ..statusCode = status
            ..headers.set('location', 'http://127.0.0.1:${other.port}/v1');
          await r.response.close();
        };
        await expectLater(model().read(photo), failsWith('$status'));
      }
      expect(reached, isFalse);
    });

    test('an answer without end is dropped', () async {
      reply = (r, _) async {
        final chunk = ' ' * 65536;
        for (var i = 0; i < 200; i++) {
          r.response.write(chunk);
          await r.response.flush();
        }
        await r.response.close();
      };
      await expectLater(model().read(photo), throwsA(isA<AiException>()));
    });

    for (final (status, said) in [
      ('401 Unauthorized', 'refused the key'),
      ('200 OK', 'Could not reach'),
    ]) {
      test('hung up while the photo was on its way, then $status', () async {
        // Closes on the photo unread, as a server does that checks the key
        // first; a small question it answers.
        final paths = <String>[];
        final rude = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(rude.close);
        rude.listen((socket) {
          socket.done.ignore();
          var first = true;
          socket.listen((bytes) {
            if (!first) return;
            first = false;
            final line = latin1.decode(bytes).split('\r\n').first;
            paths.add(line);
            if (line.startsWith('GET')) {
              socket.write('HTTP/1.1 $status\r\n'
                  'content-length: 2\r\nconnection: close\r\n\r\n{}');
              unawaited(socket.close());
            } else {
              socket.destroy();
            }
          }, onError: (Object _) {});
        });
        final m = ShelfModel(
            baseUrl: 'http://127.0.0.1:${rude.port}/v1', model: 'm', apiKey: 'k');
        addTearDown(m.close);
        await expectLater(
            m.read((
              jpeg: Uint8List(4 << 20),
              jpegWidth: 1000, width: 2000, height: 1000, //
            )),
            failsWith(said));
        expect(paths, [
          'POST /v1/chat/completions HTTP/1.1',
          'GET /v1/models HTTP/1.1',
        ]);
      });
    }

    test('a server that never answers, and one that is not there', () async {
      reply = (r, _) => Future<void>.delayed(const Duration(seconds: 5));
      await expectLater(
          model(timeout: const Duration(milliseconds: 200)).read(photo),
          failsWith('No answer'));
      final gone = ShelfModel(baseUrl: 'http://127.0.0.1:1/v1', model: 'm');
      addTearDown(gone.close);
      await expectLater(gone.read(photo), failsWith('Could not reach'));
    });
  });

  group('the copy that is sent', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('photo-to-send'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('is upright, smaller, and says nothing about place, date or camera',
        () async {
      final photo = img.Image(width: 3000, height: 1500);
      img.fill(photo, color: img.ColorRgb8(90, 120, 40));
      photo.exif.imageIfd
        ..orientation = 6
        ..make = 'SecretCamera'
        ..software = 'SecretApp';
      photo.exif.gpsIfd['GPSLatitudeRef'] = img.IfdValueAscii('SecretPlace');
      photo.exif.exifIfd['DateTimeOriginal'] =
          img.IfdValueAscii('2026:01:02 03:04:05');
      final path = p.join(dir.path, 'a.jpg');
      File(path).writeAsBytesSync(img.encodeJpg(photo));
      expect(latin1.decode(File(path).readAsBytesSync()), contains('SecretPlace'),
          reason: 'the test is about something');

      final sent = await photoToSend(path);
      expect((sent.width, sent.height), (1500, 3000));
      final back = img.decodeJpg(sent.jpeg)!;
      expect((back.width, back.height), (1024, 2048));
      expect(sent.jpegWidth, 1024);
      final raw = latin1.decode(sent.jpeg);
      for (final word in ['Secret', '2026:01', 'Exif', 'GPS']) {
        expect(raw, isNot(contains(word)));
      }
    });

    test('of something that is no picture is an error', () async {
      final path = p.join(dir.path, 'a.jpg');
      File(path).writeAsStringSync('not a picture');
      await expectLater(photoToSend(path), throwsA(isA<UnreadablePhoto>()));
    });
  });
}
