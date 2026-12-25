/// Getting a photograph ready to be read: turned upright, scaled, and split
/// into the greys a text recogniser sees.
///
/// Everything here is slow (a phone photo is 12 million pixels) and runs in a
/// background isolate; the results are written to files because that is what
/// both recognisers take.
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

/// Above this a picture is refused instead of decoded: four bytes a pixel would
/// not fit in memory.
const _mostPixels = 150 * 1000 * 1000;

/// Which colour of the picture to look at. Yellow letters on red vanish in an
/// ordinary greyscale and stand out in the green channel; no single one of the
/// three is best, so `tesseract` is shown all of them.
enum CoverChannel { red, green, blue }

/// One version of a picture, written to [path].
class PreparedPicture {
  const PreparedPicture(this.path, this.scale);

  final String path;

  /// Prepared pixels per original pixel (of the upright picture).
  final double scale;
}

/// Writes one greyscale file per entry of [versions] (channel, longest side)
/// into [folder]. An unreadable picture gives an empty list.
Future<List<PreparedPicture>> prepareChannels(
  String path,
  String folder,
  List<(CoverChannel, int)> versions,
) =>
    Isolate.run(() {
      final picture = decodeUpright(path);
      if (picture == null) return const [];
      final longest = math.max(picture.width, picture.height);
      return [
        for (final (i, (channel, side)) in versions.indexed)
          _writeChannel(picture, channel, side / longest, p.join(folder, 'cover$i.pgm')),
      ];
    });

/// A smaller upright copy of the picture at [path] in [folder] when it has more
/// than [mostPixels], or null when it can be used as it is. Only the header is
/// read to find out.
Future<PreparedPicture?> shrinkIfHuge(
  String path,
  String folder, {
  int mostPixels = 16 * 1000 * 1000,
  int side = 2400,
}) =>
    Isolate.run(() {
      final bytes = File(path).readAsBytesSync();
      final info = img.findDecoderForData(bytes)?.startDecode(bytes);
      if (info == null || info.width * info.height <= mostPixels) return null;
      final picture = decodeUpright(path);
      if (picture == null) return null;
      final scale = side / math.max(picture.width, picture.height);
      final small = _resize(picture, scale);
      final out = p.join(folder, 'cover.jpg');
      File(out).writeAsBytesSync(img.encodeJpg(small, quality: 92));
      return PreparedPicture(out, scale);
    });

/// The picture at [path], turned the way it was taken, or null when it cannot be
/// read or is too large to hold. Slow: call it in an isolate.
img.Image? decodeUpright(String path) {
  try {
    final bytes = File(path).readAsBytesSync();
    final decoder = img.findDecoderForData(bytes);
    final info = decoder?.startDecode(bytes);
    if (decoder == null || info == null || info.width * info.height > _mostPixels) {
      return null;
    }
    final decoded = decoder.decode(bytes);
    if (decoded == null) return null;
    // A phone stores the picture as the sensor saw it and notes in EXIF which
    // way was up.
    final upright = img.bakeOrientation(decoded);
    return upright.hasPalette || upright.format != img.Format.uint8
        ? upright.convert(format: img.Format.uint8, numChannels: 3)
        : upright;
  } catch (_) {
    return null;
  }
}

img.Image _resize(img.Image picture, double scale) => img.copyResize(
      picture,
      width: math.max(1, (picture.width * scale).round()),
      height: math.max(1, (picture.height * scale).round()),
      interpolation: scale < 1 ? img.Interpolation.average : img.Interpolation.cubic,
    );

PreparedPicture _writeChannel(
    img.Image picture, CoverChannel channel, double scale, String out) {
  final small = _resize(picture, scale);
  // PGM: a one-line header and the bytes. Nothing to compress or decompress.
  final header = 'P5\n${small.width} ${small.height}\n255\n'.codeUnits;
  final bytes = Uint8List(header.length + small.width * small.height)
    ..setAll(0, header);
  var i = header.length;
  for (final pixel in small) {
    final value = switch (channel) {
      CoverChannel.red => pixel.r,
      CoverChannel.green => pixel.g,
      CoverChannel.blue => pixel.b,
    };
    bytes[i++] = value.toInt();
  }
  File(out).writeAsBytesSync(bytes);
  return PreparedPicture(out, scale);
}
