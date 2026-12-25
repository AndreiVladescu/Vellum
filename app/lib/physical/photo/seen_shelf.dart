/// What a photograph of a bookcase shows: its shelves, and on each the books
/// from left to right.
///
/// Two things produce one, `shelf_reader.dart` on the device and
/// `shelf_model.dart` from a model that can see, and two things use it: checking
/// a shelf against the library, and drawing a room. It is pure Dart, and says
/// nothing about the library; `spine_match.dart` does that.
library;

import 'dart:math' as math;

/// A rectangle in pixels of the upright photo, y downwards.
class PhotoBox {
  const PhotoBox(this.left, this.top, this.right, this.bottom);

  final double left, top, right, bottom;

  double get width => right - left;
  double get height => bottom - top;
  double get centerX => (left + right) / 2;
  double get centerY => (top + bottom) / 2;

  PhotoBox union(PhotoBox o) => PhotoBox(
        math.min(left, o.left),
        math.min(top, o.top),
        math.max(right, o.right),
        math.max(bottom, o.bottom),
      );

  @override
  String toString() => '[${left.round()},${top.round()} '
      '${right.round()},${bottom.round()}]';
}

/// One attempt at reading a line of print.
class LineReading {
  const LineReading(this.words, this.confidence, {this.upwards = false});

  /// In the order printed, each with how sure the recogniser was, 0 to 1.
  final List<(String, double)> words;
  String get text => words.map((w) => w.$1).join(' ');

  /// Of the whole line, 0 to 1.
  final double confidence;

  /// Whether it was read running up the photo instead of down.
  final bool upwards;

  /// How much there is to believe: long and sure beats short and sure.
  double get worth =>
      confidence *
      math.sqrt(_plain(text).length);

  /// Letters in words that are probably words.
  int get clearLetters {
    var sum = 0;
    for (final (word, sure) in words) {
      final letters = _plain(word);
      if (letters.length >= 3 && sure >= 0.7) sum += letters.length;
    }
    return sum;
  }

  static String _plain(String word) =>
      word.replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

  /// Null when none of [words] says anything.
  static LineReading? of(List<(String, double)> words, {bool upwards = false}) {
    final sound = [
      for (final w in words)
        if (w.$1.contains(RegExp(r'[\p{L}\p{N}]', unicode: true))) w,
    ];
    if (sound.isEmpty) return null;
    var letters = 0, sum = 0.0;
    for (final (word, sure) in sound) {
      letters += word.length;
      sum += word.length * sure;
    }
    return LineReading(sound, sum / letters, upwards: upwards);
  }

  /// Several lines, read one after the other.
  static LineReading join(List<LineReading> parts) =>
      LineReading.of([for (final p in parts) ...p.words])!;
}

enum SeenPose {
  upright,

  /// Standing at a slant against its neighbours. Drawn upright: a room only
  /// knows books that stand and books that lie.
  leaning,
  flat,
}

/// One book as the photo shows it.
class SeenBook {
  const SeenBook({
    required this.box,
    this.pose = SeenPose.upright,
    this.readings = const [],
    this.text = '',
    this.title = '',
    this.author = '',
    this.parts = const [],
  });

  final PhotoBox box;
  final SeenPose pose;

  /// Every version of the words on the spine. A recogniser asked several times
  /// gives several answers, and the right one is rarely right throughout.
  final List<LineReading> readings;

  /// The most convincing reading, for showing to a person.
  final String text;

  /// What the source takes the title and author to be; empty when it did not
  /// say. Only a model does.
  final String title;
  final String author;

  /// Its lines of print, each as if it were a book of its own, when there are
  /// several. Lines are put together by guesswork, and what they say may show
  /// that two books were taken for one.
  final List<SeenBook> parts;

  /// Whether enough of it was read to show the words to a person, or to search
  /// for them. Below that they are bits of letters.
  bool get isReadable {
    if (title.isNotEmpty) return true;
    if (readings.isEmpty) return text.length > 3;
    return readings.first.clearLetters >= 5;
  }

  /// What to call it in a list.
  String get label => title.isEmpty
      ? text
      : author.isEmpty
          ? title
          : '$title · $author';
}

/// Something on a shelf that is not a book.
class SeenOrnament {
  const SeenOrnament({required this.kind, required this.box});

  /// A name as the source gave it, matched against `PropKind` when a room is
  /// made. An unknown one is left out.
  final String kind;
  final PhotoBox box;
}

/// One plank and what stands on it.
class SeenShelf {
  const SeenShelf({
    required this.box,
    required this.books,
    this.ornaments = const [],
    this.dividers = const [],
  });

  /// From the left end of the plank to the right, and from the top of the
  /// space above it down to the plank.
  final PhotoBox box;

  /// Left to right; the books of a stack from the bottom up, at the place of
  /// the stack.
  final List<SeenBook> books;
  final List<SeenOrnament> ornaments;

  /// Where uprights divide the shelf, as x in the photo.
  final List<double> dividers;
}

/// Who read the picture.
enum SeenBy { device, model }

class SeenPhoto {
  const SeenPhoto({
    required this.width,
    required this.height,
    required this.shelves,
    required this.by,
    this.around = const [],
  });

  /// Of the upright photo, in pixels.
  final int width;
  final int height;

  /// Top to bottom.
  final List<SeenShelf> shelves;
  final SeenBy by;

  /// What stands or hangs around the bookcase: a lamp, a picture on the wall.
  /// Only a model names any.
  final List<SeenOrnament> around;

  List<SeenBook> get books => [for (final s in shelves) ...s.books];

  bool get isEmpty => shelves.every((s) => s.books.isEmpty);
}
