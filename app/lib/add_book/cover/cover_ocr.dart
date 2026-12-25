/// Which on-device text recogniser this build has, if any.
///
/// **`tool/flavour.sh` rewrites the export line below and nothing else**, the
/// same switch as `lib/reader/translate/on_device.dart` and for the same
/// reason: ML Kit is closed source, and a dependency that is listed is one that
/// ships. Import this file, never the two sides directly.
library;

export 'proprietary/cover_ocr_mlkit.dart';
