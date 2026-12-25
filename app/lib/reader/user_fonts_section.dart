import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/gen/app_localizations.dart';
import '../l10n/labels.dart';
import 'reader_settings.dart';
import 'user_fonts.dart';

/// The typeface choice in the reader's options: the three generic families,
/// the fonts added to this device, and a line set in whichever is chosen.
class TypefaceSection extends StatefulWidget {
  const TypefaceSection({super.key, required this.settings, this.pickFiles});

  final ReaderSettings settings;

  /// Stands in for the system file dialog in tests.
  final Future<List<String>> Function()? pickFiles;

  @override
  State<TypefaceSection> createState() => TypefaceSectionState();
}

class TypefaceSectionState extends State<TypefaceSection> {
  List<UserFont> _fonts = const [];

  /// What went wrong with the last thing asked for.
  List<String> _problems = const [];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final fonts = await widget.settings.fonts?.list() ?? const <UserFont>[];
    if (mounted) setState(() => _fonts = fonts);
  }

  Future<List<String>> _pick() async {
    // Android knows too few font types to filter by, and hides the rest.
    final files = await openFiles(
      acceptedTypeGroups: [
        if (!Platform.isAndroid)
          XTypeGroup(
            label: L10n.of(context).readerFontsTypeGroup,
            extensions: const ['ttf', 'otf', 'woff', 'woff2'],
          ),
      ],
    );
    return [for (final f in files) f.path];
  }

  Future<void> add() async {
    final l10n = L10n.of(context);
    final fonts = widget.settings.fonts;
    if (fonts == null) return;
    final paths = await (widget.pickFiles ?? _pick)();
    if (paths.isEmpty) return;
    final problems = <String>[];
    String? added;
    for (final path in paths) {
      final file = path.split(Platform.pathSeparator).last;
      try {
        added = await fonts.add(File(path));
      } on FontProblemException catch (e) {
        problems.add(switch (e.problem) {
          FontProblem.webFont => l10n.readerFontsWebFont(file),
          FontProblem.notAFont => l10n.readerFontsNotAFont(file),
          FontProblem.tooLarge => l10n.readerFontsTooLarge(file),
          FontProblem.unreadable => l10n.readerFontsUnreadable(file),
        });
      } catch (_) {
        problems.add(l10n.readerFontsUnreadable(file));
      }
    }
    if (added != null && !await widget.settings.setCustomFont(added)) {
      problems.add(l10n.readerFontsUnusable(added));
    }
    await _reload();
    if (mounted) setState(() => _problems = problems);
  }

  Future<void> _choose(String name) async {
    final l10n = L10n.of(context);
    final ok = await widget.settings.setCustomFont(name);
    if (mounted) {
      setState(() => _problems = ok ? const [] : [l10n.readerFontsUnusable(name)]);
    }
  }

  Future<void> _remove(String name) async {
    final l10n = L10n.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.readerFontsRemoveTitle(name)),
        content: Text(l10n.readerFontsRemoveBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.readerFontsRemove),
          ),
        ],
      ),
    );
    if (sure != true) return;
    await widget.settings.removeCustomFont(name);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final settings = widget.settings;
    final custom = settings.customFont;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final font in ReaderFont.values)
              ChoiceChip(
                label: Text(font.labelOf(l10n)),
                selected: custom == null && settings.font == font,
                onSelected: (_) {
                  setState(() => _problems = const []);
                  settings.setFont(font);
                },
              ),
            for (final font in _fonts)
              InputChip(
                label: Text(font.name),
                tooltip: font.styles.join(', '),
                selected: custom == font.name,
                showCheckmark: true,
                onSelected: (_) => _choose(font.name),
                onDeleted: () => _remove(font.name),
                deleteButtonTooltipMessage: l10n.readerFontsRemove,
              ),
            if (settings.fonts != null)
              ActionChip(
                avatar: const Icon(Icons.add, size: 18),
                label: Text(l10n.readerFontsAdd),
                onPressed: add,
              ),
          ],
        ),
        for (final problem in _problems)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(problem,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.error)),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            l10n.readerFontsPreview,
            style: theme.textTheme.bodyLarge?.copyWith(
              fontFamily: settings.bodyTextStyle().fontFamily,
            ),
          ),
        ),
      ],
    );
  }
}
