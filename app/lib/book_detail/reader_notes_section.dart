import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/library_repository.dart';
import '../l10n/gen/app_localizations.dart';
import 'detail_parts.dart';

/// Personal reader notes for a book — stored locally, never synced to a server.
class ReaderNotesSection extends StatefulWidget {
  const ReaderNotesSection({
    super.key,
    required this.book,
    required this.repository,
  });

  final Book book;
  final LibraryRepository repository;

  @override
  State<ReaderNotesSection> createState() => ReaderNotesSectionState();
}

class ReaderNotesSectionState extends State<ReaderNotesSection> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.book.readerNotes ?? '',
  );
  bool _dirty = false;

  @override
  void didUpdateWidget(covariant ReaderNotesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Pick up external changes (e.g. a revert) unless the user is mid-edit.
    if (!_dirty && (widget.book.readerNotes ?? '') != _controller.text) {
      _controller.text = widget.book.readerNotes ?? '';
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeading(
          l10n.notesTitle,
          action: !_dirty
              ? null
              : TextButton(
                  onPressed: () async {
                    await widget.repository.setReaderNotes(
                      widget.book.id,
                      _controller.text,
                    );
                    if (mounted) setState(() => _dirty = false);
                  },
                  child: Text(l10n.save),
                ),
        ),
        TextField(
          controller: _controller,
          minLines: 6,
          maxLines: 12,
          style: theme.textTheme.bodyMedium,
          onChanged: (_) {
            if (!_dirty) setState(() => _dirty = true);
          },
          decoration: InputDecoration(
            hintText: l10n.notesHint,
            hintMaxLines: 3,
            filled: true,
            fillColor: theme.colorScheme.surfaceContainerLow,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.notesPrivate,
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
