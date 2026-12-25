import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../data/library_repository.dart';
import '../l10n/formats.dart';
import '../l10n/gen/app_localizations.dart';
import 'room_measure.dart';

/// The room backdrop: picking the photo, and the two-point calibration dialog
/// (plan 5 #29).
///
/// A photo of the wall, traced over at true scale, is what turns the physical
/// view from a diagram into something recognisable as *your* room.
///
/// **App-local, permanently.** The published layout document (#47) is geometry
/// only, and a photo of someone's home is exactly the thing that must not ride
/// a share link — the redaction there is structural, and adding a backdrop to
/// the document would be the one change that breaks it.

const _uuid = Uuid();

/// Where backdrops live under the data dir, alongside `covers/` and `photos/`.
const backdropDirName = 'backdrops';

/// Picks an image and stores it as [environmentId]'s backdrop.
///
/// Copied into the data dir rather than referenced, for the same reason as
/// #51's condition photos: a picture picked from the camera roll can be deleted
/// from the roll tomorrow, and a backdrop that evaporates is worse than none.
///
/// Returns the stored relative path, or null if the user backed out.
Future<String?> addRoomBackdrop(
  BuildContext context,
  LibraryRepository repository,
  String environmentId,
) async {
  final XFile? shot;
  try {
    shot = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      // Bigger than a condition photo: this one is traced over, so detail at
      // the edges of the frame is the whole point. Still bounded — a 48 MP
      // original would be decoded on every room open for no benefit.
      maxWidth: 3000,
      maxHeight: 3000,
      imageQuality: 88,
    );
  } on Exception catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).backdropPickFailed('$e'))),
      );
    }
    return null;
  }
  if (shot == null) return null;

  final ext = p.extension(shot.path).replaceFirst('.', '').toLowerCase();
  try {
    return await storeRoomBackdrop(
      repository,
      environmentId,
      await shot.readAsBytes(),
      extension: ext.isEmpty ? 'jpg' : ext,
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).backdropSaveFailed('$e'))),
      );
    }
    return null;
  }
}

/// Keeps [picture] as [environmentId]'s backdrop, in place of the one it had.
/// Returns the stored relative path; throws when it cannot be written.
Future<String> storeRoomBackdrop(
  LibraryRepository repository,
  String environmentId,
  Uint8List picture, {
  String extension = 'jpg',
}) async {
  final relative = p.join(backdropDirName, '${_uuid.v4()}.$extension');
  final dest = File(p.join(repository.dataDir.path, relative));
  await dest.parent.create(recursive: true);
  // `.part` then rename, like every other blob write: a row must never point at
  // a half-copied file, and the startup sweep already clears strays.
  final part = File('${dest.path}.part');
  try {
    await part.writeAsBytes(picture);
    await part.rename(dest.path);
  } catch (_) {
    try {
      if (await part.exists()) await part.delete();
    } catch (_) {
      // Best-effort; the sweep will get it.
    }
    rethrow;
  }

  // The previous photo, so replacing one doesn't leak the old file.
  final previous = (await repository.layout.environment(
    environmentId,
  ))?.backdropPath;
  await repository.layout.updateBackdrop(
    environmentId,
    backdropPath: Value(relative),
    // A new photo invalidates the old calibration: the scale belonged to the
    // *previous* image's pixels, and keeping it would silently draw the room
    // at the wrong size.
    scale: const Value(null),
  );
  if (previous != null && previous != relative) {
    try {
      await File(p.join(repository.dataDir.path, previous)).delete();
    } catch (_) {
      // Already gone, or unreadable — the row is what mattered.
    }
  }
  return relative;
}

/// Removes a room's backdrop, photo and all.
Future<void> removeRoomBackdrop(
  LibraryRepository repository,
  String environmentId,
) async {
  final previous = (await repository.layout.environment(
    environmentId,
  ))?.backdropPath;
  await repository.layout.updateBackdrop(
    environmentId,
    backdropPath: const Value(null),
    scale: const Value(null),
  );
  if (previous == null) return;
  try {
    await File(p.join(repository.dataDir.path, previous)).delete();
  } catch (_) {
    // As above.
  }
}

