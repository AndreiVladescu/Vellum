import 'package:material_ui/material_ui.dart';

import '../l10n/gen/app_localizations.dart';
import '../shortcuts.dart';
import 'room_history.dart';

/// Undo and redo for an open room: in the bar where there is room for them,
/// otherwise [floating] over the corner of the canvas, and then only once
/// there is something to undo or redo.
class HistoryButtons extends StatelessWidget {
  const HistoryButtons({
    super.key,
    required this.history,
    required this.onUndo,
    required this.onRedo,
    this.floating = false,
  });

  final RoomHistory history;
  final VoidCallback onUndo;
  final VoidCallback onRedo;
  final bool floating;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    // Floating is for a phone, which has no Ctrl to name.
    String withKey(String name, String key) =>
        floating ? name : '$name (${commandModifierLabel()}$key)';
    return ListenableBuilder(
      listenable: history,
      builder: (context, _) {
        final buttons = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: withKey(l10n.undo, 'Z'),
              onPressed: history.canUndo ? onUndo : null,
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              tooltip: withKey(l10n.redo, usesMetaModifier ? '⇧Z' : 'Y'),
              onPressed: history.canRedo ? onRedo : null,
              icon: const Icon(Icons.redo),
            ),
          ],
        );
        if (!floating) return buttons;
        if (!history.canUndo && !history.canRedo) {
          return const SizedBox.shrink();
        }
        // The same box as the tip in the other corner.
        return Material(
          color: theme.colorScheme.surface.withValues(alpha: 0.88),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
          child: buttons,
        );
      },
    );
  }
}
