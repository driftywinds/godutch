import 'package:flutter/material.dart';

import '../../l10n/context_l10n.dart';
import '../../models/expense.dart';
import '../../widgets/grouped_section.dart';
import '../../widgets/participant_sheet.dart';

/// One choice of a series sheet: what it answers with, its label and, as
/// in a radio list, what it does.
class SeriesOption<T> {
  const SeriesOption({required this.value, required this.label, this.note});

  final T value;
  final String label;
  final String? note;
}

/// A sheet asking which occurrences of a series to change: the title, a
/// sentence on what the choice does, and the choices on a grouped card,
/// each answering at once as a participant sheet's do; a destructive
/// sheet's choices in the error color with Cancel under them. Null when
/// it's dismissed.
Future<T?> showSeriesSheet<T>(
  BuildContext context, {
  required String title,
  required String body,
  required List<SeriesOption<T>> options,
  bool destructive = false,
}) =>
    showModalBottomSheet<T>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) {
        final theme = Theme.of(context);
        final l10n = context.l10n;
        final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SheetTitle(title),
                Padding(
                  padding: const EdgeInsets.fromLTRB(GroupedSection.inset + 4, 0, GroupedSection.inset + 4, 12),
                  child: Text(body, textAlign: TextAlign.center, style: muted),
                ),
                GroupedSection(
                  margin: const EdgeInsets.symmetric(horizontal: GroupedSection.inset),
                  children: [
                    for (final option in options)
                      Semantics(
                        button: true,
                        child: GroupedRow(
                          title: Text(
                            option.label,
                            style: destructive ? TextStyle(color: theme.colorScheme.error) : null,
                          ),
                          subtitle: option.note == null ? null : Text(option.note!),
                          onTap: () => Navigator.of(context).pop(option.value),
                        ),
                      ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(GroupedSection.inset, 8, GroupedSection.inset, 8),
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(l10n.commonCancel),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

/// Which of a recurring series' expenses a save is for, as the web asks
/// before one of them is changed: only this one (which leaves the series
/// as it was, its schedule included), or this and every later one (which
/// changes the schedule too). [scheduleChanged] says the schedule itself
/// was edited, which can't be done for one occurrence: only this and
/// future ones is offered then, with the reason.
Future<SeriesScope?> chooseEditScope(BuildContext context, {required bool scheduleChanged}) =>
    showSeriesSheet<SeriesScope>(
      context,
      title: context.l10n.expenseSeriesScopeTitle,
      body: context.l10n.expenseSeriesScopeBody,
      options: [
        if (!scheduleChanged)
          SeriesOption(
            value: SeriesScope.occurrence,
            label: context.l10n.expenseSeriesOnlyThis,
            note: context.l10n.expenseSeriesEditOccurrenceBody,
          ),
        SeriesOption(
          value: SeriesScope.thisAndFuture,
          label: context.l10n.expenseSeriesThisAndFuture,
          note: scheduleChanged ? context.l10n.expenseSeriesScheduleOnlyFuture : null,
        ),
      ],
    );

/// What deleting an expense of a running series does: only this one, this
/// and the following ones (the schedule carries on), or those and stop
/// repeating.
enum DeleteScope { occurrence, thisAndFuture, thisAndFutureStop }

/// The scope and whether the series ends, for [DeleteScope].
typedef DeleteChoice = ({SeriesScope scope, bool stop, DeleteScope kind});

/// Deleting an expense of a series that still runs: the three choices of
/// the web. Null when the sheet is dismissed.
Future<DeleteChoice?> chooseDeleteScope(BuildContext context) => showSeriesSheet<DeleteChoice>(
      context,
      title: context.l10n.expenseSeriesDeleteTitle,
      body: context.l10n.expenseSeriesDeleteBody,
      destructive: true,
      options: [
        SeriesOption(
          value: (scope: SeriesScope.occurrence, stop: false, kind: DeleteScope.occurrence),
          label: context.l10n.expenseSeriesDeleteOnlyThis,
          note: context.l10n.expenseSeriesDeleteOnlyThisBody,
        ),
        SeriesOption(
          value: (scope: SeriesScope.thisAndFuture, stop: false, kind: DeleteScope.thisAndFuture),
          label: context.l10n.expenseSeriesDeleteFuture,
          note: context.l10n.expenseSeriesDeleteFutureBody,
        ),
        SeriesOption(
          value: (scope: SeriesScope.thisAndFuture, stop: true, kind: DeleteScope.thisAndFutureStop),
          label: context.l10n.expenseSeriesDeleteFutureStop,
          note: context.l10n.expenseSeriesDeleteFutureStopBody,
        ),
      ],
    );
