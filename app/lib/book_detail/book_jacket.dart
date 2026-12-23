import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../l10n/gen/app_localizations.dart';
import '../settings/app_settings.dart';
import '../settings/appearance.dart';
import '../settings/spine_art.dart';
import '../shelf/shelf_view.dart';
import '../shelf/spine_style.dart';
import 'cover_thumb.dart';

/// The book as one object: its spine and its front cover joined at the hinge,
/// the way a jacket looks laid open. Tapping the cover changes it.
///
/// The spine is the one from the shelf, enlarged, so the book is recognisably
/// the one that was tapped.
class BookJacket extends StatelessWidget {
  const BookJacket({
    super.key,
    required this.book,
    required this.cover,
    required this.height,
    required this.onChangeCover,
    this.settings,
  });

  final Book book;
  final File? cover;
  final double height;
  final VoidCallback onChangeCover;

  /// For the shelf's own preferences about spines; defaults without.
  final AppSettingsStore? settings;

  /// How tall a book is on the shelf (`_bookAreaHeight` in shelf_view.dart),
  /// which spine widths and the title's size are relative to.
  static const _shelfHeight = 175.0;

  /// How many times larger than on the shelf the book is drawn.
  static double _zoom(double height) => height / _shelfHeight;

  static SpineStyle _styleOf(Book book) =>
      SpineStyle.fromJson(book.spineStyle, title: book.title);

  static double _spineWidth(Book book, double height, SpineTypography type) =>
      (_styleOf(book).width * type.clampedWidth * _zoom(height))
          // A very thick book would otherwise be mostly spine.
          .clamp(0, height * 0.4);

  /// The whole jacket's width at [height], for the page to leave room for it.
  static double widthAt(Book book, double height, AppSettingsStore? settings) =>
      _spineWidth(book, height,
          settings?.spineTypography ?? SpineTypography.normal) +
      height * 2 / 3;

  @override
  Widget build(BuildContext context) {
    final style = _styleOf(book);
    final type = settings?.spineTypography ?? SpineTypography.normal;
    final spine = _spineWidth(book, height, type);
    return SizedBox(
      width: widthAt(book, height, settings),
      height: height,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            // A little wider than it looks: the spine rounds both top corners,
            // and the cover over it hides the right one, so the two join.
            width: spine + 3,
            // It repeats the title beside it, so it is silent for a screen
            // reader and keeps its size like the picture it is.
            child: ExcludeSemantics(
              child: MediaQuery.withNoTextScaling(
                child: SpineFace(
                  book: book,
                  coverFile: cover,
                  style: style,
                  spineArt: settings?.spineArt ?? SpineArt.coverSlice,
                  titleScale: type.clampedTitle * _zoom(height),
                ),
              ),
            ),
          ),
          Positioned(
            left: spine,
            top: 0,
            right: 0,
            bottom: 0,
            child: CoverThumb(
              cover: cover,
              version: coverVersionOf(book),
              onTap: onChangeCover,
              width: height * 2 / 3,
              height: height,
              borderRadius:
                  const BorderRadius.only(topRight: Radius.circular(3)),
              placeholder: _BlankCover(book: book, style: style),
            ),
          ),
          // The shade in the hinge.
          Positioned(
            left: spine,
            top: 0,
            bottom: 0,
            width: 9,
            child: const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Color(0x99000000), Color(0x00000000)],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The front of a book with no cover art: its spine's cloth, with the title.
class _BlankCover extends StatelessWidget {
  const _BlankCover({required this.book, required this.style});

  final Book book;
  final SpineStyle style;

  @override
  Widget build(BuildContext context) {
    return MediaQuery.withNoTextScaling(
      child: LayoutBuilder(
        builder: (context, constraints) => Container(
          color: Color.lerp(style.color, Colors.black, 0.08),
          padding: EdgeInsets.all(constraints.maxWidth * 0.1),
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: Text(
                    book.title,
                    textAlign: TextAlign.center,
                    maxLines: 5,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: style.textColor,
                      fontSize: constraints.maxWidth * 0.1,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              Text(
                L10n.of(context).coverNone,
                style: TextStyle(color: style.textColor, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
