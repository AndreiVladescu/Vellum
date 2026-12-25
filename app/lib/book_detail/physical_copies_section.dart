import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/library_repository.dart';
import '../snack_bars.dart';
import '../widgets/page_insets.dart';
import 'copy_photos.dart';
import 'detail_parts.dart';
import '../l10n/formats.dart';
import '../l10n/gen/app_localizations.dart';

/// Prompts for a borrower's name. Returns the trimmed name, or null if the user
/// cancelled or left it blank. Shared by the inline copy tile and the lend sheet
/// so both flows collect a borrower the same way.
/// What a lend dialog collected (plan 5 #27).
class LendDetails {
  const LendDetails({
    required this.borrower,
    this.dueAt,
    this.contact,
    this.photograph = false,
    this.remind = true,
  });

  final String borrower;

  /// Null means no agreed return date — a real arrangement, not a blank field.
  final DateTime? dueAt;
  final String? contact;

  /// Whether to photograph the copy's condition as it goes out (plan 5 #51).
  /// Opt-in per loan, not a setting: it matters for the borrowed-by-a-stranger
  /// case and is noise for lending to a flatmate.
  final bool photograph;

  /// Whether this loan may send the borrower a due-date reminder by email
  /// (server migration 0037).
  ///
  /// On by default and off per loan: a book lent across the kitchen table
  /// needs no email, and the person lending knows which is which. Nothing is
  /// sent regardless unless the server has a mailer *and* the owner has
  /// switched reminders on — this switch only ever takes one loan out.
  final bool remind;
}

/// Asks who is taking the book, when it's due back, and how to reach them.
///
/// The due date is offered as **presets plus "no date"** rather than a date
/// picker alone: most lending is "a couple of weeks", nobody wants to operate a
/// calendar for that, and "no date" has to be as easy as the others or people
/// will invent a date they don't mean.
Future<LendDetails?> promptBorrower(BuildContext context) {
  final borrower = TextEditingController();
  final contact = TextEditingController();
  DateTime? due;
  int? selectedPreset;
  bool photograph = false;
  bool remind = true;

  // The controllers are left to the garbage collector: this returns while the
  // dialog is still closing, and its fields use them until it has gone.
  return showDialog<LendDetails>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) {
        void pick(int? days) {
          setState(() {
            selectedPreset = days;
            due = days == null
                ? null
                : DateTime.now().add(Duration(days: days));
          });
        }

        return AlertDialog(
          title: Text(L10n.of(dialogContext).copiesLendTitle),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: borrower,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: L10n.of(dialogContext).copiesBorrowerLabel,
                    hintText: L10n.of(dialogContext).copiesBorrowerHint,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: contact,
                  // The reminder below depends on there being an address.
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: L10n.of(dialogContext).copiesContactLabel,
                    hintText: L10n.of(dialogContext).copiesContactHint,
                  ),
                ),
                const SizedBox(height: 16),
                Text(L10n.of(dialogContext).copiesDueBack),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (label, days) in [
                      (L10n.of(dialogContext).copiesTwoWeeks, 14),
                      (L10n.of(dialogContext).copiesOneMonth, 30),
                    ])
                      ChoiceChip(
                        label: Text(label),
                        selected: selectedPreset == days,
                        onSelected: (_) => pick(days),
                      ),
                    ChoiceChip(
                      label: Text(L10n.of(dialogContext).copiesNoDate),
                      selected: selectedPreset == null && due == null,
                      onSelected: (_) => pick(null),
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.event, size: 16),
                      label: Text(due != null && selectedPreset == -1
                          ? L10n.of(dialogContext).formatDate(due!)
                          : L10n.of(dialogContext).copiesPickDate),
                      onPressed: () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: dialogContext,
                          initialDate: due ?? now.add(const Duration(days: 14)),
                          firstDate: now,
                          lastDate: now.add(const Duration(days: 365 * 5)),
                        );
                        if (picked != null) {
                          setState(() {
                            due = picked;
                            selectedPreset = -1;
                          });
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                // Condition photo (plan 5 #51). Offered here because *before*
                // the book leaves is the only moment the shot is worth
                // anything — afterwards it proves nothing.
                CheckboxListTile(
                  value: photograph,
                  onChanged: (v) => setState(() => photograph = v ?? false),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  title: Text(L10n.of(dialogContext).copiesPhotographFirst),
                ),
                // Only offered where it could do anything: a reminder needs a
                // due date to be about and an address to go to. Shown greyed
                // rather than hidden when there is a date but no contact, so
                // it is clear *why* nothing will arrive.
                if (due != null)
                  CheckboxListTile(
                    value: remind && contact.text.trim().isNotEmpty,
                    onChanged: contact.text.trim().isEmpty
                        ? null
                        : (v) => setState(() => remind = v ?? false),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                    title: Text(L10n.of(dialogContext).copiesRemind),
                    subtitle: Text(contact.text.trim().isEmpty
                        ? L10n.of(dialogContext).copiesRemindNeedsEmail
                        : L10n.of(dialogContext).copiesRemindIfMail),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(L10n.of(dialogContext).cancel),
            ),
            FilledButton(
              onPressed: () {
                final name = borrower.text.trim();
                if (name.isEmpty) return;
                Navigator.of(dialogContext).pop(LendDetails(
                  borrower: name,
                  dueAt: due,
                  contact: contact.text.trim(),
                  photograph: photograph,
                  remind: remind && contact.text.trim().isNotEmpty,
                ));
              },
              child: Text(L10n.of(dialogContext).copiesLend),
            ),
          ],
        );
      },
    ),
  );
}

