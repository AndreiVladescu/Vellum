/// Reading the spines in a photo of a bookcase on the device, with whatever
/// text recogniser there is (`add_book/cover/cover_reader.dart`). Nothing is
/// sent anywhere.
///
/// Spines run sideways, most of them downwards, some upwards, and a thick one
/// may carry its title across. ML Kit finds print whichever way it runs and
/// only has to be asked with the photo turned as well; `tesseract` does not,
/// and gets the lines cut out for it (`line_finder.dart`).
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../../add_book/cover/cover_ocr.dart';
import '../../add_book/cover/cover_picture.dart';
import '../../add_book/cover/cover_reader.dart' show readPages;
import '../../add_book/cover/cover_text.dart' show OcrLine;
import 'edge_finder.dart';
import 'line_finder.dart';
import 'seen_shelf.dart';
import 'spine_layout.dart';

/// Thrown when the picture cannot be opened at all.
class UnreadablePhoto implements Exception {
  const UnreadablePhoto();
}

/// The shelves in the photo at [path]. Empty shelves when nothing could be
/// read; [UnreadablePhoto] when it is not a picture.
Future<SeenPhoto> readShelfPhoto(String path) async {
  final read = await readPhotoLines(path);
  return Isolate.run(() => layOutSpines(read));
}

/// Every line of print in the photo, wherever it runs.
Future<PhotoLines> readPhotoLines(String path) async {
  final folder = await Directory.systemTemp.createTemp('vellum-shelf');
  try {
    return onDeviceOcrAvailable
        ? await _withMlKit(path, folder.path)
        : await _withTesseract(path, folder.path);
  } finally {
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // Windows may still hold a file; it is in the temp folder.
    }
  }
}

// --- tesseract ---------------------------------------------------------------

/// Longest side of the picture the lines are looked for in. A small photo is
/// enlarged a little, never more than half as large again.
const _side = 3600;

/// Lines on one page. The recogniser gives up on pages more than 32,767 high.
const _linesPerPage = 60;
const _gap = 30;
const _margin = 20;

/// Decoding, cutting and the recogniser's own processes, all away from the
/// thread that draws.
Future<PhotoLines> _withTesseract(String path, String folder) =>
    Isolate.run(() => _TesseractPass(folder).read(path));

class _TesseractPass {
  _TesseractPass(this.folder);

  final String folder;
  var _pages = 0;

  Future<PhotoLines> read(String path) async {
    final photo = decodeUpright(path);
    if (photo == null) throw const UnreadablePhoto();
    final longest = math.max(photo.width, photo.height);
    final scale = math.min(1.5, _side / longest);
    final small = scale == 1
        ? photo
        : img.copyResize(
            photo,
            width: math.max(1, (photo.width * scale).round()),
            height: math.max(1, (photo.height * scale).round()),
            interpolation:
                scale < 1 ? img.Interpolation.average : img.Interpolation.cubic,
          );
    final (grey, red, green, blue) = _planes(small);
    final edges = _edgesOf(photo);

    final level = [
      for (final line in findPrintLines(grey))
        ..._splitAtSides(line, edges, scale),
    ];
    // Books lying down are worth as much trouble as the standing ones.
    final long = [for (final l in level) if (l.w > 7 * l.h) l];
    final short = [for (final l in level) if (l.w <= 7 * l.h) l];
    final flat = await _readAll(long, [grey, red, green, blue]);
    final across = await _readAll(short, [grey]);

    // Down the spine as in English, or up it as in Romanian and French: one
    // look at every line each way, and then a closer one the way it reads best.
    final turned = grey.turnedLeft();
    final sideways = findPrintLines(turned);
    final down = await _readAll(sideways, [turned]);
    final up = await _readAll(sideways, [turned], upwards: true);
    double worth(List<LineReading> r) =>
        r.fold(0, (most, one) => math.max(most, one.worth));
    final colours = [for (final c in [red, green, blue]) c.turnedLeft()];
    for (final upwards in const [false, true]) {
      final mine = [
        for (var i = 0; i < sideways.length; i++)
          if (upwards
              ? worth(up[i]) > 0.9 * worth(down[i])
              : worth(down[i]) >= 0.9 * worth(up[i]))
            i,
      ];
      final more = await _readAll([for (final i in mine) sideways[i]], colours,
          upwards: upwards);
      for (final (k, i) in mine.indexed) {
        (upwards ? up : down)[i].addAll(more[k]);
      }
    }

    return PhotoLines(
      width: photo.width,
      height: photo.height,
      edges: edges,
      lines: [
        for (final (i, line) in long.indexed)
          if (flat[i].isNotEmpty) _levelLine(line, scale).read(flat[i]),
        for (final (i, line) in short.indexed)
          if (across[i].isNotEmpty) _levelLine(line, scale).read(across[i]),
        for (final (i, line) in sideways.indexed)
          if (down[i].isNotEmpty || up[i].isNotEmpty)
            _sidewaysLine(line, scale, small.width).read([...down[i], ...up[i]]),
      ],
    );
  }