/// Asks for the two-point calibration.
///
/// Phrased as "how far apart are these two points, and what is that really?"
/// — nobody knows their phone's focal length, but everybody can measure a door.
/// The pixel distance is entered rather than dragged because the canvas already
/// carries pan, zoom, drag-a-book and drag-a-shelf; a fifth gesture would need
/// a mode nobody would find.
class BackdropCalibrationDialog extends StatefulWidget {
  const BackdropCalibrationDialog({
    super.key,
    required this.imageWidth,
    required this.imageHeight,
  });

  final int imageWidth;
  final int imageHeight;

  @override
  State<BackdropCalibrationDialog> createState() =>
      _BackdropCalibrationDialogState();
}

class _BackdropCalibrationDialogState extends State<BackdropCalibrationDialog> {
  // Pre-filled with the photo's full width and a plausible wall, so the common
  // case ("this whole photo is about three metres across") is two taps.
  late final _pixels = TextEditingController(
    text: widget.imageWidth.toString(),
  );
  final _metres = TextEditingController(text: '3.0');

  @override
  void dispose() {
    _pixels.dispose();
    _metres.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return AlertDialog(
      title: Text(l10n.backdropCalibrateTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.backdropCalibrateBody(widget.imageWidth, widget.imageHeight),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pixels,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: l10n.backdropPixelsLabel,
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _metres,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: l10n.backdropMetresLabel,
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(
            BackdropCalibration(
              pixelDistance: parseDecimal(_pixels.text) ?? 0,
              realMetres: parseDecimal(_metres.text) ?? 0,
            ),
          ),
          child: Text(l10n.backdropApply),
        ),
      ],
    );
  }
}

/// The opacity slider and "remove photo", as a small sheet.
class BackdropSettingsSheet extends StatelessWidget {
  const BackdropSettingsSheet({
    super.key,
    required this.repository,
    required this.environmentId,
    required this.opacity,
    required this.onChanged,
  });

  final LibraryRepository repository;
  final String environmentId;
  final double opacity;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.backdropSettingsTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(l10n.backdropSettingsNote),
            Slider(
              value: opacity.clamp(0, 1),
              onChanged: (value) async {
                await repository.layout.updateBackdrop(
                  environmentId,
                  opacity: value,
                );
                onChanged();
              },
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () async {
                  await removeRoomBackdrop(repository, environmentId);
                  onChanged();
                  if (context.mounted) Navigator.of(context).pop();
                },
                icon: const Icon(Icons.delete_outline),
                label: Text(l10n.backdropRemove),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The longest side, in pixels, a backdrop is decoded at. A phone photo is
/// 12 MP (48 MB decoded, held for as long as the room is open); the room draws
/// it a few hundred screen pixels wide, so 2048 is more than it ever shows.
const backdropMaxSide = 2048;

/// A decoded backdrop and the size of the photo it came from. Everything the
/// room stores about the photo — the calibration, the offset — is in the
/// *original's* pixels, so the painter scales by [sourceSize], not by the
/// (possibly smaller) decoded [image].
class DecodedBackdrop {
  const DecodedBackdrop(this.image, this.sourceSize);
  final ui.Image image;
  final Size sourceSize;
}

/// Decodes [bytes] no larger than [maxSide] on its longest side (never
/// upscaled), keeping the original's size alongside.
Future<DecodedBackdrop> decodeBackdrop(
  Uint8List bytes, {
  int maxSide = backdropMaxSide,
}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final w = descriptor.width, h = descriptor.height;
      final longest = w > h ? w : h;
      final shrink = longest > maxSide;
      final codec = await descriptor.instantiateCodec(
        targetWidth: shrink && w >= h ? maxSide : null,
        targetHeight: shrink && h > w ? maxSide : null,
      );
      try {
        final frame = await codec.getNextFrame();
        return DecodedBackdrop(frame.image, Size(w.toDouble(), h.toDouble()));
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}
