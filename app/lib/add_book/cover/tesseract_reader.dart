/// Reading a picture with the `tesseract` program, where somebody has it
/// installed: the desktop's counterpart to ML Kit, and the free flavour's.
///
/// Tesseract is made for scanned pages, and a cover is not one: coloured type
/// over a photograph, at any size. So the picture is read three times — another
/// colour channel at another size each — and the best reading of every word is
/// kept. On 49 real covers one reading found 56% of the words in titles and
/// authors' names, the three together 77%.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import 'cover_picture.dart';
import 'cover_text.dart';
import 'cover_words.dart';

/// Runs a program with a list of arguments (never a shell line) and gives up
/// after [timeout] with a `TimeoutException`. Injectable for the tests.
typedef TesseractRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  required Duration timeout,
});

Future<ProcessResult> _run(
  String executable,
  List<String> arguments, {
  required Duration timeout,
}) async {
  final process = await Process.start(
    executable,
    arguments,
    // Three of them run side by side; one thread each is faster in total.
    environment: const {'OMP_THREAD_LIMIT': '1'},
  );
  const text = Utf8Decoder(allowMalformed: true);
  try {
    final (out, err, code) = await (
      process.stdout.transform(text).join(),
      process.stderr.transform(text).join(),
      process.exitCode,
    ).wait.timeout(timeout);
    return ProcessResult(process.pid, code, out, err);
  } finally {
    // Nothing to kill when it has ended; a hung one must not stay behind.
    process.kill(ProcessSignal.sigkill);
  }
}

class TesseractReader {
  TesseractReader({TesseractRunner? runner, List<String>? executables})
      : _runner = runner ?? _run,
        _executables = executables ?? _usualPlaces();

  final TesseractRunner _runner;
  final List<String> _executables;

  /// The program that answered and the languages it has, or null when there is
  /// none. Remembered once found; asked again while it is not, so installing it
  /// does not need a restart.
  ({String executable, List<String> languages})? _found;

  /// Languages worth asking for, most useful first. Every extra one costs
  /// time, so only the first few that are installed are used.
  static const _languages = [
    'eng', 'ron', 'fra', 'deu', 'spa', 'ita', 'hun', 'por', 'pol', 'nld', //
  ];
  static const _mostLanguages = 4;

  /// The three readings: which channel, and how long the longest side is.
  static const _versions = [
    (CoverChannel.green, 700),
    (CoverChannel.blue, 1000),
    (CoverChannel.red, 1600),
  ];

  /// The PATH first. The Windows installer does not add itself to it, and a Mac
  /// app started from the Dock does not see Homebrew's part of it.
  static List<String> _usualPlaces() {
    final env = Platform.environment;
    return [
      'tesseract',
      if (Platform.isMacOS) ...[
        '/opt/homebrew/bin/tesseract',
        '/usr/local/bin/tesseract',
        '/opt/local/bin/tesseract',
      ],
      if (Platform.isWindows) ...[
        for (final root in [
          env['ProgramFiles'],
          env['ProgramFiles(x86)'],
          if (env['LOCALAPPDATA'] case final local?) p.join(local, 'Programs'),
        ])
          if (root != null) p.join(root, 'Tesseract-OCR', 'tesseract.exe'),
      ],
    ];
  }

  Future<bool> available() async => await _find() != null;

  Future<({String executable, List<String> languages})?> _find() async {
    if (_found != null) return _found;
    for (final executable in _executables) {
      try {
        final result = await _runner(executable, const ['--list-langs'],
            timeout: const Duration(seconds: 10));
        // Tesseract 3 printed the list on the error stream.
        final installed = '${result.stdout}\n${result.stderr}'
            .split('\n')
            .map((line) => line.trim())
            .toSet();
        final languages =
            _languages.where(installed.contains).take(_mostLanguages).toList();
        if (result.exitCode != 0 || languages.isEmpty) continue;
        return _found = (executable: executable, languages: languages);
      } catch (_) {
        // Not there, or not usable: try the next place.
      }
    }
    return null;
  }

  /// The lines in the picture at [path], in pixels of the upright picture.
  /// Empty when it cannot be read, or there is no tesseract.
  Future<List<OcrLine>> read(String path) async {
    final found = await _find();
    if (found == null) return const [];
    final folder = await Directory.systemTemp.createTemp('vellum-cover');
    try {
      final pictures = await prepareChannels(path, folder.path, _versions);
      final readings = await Future.wait([
        for (final picture in pictures) _readOne(found, picture),
      ]);
      return joinRows(mergeReadings(readings));
    } finally {
      try {
        await folder.delete(recursive: true);
      } catch (_) {
        // Windows may still hold a file for a moment; it is in the temp folder.
      }
    }
  }

