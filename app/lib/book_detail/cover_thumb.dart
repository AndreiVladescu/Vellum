import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../l10n/gen/app_localizations.dart';
import '../shelf/cover_image.dart';
import '../shelf/shelf_view.dart' show spineDecodeHeight;

/// The book's cover: shows the image and, on hover (desktop), reveals a
/// "Change cover" overlay. Tapping picks a new image — the same mechanic as the
/// server console. A cover-less book shows a clickable "No cover" placeholder.
class CoverThumb extends StatefulWidget {
  const CoverThumb({
    super.key,
    required this.cover,
    required this.onTap,
    this.width = 110,
    this.height = 162,
    this.borderRadius = const BorderRadius.all(Radius.circular(8)),
    this.placeholder,
    this.version,
  });

  final File? cover;
  final VoidCallback onTap;
  final double width;
  final double height;
  final BorderRadius borderRadius;

  /// Shown when there is no cover, in place of the plain "No cover" box.
  final Widget? placeholder;

  /// See [CoverImage.version].
  final Object? version;

  @override
  State<CoverThumb> createState() => CoverThumbState();
}

class CoverThumbState extends State<CoverThumb> {
  bool _hover = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cover = widget.cover;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // Touch platforms never hover, so the "Change cover" overlay would never
    // appear — show a persistent edit badge instead so it's discoverable.
    final isTouch =
        theme.platform == TargetPlatform.android ||
        theme.platform == TargetPlatform.iOS ||
        theme.platform == TargetPlatform.fuchsia;
    final placeholder = widget.placeholder ?? Container(
      color: theme.colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: Text(L10n.of(context).coverNone, style: theme.textTheme.bodySmall),
    );
    return Semantics(
      label: L10n.of(context).coverChange,
      button: true,
      onTap: widget.onTap,
      excludeSemantics: true,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        // InkWell, not GestureDetector: this is a button, and a
        // GestureDetector is unreachable by keyboard (plan 5 #42). It also
        // brings the click cursor and Enter/Space activation with it.
        child: InkWell(
          onTap: widget.onTap,
          // The cover hides the InkWell's own focus colour, so the overlay is
          // also what shows a keyboard user where they are.
          onFocusChange: (focused) => setState(() => _focused = focused),
          borderRadius: widget.borderRadius,
          child: ClipRRect(
            borderRadius: widget.borderRadius,
            child: SizedBox(
              width: widget.width,
              height: widget.height,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (cover != null)
                    Image(
                      image: CoverImage(
                        cover,
                        height: spineDecodeHeight(widget.height * dpr),
                        version: widget.version,
                      ),
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => placeholder,
                    )
                  else
                    placeholder,
                  AnimatedOpacity(
                    opacity: _hover || _focused ? 1 : 0,
                    duration: const Duration(milliseconds: 120),
                    child: Container(
                      color: Colors.black54,
                      alignment: Alignment.center,
                      child: Text(
                        L10n.of(context).coverChangeOverlay,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 13),
                      ),
                    ),
                  ),
                  if (isTouch)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: const BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.edit,
                          size: 15,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
