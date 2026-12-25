import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../l10n/gen/app_localizations.dart';
import '../shelf/shelf_view.dart';
import '../shelf/spine_style.dart';
import 'cover_thumb.dart';

/// The book's front cover, standing on the board of its page. Tapping it
/// changes it.
class BookJacket extends StatelessWidget {
  const BookJacket({
    super.key,
    required this.book,
    required this.cover,
    required this.height,
    required this.onChangeCover,
  });

  final Book book;
  final File? cover;
  final double height;
  final VoidCallback onChangeCover;

  /// The cover's width at [height], for the page to leave room for it.
  static double widthAt(double height) => height * 2 / 3;

  @override
  Widget build(BuildContext context) => CoverThumb(
        cover: cover,
        version: coverVersionOf(book),
        onTap: onChangeCover,
        width: widthAt(height),
        height: height,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
        placeholder: BlankCover(book: book),
      );
}

/// The front of a book with no cover art: its spine's cloth, with the title.
class BlankCover extends StatelessWidget {
  const BlankCover({super.key, required this.book});

  final Book book;

  @override
  Widget build(BuildContext context) {
    final style = SpineStyle.fromJson(book.spineStyle, title: book.title);
    return MediaQuery.withNoTextScaling(
      child: LayoutBuilder(builder: (context, constraints) {
        // A thumbnail has room for the title and nothing else.
        final small = constraints.maxWidth < 80;
        return Container(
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
                      fontSize: constraints.maxWidth * (small ? 0.16 : 0.1),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              if (!small)
                Text(
                  L10n.of(context).coverNone,
                  style: TextStyle(color: style.textColor, fontSize: 12),
                ),
            ],
          ),
        );
      }),
    );
  }
}