  /// Every reading of each of [lines]: in each of [channels], as dark print on
  /// light and as light on dark.
  Future<List<List<LineReading>>> _readAll(
      List<PrintLine> lines, List<Plane> channels,
      {bool upwards = false}) async {
    final pages = <({String path, int first, List<int> tops})>[];
    for (final channel in channels) {
      for (var from = 0; from < lines.length; from += _linesPerPage) {
        final cuts = [
          for (final line in lines.skip(from).take(_linesPerPage))
            cutOut(channel, line, upsideDown: upwards),
        ];
        for (final inverted in const [false, true]) {
          final out = p.join(folder, 'page${_pages++}.pgm');
          pages.add((
            path: out,
            first: from,
            tops: _writePage(out, cuts, inverted: inverted),
          ));
        }
      }
    }
    final words = await readPages([for (final page in pages) page.path]);
    final out = [for (final _ in lines) <LineReading>[]];
    for (final (i, page) in pages.indexed) {
      final byLine = <int, List<OcrLine>>{};
      for (final word in words[i]) {
        final middle = word.top + word.height / 2;
        final at = math.max(0, page.tops.lastIndexWhere((t) => t <= middle));
        byLine.putIfAbsent(page.first + at, () => []).add(word);
      }
      for (final MapEntry(key: line, value: found) in byLine.entries) {
        found.sort((a, b) => a.left.compareTo(b.left));
        final reading = LineReading.of(
          [for (final w in found) (w.text, w.confidence ?? 0.6)],
          upwards: upwards,
        );
        if (reading != null) out[line].add(reading);
      }
      await File(page.path).delete();
    }
    return out;
  }
}

/// [line], found in a picture [scale] times the photo's size, in the photo.
ReadLine _levelLine(PrintLine line, double scale) {
  final a = line.topAt(line.x), b = line.topAt(line.x + line.w);
  return ReadLine(
    sideways: false,
    letters: line.h / scale,
    box: PhotoBox(line.x / scale, math.min(a, b) / scale,
        (line.x + line.w) / scale, (math.max(a, b) + line.h) / scale),
    slope: line.slope,
  );
}

/// The same for a line found in the picture turned to the left: along it is
/// down the photo, and its top is the photo's right.
ReadLine _sidewaysLine(PrintLine line, double scale, int width) {
  final a = line.topAt(line.x), b = line.topAt(line.x + line.w);
  return ReadLine(
    sideways: true,
    letters: line.h / scale,
    box: PhotoBox(
        (width - math.max(a, b) - line.h) / scale,
        line.x / scale,
        (width - math.min(a, b)) / scale,
        (line.x + line.w) / scale),
    slope: -line.slope,
  );
}

/// [line] in pieces where the side of a book runs through it: words printed
/// across two standing spines look like one line.
List<PrintLine> _splitAtSides(
    PrintLine line, List<PhotoEdge> edges, double scale) {
  final middle = line.midY;
  final cuts = <double>[];
  for (final e in edges) {
    if (!e.upright) continue;
    final top = e.y1 * scale, bottom = e.y2 * scale;
    if (bottom - top < 5 * line.h ||
        top > middle - line.h ||
        bottom < middle + line.h) {
      continue;
    }
    final x = (e.x1 + (e.x2 - e.x1) * (middle - top) / (bottom - top)) * scale;
    if (x > line.x + line.h && x < line.x + line.w - line.h) cuts.add(x);
  }
  if (cuts.isEmpty) return [line];
  cuts
    ..sort()
    ..add(line.x + line.w);
  final out = <PrintLine>[];
  var from = line.x;
  for (final x in cuts) {
    if (x - from > 1.6 * line.h) {
      out.add(PrintLine(
          from, line.topAt(from), x - from, line.h, line.slope));
    }
    from = x;
  }
  return out;
}

