import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/library_repository.dart';
import '../l10n/gen/app_localizations.dart';
import '../l10n/labels.dart';
import '../reader/annotations/annotations_panel.dart';
import '../reader/annotations/markdown_export.dart';
import 'detail_parts.dart';

/// The reading record for this book (plan 5 #22): its first few highlights,
/// notes and bookmarks, and a button for the rest.
///
/// Entries are not tappable: the page has nowhere to jump to, so a tap would
/// promise something it can't do.
class AnnotationsSection extends StatelessWidget {
  const AnnotationsSection({
    super.key,
    required this.book,
    required this.repository,
    required this.annotations,
  });

  final Book book;
  final LibraryRepository repository;

  /// Never empty: without any, the page leaves the section out.
  final List<Annotation> annotations;

  /// How many are shown here. The page scrolls as a whole, and a reader with a
  /// hundred highlights would otherwise push everything else off it.
  static const _shown = 3;

  Future<void> _copyAll(BuildContext context) async {
    final l10n = L10n.of(context);
    await Clipboard.setData(ClipboardData(
      text: MarkdownExport.forBook(
        l10n: l10n,
        book: book,
        annotations: annotations,
      ),
    ));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.annotationsCopied)),
    );
  }

  void _openAll(BuildContext context) => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheetContext) => SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.7,
          child: AnnotationsPanel(book: book, store: repository.annotations),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child:
                  SectionHeading(l10n.annotationsCount(annotations.length)),
            ),
            IconButton(
              icon: const Icon(Icons.copy_all_outlined, size: 20),
              tooltip: l10n.annotationsCopyTooltip,
              onPressed: () => _copyAll(context),
            ),
          ],
        ),
        for (final (i, annotation) in annotations.take(_shown).indexed) ...[
          if (i > 0) const Divider(height: 1),
          _Entry(annotation: annotation, store: repository.annotations),
        ],
        if (annotations.length > _shown)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: () => _openAll(context),
              child: Text(l10n.annotationsShowAll(annotations.length)),
            ),
          ),
      ],
    );
  }
}

/// One annotation: the highlighted words on their colour, the reader's note,
/// and what and where it is.
class _Entry extends StatelessWidget {
  const _Entry({required this.annotation, required this.store});

  final Annotation annotation;
  final AnnotationStore store;

  /// "Highlight, page 351".
  String _whatAndWhere(L10n l10n) {
    final kind = AnnotationKind.parse(annotation.kind)?.labelOf(l10n) ??
        annotation.kind;
    if (annotation.page != null) {
      return l10n.annotationsKindAt(kind, 'page', annotation.page!);
    }
    if (annotation.chapter != null) {
      return l10n.annotationsKindAt(kind, 'chapter', annotation.chapter! + 1);
    }
    return kind;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme.bodyMedium;
    final quote = annotation.quotedText;
    final note = annotation.note;
    final color = annotation.color;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              // Level with the menu button's icon beside it.
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  if (quote != null)
                    Text(
                      quote,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: text?.copyWith(
                        height: 1.45,
                        // See-through, so the words keep the page's own
                        // contrast in light and dark alike.
                        backgroundColor: color == null
                            ? null
                            : Color(color).withValues(alpha: 0.4),
                      ),
                    ),
                  if (note != null && note.isNotEmpty)
                    Text(
                      note,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: text,
                    ),
                  Text(
                    _whatAndWhere(L10n.of(context)),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnnotationMenu(annotation: annotation, store: store),
        ],
      ),
    );
  }
}
