// Finding print and the sides of books in a picture, on drawn ones.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:vellum/add_book/cover/cover_ocr_stub.dart' as stub;
import 'package:vellum/add_book/cover/tesseract_reader.dart';
import 'package:vellum/physical/photo/edge_finder.dart';
import 'package:vellum/physical/photo/line_finder.dart';

Plane plane(img.Image image) => Plane(image.width, image.height,
    Uint8List.fromList([for (final p in image) p.r.toInt()]));

img.Image blank(int w, int h) =>
    img.fill(img.Image(width: w, height: h), color: img.ColorRgb8(230, 230, 230));

final black = img.ColorRgb8(20, 20, 20);

void main() {
  test('finds each line of print where it is, and nothing on a bare wall', () {
    final page = blank(700, 300);
    img.drawString(page, 'THE GRAPES OF WRATH', font: img.arial24, x: 60, y: 50, color: black);
    img.drawString(page, 'MOROMETII MARIN PREDA', font: img.arial24, x: 200, y: 200, color: black);
    final lines = findPrintLines(plane(page))..sort((a, b) => a.y.compareTo(b.y));
    expect(lines, hasLength(2));
    expect(lines[0].midY, closeTo(62, 8));
    expect(lines[0].x, closeTo(60, 12));
    expect(lines[1].midY, closeTo(212, 8));
    expect(lines[1].x, closeTo(200, 12));
    expect(findPrintLines(plane(blank(300, 200))), isEmpty);
  });

  test('a turned picture is turned back: print down a spine becomes level', () {
    final page = blank(500, 120);
    img.drawString(page, 'THE GRAPES OF WRATH', font: img.arial24, x: 40, y: 40, color: black);
    final down = plane(img.copyRotate(page, angle: 90));
    expect((down.width, down.height), (120, 500));
    final again = down.turnedLeft();
    expect((again.width, again.height), (500, 120));
    expect('${findPrintLines(again)}', '${findPrintLines(plane(page))}');
    expect(findPrintLines(again), hasLength(1));
  });

  test('finds a long edge, and it stands out from a row of print', () {
    final page = blank(600, 300);
    img.fillRect(page, x1: 0, y1: 150, x2: 599, y2: 299, color: black);
    img.drawString(page, 'SOME WORDS HERE', font: img.arial24, x: 60, y: 50, color: black);
    final edges = findLongEdges(plane(page), least: 200)
      ..sort((a, b) => b.strength.compareTo(a.strength));
    expect(edges.first.y1, closeTo(150, 4));
    expect(edges.first.y2, closeTo(150, 4));
    expect(edges.first.x2 - edges.first.x1, greaterThan(550));
    for (final e in edges.skip(1)) {
      expect(e.strength, lessThan(0.6 * edges.first.strength));
    }
  });

  test('pages are read a few at a time and answered in order', () async {
    final folder = Directory.systemTemp.createTempSync('pages');
    addTearDown(() => folder.deleteSync(recursive: true));
    var running = 0, most = 0;
    final reader = TesseractReader(
      executables: ['tesseract'],
      runner: (executable, arguments, {required timeout}) async {
        if (arguments.first == '--list-langs') {
          return ProcessResult(1, 0, 'List:\neng\nron\n', '');
        }
        running++;
        if (running > most) most = running;
        final page = int.parse(arguments.first.split('/').last);
        await Future<void>.delayed(Duration(milliseconds: 30 - page));
        running--;
        if (page == 3) return ProcessResult(1, 1, '', 'broken');
        return ProcessResult(1, 0,
            'level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\t'
            'left\ttop\twidth\theight\tconf\ttext\n'
            '5\t1\t1\t1\t1\t1\t0\t0\t50\t20\t95\tPage$page\n', '');
      },
    );
    final read = await reader.readPages([for (var i = 0; i < 12; i++) '${folder.path}/$i']);
    expect([for (final page in read) page.map((l) => l.text).join()],
        [for (var i = 0; i < 12; i++) i == 3 ? '' : 'Page$i']);
    expect(most, lessThanOrEqualTo(6));
  });

  test('the free build has the same door, and it is shut', () {
    expect(stub.onDeviceOcrAvailable, isFalse);
    expect(() => stub.recognizeCornersOnDevice('x'), throwsUnsupportedError);
  });
}
