import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/attach_audio.dart';
import '../audio/audio_download_view.dart';
import '../audio/audio_formats.dart';
import '../data/database.dart';
import '../data/library_repository.dart';
import '../l10n/formats.dart';
import '../l10n/gen/app_localizations.dart';
import 'detail_parts.dart';

/// The "Digital formats" list: attached PDF/EPUB files plus an attach action.
class DigitalFormatsSection extends StatelessWidget {
  const DigitalFormatsSection({
    super.key,
    required this.book,
    required this.repository,
  });

  final Book book;
  final LibraryRepository repository;

  Future<void> _attach(BuildContext context) async {
    // Read before the await: the group name shows in the system file dialog.
    final l10n = L10n.of(context);
    final typeGroup = XTypeGroup(
      label: l10n.bookFilesTypeGroup,
      extensions: const ['pdf', 'epub', ...audioFormats],
    );
    // Several at once, for a folder of mp3s: they become one audiobook.
    final picked = await openFiles(acceptedTypeGroups: [typeGroup]);
    if (picked.isEmpty || !context.mounted) return;
    final audio = [
      for (final f in picked)
        if (isAudioFormat(extensionOf(f.path))) f.path,
    ];
    final text = [
      for (final f in picked)
        if (!isAudioFormat(extensionOf(f.path))) f,
    ];
    for (final f in text) {
      await repository.attachFile(book.id, f.path);
    }
    if (text.isNotEmpty && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.formatsAttached(text.first.name))));
    }
    if (audio.isNotEmpty && context.mounted) {
      await attachAudioToBook(context,
          repository: repository, bookId: book.id, paths: audio);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return StreamBuilder<List<BookFile>>(
      stream: repository.watchFilesOf(book.id),
      builder: (context, snapshot) {
        final files = snapshot.data ?? const <BookFile>[];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeading(
              l10n.formatsTitle,
              action: TextButton.icon(
                onPressed: () => _attach(context),
                icon: const Icon(Icons.attach_file, size: 20),
                label: Text(l10n.formatsAttachFile),
              ),
            ),
            if (files.isEmpty)
              Text(
                l10n.formatsEmpty,
                style: theme.textTheme.bodySmall,
              )
            else ...[
              for (final f in files)
                if (!isAudioFormat(f.format))
                  _row(
                    context,
                    icon: f.format == 'pdf'
                        ? Icons.picture_as_pdf_outlined
                        : Icons.book_outlined,
                    name: f.format.toUpperCase(),
                    detail: l10n.formatFileSize(f.sizeBytes),
                  ),
              // An audiobook is one row however many parts it has.
              if (files.any((f) => isAudioFormat(f.format)))
                _audiobookTile(context, files),
            ],
          ],
        );
      },
    );
  }

  /// One format: its icon and name, with its size at the right.
  Widget _row(
    BuildContext context, {
    required IconData icon,
    required String name,
    required String detail,
  }) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: muted),
          const SizedBox(width: 9),
          Expanded(
            child: OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              spacing: 12,
              children: [
                Text(name, style: theme.textTheme.bodyMedium),
                Text(
                  detail,
                  style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _audiobookTile(BuildContext context, List<BookFile> files) {
    final l10n = L10n.of(context);
    final parts = [for (final f in files) if (isAudioFormat(f.format)) f];
    final ms = parts.fold<int>(0, (sum, f) => sum + (f.durationMs ?? 0));
    final bytes = parts.fold<int>(0, (sum, f) => sum + f.sizeBytes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _row(
          context,
          icon: Icons.headphones_outlined,
          name: l10n.formatsAudiobook,
          detail: l10n.formatsAudiobookDetail(
            parts.length,
            formatAudioTime(Duration(milliseconds: ms)),
            l10n.formatDecimal(bytes / (1024 * 1024)),
          ),
        ),
        // Audio comes on demand (docs/AUDIOBOOKS.md §6): whether it is here,
        // Download or its progress, and Remove download.
        Padding(
          padding: const EdgeInsets.only(left: 29),
          child: AudioDownloadPanel(
            bookId: book.id,
            repository: repository,
            showWhenHere: true,
          ),
        ),
      ],
    );
  }
}
