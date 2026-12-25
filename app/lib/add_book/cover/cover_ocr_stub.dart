import 'cover_text.dart';
import 'ocr_boxes.dart';

/// The free build's answer about reading a picture on the device: it cannot.
///
/// The mirror of `proprietary/cover_ocr_mlkit.dart`; `tool/flavour.sh` chooses
/// between them. On a desktop `cover_reader.dart` still has `tesseract`, which
/// is free software, so there the free build loses nothing.
bool get onDeviceOcrAvailable => false;

/// Never called while [onDeviceOcrAvailable] is false; it throws so that a
/// caller who forgets to ask finds out here.
Future<List<OcrLine>> recognizeOnDevice(String imagePath) =>
    throw UnsupportedError('this build has no on-device text recognition');

/// As [recognizeOnDevice].
Future<List<CorneredLine>> recognizeCornersOnDevice(String imagePath) =>
    throw UnsupportedError('this build has no on-device text recognition');
