/// The pieces both photo pages are built from: a cut-out of the photo, and the
/// sheet that picks one book.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../data/database.dart';
import '../../data/library_repository.dart';
import '../../data/title_match.dart' show foldAccents;
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/page_insets.dart';
import 'seen_shelf.dart';

/// The photo for the screen: upright, and no larger than needed to make out a
/// spine in it.
Future<ui.Image> loadShelfPhoto(String path) async {
  final bytes = await File(path).readAsBytes();
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final codec = await ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (w, h) {
      final scale = math.min(1.0, 2400 / math.max(w, h));
      return ui.TargetImageSize(
        width: math.max(1, (w * scale).round()),
        height: math.max(1, (h * scale).round()),
      );
    },
  );
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

/// The part of the photo around one book. Standing spines are laid on their
/// side, the way their titles read, because that is how they fit in a list.
class PhotoCrop extends StatelessWidget {
  const PhotoCrop({
    super.key,
    required this.image,
    required this.photo,
    required this.book,
    this.height = 44,
  });

  final ui.Image image;
  final SeenPhoto photo;
  final SeenBook book;
  final double height;

  @override
  Widget build(BuildContext context) {
    final upwards = book.readings.isNotEmpty && book.readings.first.upwards;
    final turns = book.pose == SeenPose.flat || book.box.width > book.box.height
        ? 0
        : upwards
            ? 1
            : -1;
    return Semantics(
      image: true,
      label: L10n.of(context).shelfPhotoCrop(book.label),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: CustomPaint(
          size: Size(double.infinity, height),
          painter: _CropPainter(
            image,
            _source(),
            turns,
            Theme.of(context).colorScheme.surfaceContainerHighest,
          ),
        ),
      ),
    );
  }

  Rect _source() {
    final sx = image.width / photo.width, sy = image.height / photo.height;
    final b = book.box;
    // A little of what is around it, to find the spine on the shelf by.
    final room = 0.35 * math.min(b.width, b.height) + 4;
    return Rect.fromLTRB(
      math.max(0, b.left - room) * sx,
      math.max(0, b.top - room) * sy,
      math.min(photo.width.toDouble(), b.right + room) * sx,
      math.min(photo.height.toDouble(), b.bottom + room) * sy,
    );
  }
}

class _CropPainter extends CustomPainter {
  const _CropPainter(this.image, this.source, this.turns, this.behind);

  final ui.Image image;
  final Rect source;
  final int turns;
  final Color behind;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = behind);
    final along = turns == 0 ? source.size : source.size.flipped;
    if (along.isEmpty) return;
    final scale =
        math.min(size.width / along.width, size.height / along.height);
    final width = source.width * scale, height = source.height * scale;
    canvas
      ..save()
      ..translate(along.width * scale / 2, size.height / 2)
      ..rotate(turns * math.pi / 2)
      ..drawImageRect(
        image,
        source,
        Rect.fromCenter(center: Offset.zero, width: width, height: height),
        Paint()..filterQuality = FilterQuality.medium,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_CropPainter old) =>
      old.image != image ||
      old.source != source ||
      old.turns != turns ||
      old.behind != behind;
}

/// The photo with a frame around every book, in the colour [colorOf] gives it.
class FramedPhoto extends StatelessWidget {
  const FramedPhoto({
    super.key,
    required this.image,
    required this.photo,
    required this.colorOf,
  });

  final ui.Image image;
  final SeenPhoto photo;
  final Color? Function(SeenBook book) colorOf;

  @override
  Widget build(BuildContext context) => AspectRatio(
        aspectRatio: image.width / image.height,
        child: CustomPaint(
          painter: _FramePainter(image, photo, {
            for (final b in photo.books)
              b: ?colorOf(b),
          }),
        ),
      );
}

class _FramePainter extends CustomPainter {
  _FramePainter(this.image, this.photo, this.frames);

  final ui.Image image;
  final SeenPhoto photo;
  final Map<SeenBook, Color> frames;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
    final sx = size.width / photo.width, sy = size.height / photo.height;
    for (final MapEntry(key: book, value: color) in frames.entries) {
      final b = book.box;
      canvas.drawRect(
        Rect.fromLTRB(b.left * sx, b.top * sy, b.right * sx, b.bottom * sy),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_FramePainter old) =>
      old.image != image ||
      old.photo != photo ||
      old.frames.length != frames.length ||
      frames.entries.any((e) => old.frames[e.key] != e.value);
}

/// Asks for one book of the library.
Future<Book?> pickOneBook(BuildContext context, LibraryRepository repository) =>
    showModalBottomSheet<Book>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _OneBookPicker(repository: repository),
    );

class _OneBookPicker extends StatefulWidget {
  const _OneBookPicker({required this.repository});

  final LibraryRepository repository;

  @override
  State<_OneBookPicker> createState() => _OneBookPickerState();
}

class _OneBookPickerState extends State<_OneBookPicker> {
  late final _books = widget.repository.watchAllBooks();
  late final _authors = widget.repository.watchAuthorsByBook();
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: sheetBottomInset(context)),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.shelfPhotoPickTitle,
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  TextField(
                    autofocus: true,
                    onChanged: (v) => setState(() => _query = foldAccents(v.trim())),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: l10n.shelfPhotoSearch,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: StreamBuilder(
                stream: _authors,
                builder: (context, authors) => StreamBuilder(
                  stream: _books,
                  builder: (context, books) {
                    final by = authors.data ?? const <String, List<String>>{};
                    final shown = [
                      for (final b in books.data ?? const <Book>[])
                        if (_query.isEmpty ||
                            foldAccents('${b.title} ${by[b.id]?.join(' ')}')
                                .contains(_query))
                          b,
                    ];
                    return ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, i) => ListTile(
                        title: Text(shown[i].title),
                        subtitle: switch (by[shown[i].id]) {
                          final names? when names.isNotEmpty =>
                            Text(names.join(', ')),
                          _ => null,
                        },
                        onTap: () => Navigator.of(context).pop(shown[i]),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