/// Planks and the sides of books, found in a small copy.
List<PhotoEdge> _edgesOf(img.Image photo) {
  final scale = math.min(1.0, 1400 / math.max(photo.width, photo.height));
  final small = scale == 1
      ? photo
      : img.copyResize(photo,
          width: math.max(1, (photo.width * scale).round()),
          interpolation: img.Interpolation.average);
  final (grey, _, _, _) = _planes(small);
  final h = small.height, w = small.width;
  return [
    for (final e in findLongEdges(grey, least: 0.12 * w))
      (
        x1: e.x1 / scale,
        y1: e.y1 / scale,
        x2: e.x2 / scale,
        y2: e.y2 / scale,
        upright: false,
      ),
    for (final e in findLongEdges(grey.turnedLeft(), least: 0.05 * h))
      (
        x1: (w - 1 - e.y1) / scale,
        y1: e.x1 / scale,
        x2: (w - 1 - e.y2) / scale,
        y2: e.x2 / scale,
        upright: true,
      ),
  ];
}

(Plane, Plane, Plane, Plane) _planes(img.Image picture) {
  final w = picture.width, h = picture.height;
  final bytes = picture.getBytes(order: img.ChannelOrder.rgb);
  final n = w * h;
  final grey = Uint8List(n), red = Uint8List(n), green = Uint8List(n);
  final blue = Uint8List(n);
  for (var i = 0, j = 0; i < n; i++, j += 3) {
    final r = bytes[j], g = bytes[j + 1], b = bytes[j + 2];
    red[i] = r;
    green[i] = g;
    blue[i] = b;
    grey[i] = (299 * r + 587 * g + 114 * b) ~/ 1000;
  }
  return (Plane(w, h, grey), Plane(w, h, red), Plane(w, h, green), Plane(w, h, blue));
}

/// Writes [cuts] one under the other and returns where each one begins.
List<int> _writePage(String path, List<Plane> cuts, {required bool inverted}) {
  final width = cuts.fold(0, (w, c) => math.max(w, c.width)) + 2 * _margin;
  final height = cuts.fold(_gap, (h, c) => h + c.height + _gap);
  final header = 'P5\n$width $height\n255\n'.codeUnits;
  final bytes = Uint8List(header.length + width * height)
    ..fillRange(0, header.length + width * height, 255)
    ..setAll(0, header);
  final tops = <int>[];
  var y = _gap;
  for (final cut in cuts) {
    tops.add(y - _gap ~/ 2);
    for (var row = 0; row < cut.height; row++) {
      final to = header.length + (y + row) * width + _margin;
      final from = row * cut.width;
      for (var x = 0; x < cut.width; x++) {
        final v = cut.bytes[from + x];
        bytes[to + x] = inverted ? 255 - v : v;
      }
    }
    y += cut.height + _gap;
  }
  File(path).writeAsBytesSync(bytes);
  return tops;
}

// --- ML Kit ------------------------------------------------------------------

Future<PhotoLines> _withMlKit(String path, String folder) async {
  final turns = await Isolate.run(() => _writeTurned(path, folder));
  if (turns == null) throw const UnreadablePhoto();
  final lines = <ReadLine>[];
  for (final turn in turns.pictures) {
    final found = await recognizeCornersOnDevice(turn.path);
    for (final line in found) {
      final read = lineFromCorners(line, turn: turn.quarters, scale: turns.scale,
          width: turns.width, height: turns.height);
      if (read != null) lines.add(read);
    }
  }
  return PhotoLines(
    width: turns.width,
    height: turns.height,
    edges: turns.edges,
    lines: mergeLines(lines),
  );
}

typedef _Turned = ({
  int width,
  int height,
  double scale,
  List<({String path, int quarters})> pictures,
  List<PhotoEdge> edges,
});

/// The photo as it is and turned a quarter to the left and to the right.
_Turned? _writeTurned(String path, String folder) {
  final photo = decodeUpright(path);
  if (photo == null) return null;
  final longest = math.max(photo.width, photo.height);
  final scale = math.min(1.0, 4000 / longest);
  final small = scale == 1
      ? photo
      : img.copyResize(photo,
          width: (photo.width * scale).round(),
          interpolation: img.Interpolation.average);
  small.exif = img.ExifData();
  final pictures = <({String path, int quarters})>[];
  for (final quarters in const [0, 1, 3]) {
    final out = p.join(folder, 'turned$quarters.jpg');
    // copyRotate turns clockwise; print running down the photo has to go left.
    final turned =
        quarters == 0 ? small : img.copyRotate(small, angle: 360 - 90 * quarters);
    File(out).writeAsBytesSync(img.encodeJpg(turned, quality: 92));
    pictures.add((path: out, quarters: quarters));
  }
  return (
    width: photo.width,
    height: photo.height,
    scale: scale,
    pictures: pictures,
    edges: _edgesOf(photo),
  );
}
