import 'dart:io';
import 'dart:math' as math;

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../cover_text.dart';
import '../ocr_boxes.dart';

/// The full build's text recogniser: Google's ML Kit, on the phone. The model
/// for Latin letters ships inside the APK, so nothing is downloaded and the
/// picture goes nowhere.
///
/// The mirror of `../cover_ocr_stub.dart`. Android only: the plugin also has an
/// iOS half, but Vellum has no iOS build to have tried it on.
bool get onDeviceOcrAvailable => Platform.isAndroid;

/// The lines of text in the picture at [imagePath], in pixels of the upright
/// picture (ML Kit applies the EXIF rotation itself).
Future<List<OcrLine>> recognizeOnDevice(String imagePath) async =>
    uprightLines(await recognizeCornersOnDevice(imagePath));

/// The same lines with their corners, which say which way each one runs: on a
/// shelf most run sideways, and that is worth knowing.
Future<List<CorneredLine>> recognizeCornersOnDevice(String imagePath) async {
  final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
  try {
    final result = await recognizer.processImage(InputImage.fromFilePath(imagePath));
    return [
      for (final block in result.blocks)
        for (final line in block.lines)
          if (line.cornerPoints.length == 4)
            (
              text: line.text,
              corners: [
                for (final c in line.cornerPoints)
                  math.Point(c.x.toDouble(), c.y.toDouble()),
              ],
              confidence: line.confidence,
            ),
    ];
  } finally {
    await recognizer.close();
  }
}