/// The "Physical copies" list: locations, lend/return, and loan history.
class PhysicalCopiesSection extends StatelessWidget {
  const PhysicalCopiesSection({
    super.key,
    required this.book,
    required this.repository,
  });

  final Book book;
  final LibraryRepository repository;

  Future<void> _addCopy(BuildContext context) async {
    final location = TextEditingController();
    final notes = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(L10n.of(dialogContext).copiesAddTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: location,
              autofocus: true,
              decoration: InputDecoration(
                labelText: L10n.of(dialogContext).copiesLocationLabel,
                hintText: L10n.of(dialogContext).copiesLocationHint,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: notes,
              decoration: InputDecoration(
                  labelText: L10n.of(dialogContext).copiesNotesLabel),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(L10n.of(dialogContext).cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(L10n.of(dialogContext).copiesAddConfirm),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await repository.addPhysicalCopy(
        book.id,
        location: location.text.trim().isEmpty ? null : location.text.trim(),
        notes: notes.text.trim().isEmpty ? null : notes.text.trim(),
      );
    }
    location.dispose();
    notes.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder<List<PhysicalCopy>>(
      stream: repository.watchCopiesOf(book.id),
      builder: (context, snapshot) {
        final copies = snapshot.data ?? const <PhysicalCopy>[];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeading(
              L10n.of(context).copiesSectionTitle,
              action: TextButton.icon(
                onPressed: () => _addCopy(context),
                icon: const Icon(Icons.add, size: 20),
                label: Text(L10n.of(context).copiesAddCopy),
              ),
            ),
            if (copies.isEmpty)
              Text(
                L10n.of(context).copiesNone,
                style: theme.textTheme.bodySmall,
              )
            else
              // One row per copy used to sit inline here — lend/return button,
              // photo strip and all — which made a book with three or four
              // copies most of the page. Now it's a single summary that opens
              // the same detail in an overlay instead of always paying for it.
              // Underlined, because among plain rows nothing else would say it
              // can be tapped.
              TextButton.icon(
                onPressed: () => showCopiesSheet(
                  context,
                  book: book,
                  repository: repository,
                ),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  foregroundColor: theme.colorScheme.onSurface,
                  iconColor: theme.colorScheme.onSurfaceVariant,
                  textStyle: theme.textTheme.bodyMedium?.copyWith(
                    decoration: TextDecoration.underline,
                    decorationColor: theme.colorScheme.primary,
                  ),
                ),
                icon: const Icon(Icons.inventory_2_outlined, size: 20),
                label: Text(L10n.of(context).copiesCount(copies.length)),
              ),
          ],
        );
      },
    );
  }
}

/// Opens the "Physical copies" overlay for [book]: every copy's location,
/// lending state and photos, each still fully interactive — lend, return,
/// photograph, delete — just off the book page instead of always on it.
void showCopiesSheet(
  BuildContext context, {
  required Book book,
  required LibraryRepository repository,
}) {
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) =>
        _CopiesSheet(book: book, repository: repository),
  );
}

class _CopiesSheet extends StatelessWidget {
  const _CopiesSheet({required this.book, required this.repository});

