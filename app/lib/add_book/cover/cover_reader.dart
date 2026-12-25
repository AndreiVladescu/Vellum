/// Reading the text off a photograph of a book, with whatever this device has.
///
/// - Android, full flavour: ML Kit, inside the app (`cover_ocr.dart`).
/// - A desktop, either flavour: the `tesseract` program, if it is installed.
/// - Otherwise nothing, and [coverReaderAvailable] says so beforehand.
///
/// Nothing is ever sent anywhere. Give the lines to [readCoverText] to get a
/// title and an author out of them.
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import 'cover_ocr.dart';
import 'cover_picture.dart';
import 'cover_text.dart';
import 'tesseract_reader.dart';

export 'cover_text.dart' show CoverText, OcrLine, readCoverText;

final _tesseract = TesseractReader();

bool get _isDesktop => Platform.isLinux || Platform.isMacOS || Platform.isWindows;

/// Whether [readPicture] can read anything here. On a desktop this asks
/// `tesseract` for its languages, once; while it is missing it is asked again,
/// so installing it does not take a restart.
Future<bool> coverReaderAvailable() async =>
    onDeviceOcrAvailable || (_isDesktop && await _tesseract.available());

/// The lines of text in the picture at [path], top to bottom, with boxes in
/// pixels of the upright picture.
///
/// Empty when there is no text, no reader, or no way to decode the picture:
/// for whoever is holding the book it is all the same, "nothing could be read".
Future<List<OcrLine>> readPicture(String path) async {
  try {
    if (onDeviceOcrAvailable) return await _readOnDevice(path);
    if (_isDesktop) return await _tesseract.read(path);
  } catch (e) {
    // A plugin or a program that fails reads nothing; the log says why.
    debugPrint('Cover not read: $e');
  }
  return const [];
}

/// The words on each of [pages] as `tesseract` reads them; for pictures the
/// caller has prepared. See [TesseractReader.readPages].
Future<List<List<OcrLine>>> readPages(List<String> pages) =>
    _tesseract.readPages(pages);

Future<List<OcrLine>> _readOnDevice(String path) async {
  final folder = await Directory.systemTemp.createTemp('vellum-cover');
  try {
    // ML Kit loads the picture whole, four bytes a pixel: fine for 12
    // megapixels, the end of the app for 100.
    final small = await shrinkIfHuge(path, folder.path);
    final lines = await recognizeOnDevice(small?.path ?? path);
    final scale = small?.scale ?? 1;
    return joinRows([
      for (final l in lines)
        OcrLine(
          l.text,
          left: l.left / scale,
          top: l.top / scale,
          width: l.width / scale,
          height: l.height / scale,
          confidence: l.confidence,
        ),
    ]);
  } finally {
    await folder.delete(recursive: true);
  }
}
