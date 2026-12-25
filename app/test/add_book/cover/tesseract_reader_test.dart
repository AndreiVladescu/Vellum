import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:vellum/add_book/cover/cover_text.dart';
import 'package:vellum/add_book/cover/tesseract_reader.dart';

/// Tesseract is never run here: a runner stands in for it, so these pass on a
/// machine without it, and see exactly what it would have been asked.
void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('tesseract-test'));
  tearDown(() => folder.deleteSync(recursive: true));

  String picture({int width = 200, int height = 300, int? orientation}) {
    final image = img.Image(width: width, height: height);
    img.fill(image, color: img.ColorRgb8(200, 30, 90));
    if (orientation != null) image.exif.imageIfd.orientation = orientation;
    final file = File(p.join(folder.path, 'cover.jpg'))
      ..writeAsBytesSync(img.encodeJpg(image));
    return file.path;
  }

  const languages = 'List of available languages (4):\neng\nosd\nron\nswe\n';
  const header = 'level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\t'
      'left\ttop\twidth\theight\tconf\ttext\n';
  String word(String text, int left, int top, int width, int height, double conf) =>
      '5\t1\t1\t1\t1\t1\t$left\t$top\t$width\t$height\t$conf\t$text\n';

  test('asks in the installed languages, and reads lines off the picture', () async {
    final calls = <List<String>>[];
    final reader = TesseractReader(
      executables: ['tesseract'],
      runner: (executable, arguments, {required timeout}) async {
        calls.add(arguments);
        if (arguments.first == '--list-langs') return ProcessResult(1, 0, languages, '');
        // The size of what it was given says which way up the picture is.
        final head = String.fromCharCodes(File(arguments.first).readAsBytesSync().take(20));
        final [width, height] = head.split('\n')[1].split(' ').map(int.parse).toList();
        expect(height, greaterThan(width), reason: 'turned upright');
        final s = height / 300;
        int at(num v) => (v * s).round();
        return ProcessResult(1, 0, '$header'
            '${word('DESPRE', at(10), at(20), at(90), at(20), 96)}'
            '${word('LIMITĂ', at(110), at(20), at(80), at(20), 91)}', '');
      },
    );

    expect(await reader.available(), true);
    // Stored lying on its side, as phones do: 300 wide, "turn me clockwise".
    final lines = await reader.read(picture(width: 300, height: 200, orientation: 6));

    expect(lines.map((l) => l.text), ['DESPRE LIMITĂ']);
    expect(lines.single.left, closeTo(10, 1), reason: 'in pixels of the photo');
    expect(lines.single.height, closeTo(20, 1));
    expect(lines.single.confidence, 1, reason: 'read alike three times');
    final reads = calls.where((c) => c.first != '--list-langs').toList();
    expect(reads, hasLength(3));
    for (final call in reads) {
      expect(call[call.indexOf('-l') + 1], 'eng+ron');
      expect(File(call.first).existsSync(), false, reason: 'cleaned up');
    }
  });

  test('looks further than the PATH, and remembers', () async {
    final asked = <String>[];
    final reader = TesseractReader(
      executables: ['tesseract', r'C:\Program Files\Tesseract-OCR\tesseract.exe'],
      runner: (executable, arguments, {required timeout}) async {
        asked.add(executable);
        if (executable == 'tesseract') throw ProcessException(executable, arguments);
        return ProcessResult(1, 0, languages, '');
      },
    );
    expect(await reader.available(), true);
    expect(await reader.available(), true);
    expect(asked, ['tesseract', r'C:\Program Files\Tesseract-OCR\tesseract.exe']);
  });

  test('not installed, or without a language it can use', () async {
    for (final answer in [
      () => throw const ProcessException('tesseract', []),
      () => ProcessResult(1, 0, 'List of available languages (1):\nosd\n', ''),
      () => ProcessResult(1, 1, '', 'error'),
    ]) {
      final reader = TesseractReader(
        executables: ['tesseract'],
        runner: (e, a, {required timeout}) async => answer(),
      );
      expect(await reader.available(), false);
      expect(await reader.read(picture()), isEmpty);
    }
  });

  test('a reading that hangs or fails leaves the others', () async {
    var call = 0;
    final reader = TesseractReader(
      executables: ['tesseract'],
      runner: (executable, arguments, {required timeout}) async {
        if (arguments.first == '--list-langs') return ProcessResult(1, 0, languages, '');
        return switch (call++) {
          0 => throw TimeoutException('slow'),
          1 => ProcessResult(1, 1, '', 'out of memory'),
          _ => ProcessResult(1, 0, '$header${word('Gaudeamus', 1, 1, 90, 20, 95)}', ''),
        };
      },
    );
    final lines = await reader.read(picture());
    expect(lines.map((l) => l.text), ['Gaudeamus']);
  });

  test('a file that is not a picture reads as nothing', () async {
    final reader = TesseractReader(
      executables: ['tesseract'],
      runner: (e, a, {required timeout}) async => ProcessResult(1, 0, languages, ''),
    );
    final file = File(p.join(folder.path, 'x.jpg'))..writeAsStringSync('hello');
    expect(await reader.read(file.path), isEmpty);
    expect(await reader.read(p.join(folder.path, 'missing.jpg')), isEmpty);
  });

  test('the TSV: words only, unsure ones and broken lines dropped', () {
    final words = parseTesseractTsv(
      '$header'
      '1\t1\t0\t0\t0\t0\t0\t0\t700\t1000\t-1\t\n'
      '${word('Nuntă', 20, 40, 100, 30, 88.5)}'
      '${word('~', 20, 400, 100, 30, 12)}'
      '${word(' ', 20, 400, 100, 30, 95)}'
      '5\tbroken\n',
      scale: 2,
    );
    expect(words, hasLength(1));
    expect(words.single.text, 'Nuntă');
    expect(words.single.left, 10);
    expect(words.single.height, 15);
    expect(words.single.confidence, closeTo(0.885, 0.001));
  });

  test('of several readings the most convincing word stays', () {
    OcrLine w(String text, double left, double confidence) => OcrLine(text,
        left: left, top: 0, width: 100, height: 20, confidence: confidence);
    final merged = mergeReadings([
      [w('ILEN', 0, 0.6), w('PATIENT', 120, 0.7)],
      [w('SILENT', 0, 0.9), w('PATIENT', 121, 0.8)],
      [w('li', 300, 0.55)],
    ]);
    expect(merged.map((l) => l.text), unorderedEquals(['SILENT', 'PATIENT']));
    expect(merged.firstWhere((l) => l.text == 'PATIENT').confidence, 1);
  });
}