  final Book book;
  final LibraryRepository repository;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        // Leaves room to see there's more to scroll to, rather than a sheet
        // that grows to fill the screen for two copies and looks like a bug
        // for twelve.
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: StreamBuilder<List<PhysicalCopy>>(
          stream: repository.watchCopiesOf(book.id),
          builder: (context, snapshot) {
            final copies = snapshot.data ?? const <PhysicalCopy>[];
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                  child: Text(
                    L10n.of(context).copiesSheetTitle(book.title),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                Flexible(
                  child: copies.isEmpty
                      // The last copy in here was just deleted — rather than
                      // the sheet vanishing under whoever's thumb, it says so.
                      ? Padding(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                          child: Text(
                            L10n.of(context).copiesAllDeleted,
                            style: theme.textTheme.bodySmall,
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          padding: EdgeInsets.fromLTRB(
                            16,
                            0,
                            16,
                            16 + sheetBottomInset(context),
                          ),
                          itemCount: copies.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
                          itemBuilder: (context, i) => _CopyCard(
                            copy: copies[i],
                            repository: repository,
                          ),
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// One physical copy, as a card rather than a bare row: location, lending
/// state, condition photos and past borrowers, plus lend/return and delete.
class _CopyCard extends StatelessWidget {
  const _CopyCard({required this.copy, required this.repository});

  final PhysicalCopy copy;
  final LibraryRepository repository;

  Future<void> _lend(BuildContext context) async {
    final l10n = L10n.of(context);
    final details = await promptBorrower(context);
    if (details == null) return;
    try {
      await repository.lendCopy(
        copy.id,
        details.borrower,
        dueAt: details.dueAt,
        contact: details.contact,
        remind: details.remind,
      );
    } on StateError catch (e) {
      // The button is only shown for a free copy, so this means a sync landed
      // someone else's loan while the borrower was being typed in.
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }
    if (details.photograph && context.mounted) {
      await addCopyPhoto(context, repository, copy.id,
          caption: l10n.lendSheetPhotoCaption(details.borrower));
    }
  }

  Future<void> _return(BuildContext context, Loan active) async {
    await repository.returnLoan(active.id);
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    messenger.showSnackBar(appSnackBar(
      content: Text(l10n.copiesReturnedBy(active.borrower)),
      action: SnackBarAction(
        label: l10n.copiesPhotographIt,
        onPressed: () => addCopyPhoto(context, repository, copy.id,
            caption: l10n.copiesReturnedBy(active.borrower)),
      ),
    ));
  }

  /// Deletes the copy — its placement, loan history and photos go with it
  /// (`PhysicalService.deletePhysicalCopy`), so this asks first and says so,
  /// with a sharper warning when it would also drop an active loan.
  Future<void> _delete(BuildContext context, {required String? lentTo}) async {
    final l10n = L10n.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.copiesDeleteTitle),
        content: Text(
          lentTo == null
              ? l10n.copiesDeleteBody
              : l10n.copiesDeleteBodyOnLoan(lentTo),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    await repository.deletePhysicalCopy(copy.id);
    messenger.showSnackBar(appSnackBar(content: Text(l10n.copiesDeleted)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder<List<Loan>>(
      stream: repository.watchLoansOf(copy.id),
      builder: (context, snapshot) {
        final loans = snapshot.data ?? const <Loan>[];
        final active = loans.where((l) => l.returnedAt == null).firstOrNull;
        final past = loans.where((l) => l.returnedAt != null).toList();
        final l10n = L10n.of(context);
        final status = active != null
            ? l10n.copiesOnLoan(active.borrower, l10n.formatDate(active.loanedAt))
            : l10n.copiesOnShelf;
        return Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        active != null
                            ? Icons.person_outline
                            : Icons.place_outlined,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Where the copy *is* comes from its placement when
                          // it has one (plan 5 #50); the free-text field is
                          // only a note, and showing it as the location goes
                          // stale the first time the shelf is rearranged.
                          StreamBuilder<CopyLocation?>(
                            stream: repository.layout.watchLocationOf(copy.id),
                            builder: (context, snapshot) {
                              final placed = snapshot.data;
                              if (placed != null) {
                                return Row(
                                  children: [
                                    Flexible(
                                      child: Text(placed.display,
                                          style: theme.textTheme.titleSmall),
                                    ),
                                    const SizedBox(width: 6),
                                    Icon(Icons.push_pin_outlined,
                                        size: 13,
                                        color: theme.colorScheme.outline),
                                  ],
                                );
                              }
                              return Text(copy.location ?? l10n.copiesSomewhere,
                                  style: theme.textTheme.titleSmall);
                            },
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              // Labelled as a note, so it doesn't read as the
                              // location once a placement supersedes it.
                              if (copy.location != null &&
                                  copy.location!.trim().isNotEmpty)
                                l10n.copiesNote(copy.location!),
                              if (copy.notes != null) copy.notes!,
                              status,
                            ].join('\n'),
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.copiesDeleteTooltip,
                      icon: const Icon(Icons.delete_outline, size: 20),
                      onPressed: () =>
                          _delete(context, lentTo: active?.borrower),
                    ),
                  ],
                ),
                CopyPhotoStrip(copyId: copy.id, repository: repository),
                if (past.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 30, top: 2, bottom: 4),
                    child: Text(
                      l10n.copiesPreviouslyLent(past.map((l) => l.borrower).join(', ')),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                Align(
                  alignment: Alignment.centerRight,
                  child: active != null
                      ? TextButton(
                          onPressed: () => _return(context, active),
                          child: Text(l10n.copiesReturn),
                        )
                      : TextButton(
                          onPressed: () => _lend(context),
                          child: Text(l10n.copiesLend),
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// One physical copy with its lending state: shows who has it (if anyone),
/// lets you lend it out or mark it returned, and lists past borrowers.
class PhysicalCopyTile extends StatelessWidget {
  const PhysicalCopyTile({
    super.key,
    required this.copy,
    required this.repository,
  });

  final PhysicalCopy copy;
  final LibraryRepository repository;

  Future<void> _lend(BuildContext context) async {
    final l10n = L10n.of(context);
    final details = await promptBorrower(context);
    if (details == null) return;
    try {
      await repository.lendCopy(
        copy.id,
        details.borrower,
        dueAt: details.dueAt,
        contact: details.contact,
        remind: details.remind,
      );
    } on StateError catch (e) {
      // The button is only shown for a free copy, so this means a sync landed
      // someone else's loan while the borrower was being typed in. Say so
      // rather than crashing into a red screen.
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }
    // The photo is attached after the loan exists, and its caption names the
    // borrower — that is what makes a shot from June mean anything in October.
    if (details.photograph && context.mounted) {
      await addCopyPhoto(context, repository, copy.id,
          caption: l10n.lendSheetPhotoCaption(details.borrower));
    }
  }

  /// Returning is the other half of the argument the photos exist to settle, so
  /// the offer is made again — as a snackbar action rather than another
  /// dialog, because most returns are uneventful and shouldn't cost a tap.
  Future<void> _return(BuildContext context, Loan active) async {
    await repository.returnLoan(active.id);
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    messenger.showSnackBar(appSnackBar(
      content: Text(l10n.copiesReturnedBy(active.borrower)),
      action: SnackBarAction(
        label: l10n.copiesPhotographIt,
        onPressed: () => addCopyPhoto(context, repository, copy.id,
            caption: l10n.copiesReturnedBy(active.borrower)),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder<List<Loan>>(
      stream: repository.watchLoansOf(copy.id),
      builder: (context, snapshot) {
        final loans = snapshot.data ?? const <Loan>[];
        final active = loans.where((l) => l.returnedAt == null).firstOrNull;
        final past = loans.where((l) => l.returnedAt != null).toList();
        final l10n = L10n.of(context);
        final status = active != null
            ? l10n.copiesOnLoan(active.borrower, l10n.formatDate(active.loanedAt))
            : l10n.copiesOnShelf;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                active != null ? Icons.person_outline : Icons.place_outlined,
              ),
              // Where the copy *is* comes from its placement when it has one
              // (plan 5 #50); the free-text field is only a note, and showing it
              // as the location goes stale the first time the shelf is
              // rearranged.
              title: StreamBuilder<CopyLocation?>(
                stream: repository.layout.watchLocationOf(copy.id),
                builder: (context, snapshot) {
                  final placed = snapshot.data;
                  if (placed != null) {
                    return Row(
                      children: [
                        Flexible(child: Text(placed.display)),
                        const SizedBox(width: 6),
                        Icon(Icons.push_pin_outlined,
                            size: 14,
                            color: Theme.of(context).colorScheme.outline),
                      ],
                    );
                  }
                  return Text(copy.location ?? l10n.copiesSomewhere);
                },
              ),
              subtitle: Text(
                [
                  // Labelled as a note, so it doesn't read as the location once
                  // a placement supersedes it.
                  if (copy.location != null &&
                      copy.location!.trim().isNotEmpty)
                    l10n.copiesNote(copy.location!),
                  if (copy.notes != null) copy.notes!,
                  status,
                ].join('\n'),
              ),
              isThreeLine: true,
              trailing: active != null
                  ? TextButton(
                      onPressed: () => _return(context, active),
                      child: Text(l10n.copiesReturn),
                    )
                  : TextButton(
                      onPressed: () => _lend(context),
                      child: Text(l10n.copiesLend),
                    ),
            ),
            CopyPhotoStrip(copyId: copy.id, repository: repository),
            if (past.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 8),
                child: Text(
                  l10n.copiesPreviouslyLent(past.map((l) => l.borrower).join(', ')),
                  style: theme.textTheme.bodySmall,
                ),
              ),
          ],
        );
      },
    );
  }
}