  /// The words on each of [pages], pictures that are already dark letters on
  /// white with one line of text under the other (a shelf's spines, cut out and
  /// stacked by `shelf_reader.dart`). A few at a time: a photo of a bookcase
  /// makes dozens.
  Future<List<List<OcrLine>>> readPages(List<String> pages) async {
    final found = await _find();
    if (found == null) return [for (final _ in pages) const []];
    final out = List<List<OcrLine>>.filled(pages.length, const []);
    var next = 0;
    Future<void> work() async {
      while (next < pages.length) {
        final i = next++;
        out[i] = await _readOne(found, PreparedPicture(pages[i], 1));
      }
    }

    final workers = math.min(6, math.max(1, Platform.numberOfProcessors ~/ 2));
    await Future.wait([for (var i = 0; i < workers; i++) work()]);
    return out;
  }

  Future<List<OcrLine>> _readOne(
    ({String executable, List<String> languages}) found,
    PreparedPicture picture,
  ) async {
    try {
      final result = await _runner(
        found.executable,
        [
          picture.path, 'stdout', //
          '-l', found.languages.join('+'),
          // "Sparse text": find words anywhere, expect no columns or pages.
          '--psm', '11',
          'tsv',
        ],
        timeout: const Duration(seconds: 30),
      );
      if (result.exitCode != 0) return const [];
      return parseTesseractTsv('${result.stdout}', scale: picture.scale);
    } catch (_) {
      // One failed or slow reading leaves the other two.
      return const [];
    }
  }
}

/// The words in tesseract's TSV output, with boxes divided by [scale].
List<OcrLine> parseTesseractTsv(String tsv, {double scale = 1}) {
  final words = <OcrLine>[];
  for (final line in const LineSplitter().convert(tsv)) {
    // level page block par line word left top width height conf text
    final cells = line.split('\t');
    if (cells.length < 12 || cells[0] != '5') continue;
    final numbers = [for (final c in cells.sublist(6, 11)) double.tryParse(c)];
    if (numbers.contains(null)) continue;
    final text = cells.sublist(11).join(' ').trim();
    final confidence = numbers[4]! / 100;
    if (text.isEmpty || confidence < 0.3) continue;
    words.add(OcrLine(
      text,
      left: numbers[0]! / scale,
      top: numbers[1]! / scale,
      width: numbers[2]! / scale,
      height: numbers[3]! / scale,
      confidence: confidence,
    ));
  }
  return words;
}

/// One set of words out of several readings of the same picture: where two
/// overlap the more convincing one stays, and a word that was read twice alike
/// is trusted more.
List<OcrLine> mergeReadings(List<List<OcrLine>> readings) {
  double worth(OcrLine w) =>
      w.confidence! * math.sqrt(math.min(12, w.text.length));
  final words = [for (final reading in readings) ...reading]
    ..sort((a, b) => worth(b).compareTo(worth(a)));

  final kept = <OcrLine>[];
  final seen = <int>[];
  for (final word in words) {
    final at = kept.indexWhere((k) => _overlap(k, word) > 0.4);
    if (at < 0) {
      kept.add(word);
      seen.add(1);
    } else if (foldText(kept[at].text) == foldText(word.text)) {
      seen[at]++;
    }
  }
  return [
    for (final (i, word) in kept.indexed)
      if (readings.length < 2 || seen[i] > 1 || _believable(word))
        OcrLine(
          word.text,
          left: word.left,
          top: word.top,
          width: word.width,
          height: word.height,
          confidence: readings.length < 2
              ? word.confidence
              : seen[i] > 1
                  ? math.min(1, word.confidence! + 0.1 * seen[i])
                  : word.confidence! * 0.85,
        ),
  ];
}

/// Whether a word only one reading saw is likely to be there. Most of what is
/// not is a letter or two at half confidence.
bool _believable(OcrLine word) {
  final letters = word.text.replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '').length;
  return letters > 0 && word.confidence! >= (letters < 3 ? 0.75 : 0.5);
}

/// How much of the smaller box the two share, 0 to 1.
double _overlap(OcrLine a, OcrLine b) {
  final width = math.min(a.right, b.right) - math.max(a.left, b.left);
  final height = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
  if (width <= 0 || height <= 0) return 0;
  return width * height / math.min(a.width * a.height, b.width * b.height);
}
