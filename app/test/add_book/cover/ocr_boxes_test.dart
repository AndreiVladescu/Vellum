import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:vellum/add_book/cover/cover_picture.dart';
import 'package:vellum/add_book/cover/cover_text.dart';
import 'package:vellum/add_book/cover/ocr_boxes.dart';

/// Corners of a box whose text runs right (0), down (1), left (2) or up (3).
CorneredLine line(String text, double x, double y, double w, double h, [int turn = 0]) {
  final box = [Point(x, y), Point(x + w, y), Point(x + w, y + h), Point(x, y + h)];
  return (
    text: text,
    corners: [for (var i = 0; i < 4; i++) box[(i + turn) % 4]],
    confidence: null,
  );
}

void main() {
  test('an upright page is left alone; text up the side comes out tall', () {
    final lines = uprightLines([
      line('ADAM ȘI EVA', 10, 20, 200, 30),
      line('CLASICI', 0, 60, 15, 90, 3),
    ]);
    expect(lines.first.left, 10);
    expect(lines.first.top, 20);
    expect(lines.first.height, 30);
    expect(lines.last.height, 90);
    expect(lines.last.width, 15);
  });

  test('a cover photographed sideways or upside down is turned', () {
    for (final turn in [1, 2, 3]) {
      // The author above the title, turned a quarter `turn` times.
      Point<double> at(Point<double> q) {
        var r = q;
        for (var i = 0; i < turn; i++) {
          r = Point(-r.y, r.x);
        }
        return r;
      }

      CorneredLine turned(CorneredLine l) =>
          (text: l.text, corners: l.corners.map(at).toList(), confidence: null);

      final cover = readCoverText(uprightLines([
        turned(line('MIRCEA ELIADE', 10, 10, 200, 20)),
        turned(line('Nuntă', 10, 60, 100, 40)),
        turned(line('în cer', 10, 110, 100, 40)),
      ]));
      expect(cover.title, 'Nuntă în cer', reason: '$turn quarter turns');
      expect(cover.author, 'Mircea Eliade');
    }
  });

  test('a slanted line keeps the height of its letters', () {
    // 200 long and 20 high, 10 degrees off level: the box around it is 54 high.
    const angle = 10 * pi / 180;
    final along = Point(200 * cos(angle), 200 * sin(angle));
    final across = Point(-20 * sin(angle), 20 * cos(angle));
    const start = Point(50.0, 50.0);
    final lines = uprightLines([
      (
        text: 'Gaudeamus',
        corners: [start, start + along, start + along + across, start + across],
        confidence: 0.9,
      ),
    ]);
    expect(lines.single.height, closeTo(20, 0.01));
  });

  test('only a huge photo is copied, smaller and upright', () async {
    final folder = Directory.systemTemp.createTempSync('cover-picture');
    addTearDown(() => folder.deleteSync(recursive: true));
    final image = img.Image(width: 400, height: 200)..exif.imageIfd.orientation = 6;
    final path = p.join(folder.path, 'photo.jpg');
    File(path).writeAsBytesSync(img.encodeJpg(image));

    expect(await shrinkIfHuge(path, folder.path), isNull);
    final small = await shrinkIfHuge(path, folder.path, mostPixels: 1000, side: 100);
    final copy = img.decodeJpg(File(small!.path).readAsBytesSync())!;
    expect((copy.width, copy.height), (50, 100));
    expect(small.scale, 0.25);
  });
}
