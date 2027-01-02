import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;

import '../../l10n/context_l10n.dart';
import '../../models/expense.dart';
import '../../utils/date_format.dart';
import '../../utils/recurrence_text.dart';
import '../../widgets/app_menu.dart';
import '../../widgets/grouped_section.dart';
import '../../widgets/participant_sheet.dart';
import 'expense_form_model.dart';
import 'form_text.dart';
import '../../widgets/text_scaled.dart';

/// A repeating expense's further options, in a sheet of their own opened
/// from the form's Repeat row: every how many days/weeks/months/years (1
/// to 99), and when it ends (never, after a number of times, or on a
/// day). What it reads as in words is at the top and follows each choice,
/// so the form's Repeat row is plain.
Future<void> showRecurrenceSheet(BuildContext context, ExpenseFormModel model) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => _RecurrenceSheet(model: model),
    );

class _RecurrenceSheet extends StatefulWidget {
  const _RecurrenceSheet({required this.model});

  final ExpenseFormModel model;

  @override
  State<_RecurrenceSheet> createState() => _RecurrenceSheetState();
}

class _RecurrenceSheetState extends State<_RecurrenceSheet> {
  late final _interval = TextEditingController(text: '${_schedule?.interval ?? 1}');
  late final _count = TextEditingController(text: '${_schedule?.count ?? 2}');

  ExpenseFormModel get _m => widget.model;
  RecurrenceConfig? get _schedule => _m.recurrence;

  @override
  void dispose() {
    _interval.dispose();
    _count.dispose();
    super.dispose();
  }

  void _changed(VoidCallback change) {
    setState(change);
  }

  /// A whole number typed into [controller], clamped to [low]..[high] and
  /// written back if it was out of bounds. Nothing while it isn't one.
  void _typed(TextEditingController controller, int low, int high, void Function(int) apply) {
    final value = int.tryParse(controller.text.trim());
    if (value == null) return;
    final taken = value.clamp(low, high);
    final shown = '$taken';
    if (controller.text != shown) controller.text = shown;
    _changed(() => apply(taken));
  }

  /// Picks the schedule's last day: never before the expense's own, which
  /// the picker won't offer.
  Future<void> _pickEndDate() async {
    final first = DateTime(_m.date.year, _m.date.month, _m.date.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: _schedule?.endDate ?? first,
      firstDate: first,
      lastDate: DateTime(2100),
    );
    if (picked == null || !mounted) return;
    _changed(() => _m.setRecurrenceEnd(RecurrenceEnd.date, endDate: DateTime(picked.year, picked.month, picked.day)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final schedule = _schedule;
    if (schedule == null) return const SizedBox.shrink();
    final summary = recurrenceScheduleText(context, schedule);
    return SingleChildScrollView(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetTitle(l10n.expenseRepeatLabel),
          if (summary != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(GroupedSection.inset + 4, 0, GroupedSection.inset + 4, 12),
              child: Semantics(
                liveRegion: true,
                child: Text(summary,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ),
            ),
          GroupedSection(
            margin: const EdgeInsets.symmetric(horizontal: GroupedSection.inset),
            children: [
              _intervalRow(context),
              _endsRow(context),
              if (schedule.end == RecurrenceEnd.count) _countRow(context),
              if (schedule.end == RecurrenceEnd.date) _endDateRow(context),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(GroupedSection.inset, 16, GroupedSection.inset, 16),
            child: FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.commonDone),
            ),
          ),
        ],
      ),
    );
  }

  /// "Every N days/weeks/months/years": a number field with − and +, as the
  /// web's own interval field.
  Widget _intervalRow(BuildContext context) {
    final l10n = context.l10n;
    return formFieldRow(
      context,
      formLabel(context, l10n.expenseRepeatLabel),
      Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          tooltip: l10n.expenseRepeatDecrease,
          onPressed: () {
            final next = (_m.recurrence?.interval ?? 1) - 1;
            if (next < 1) return;
            _interval.text = '$next';
            _changed(() => _m.setRecurrenceInterval(next));
          },
          icon: const Icon(Icons.remove),
        ),
        SizedBox(
          width: context.textScaled(44),
          child: TextField(
            key: const ValueKey('recurrence.interval'),
            controller: _interval,
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(counterText: '', hintText: '1'),
            onChanged: (text) => _typed(_interval, 1, 99, _m.setRecurrenceInterval),
          ),
        ),
        IconButton(
          tooltip: l10n.expenseRepeatIncrease,
          onPressed: () {
            final next = (_m.recurrence?.interval ?? 1) + 1;
            if (next > 99) return;
            _interval.text = '$next';
            _changed(() => _m.setRecurrenceInterval(next));
          },
          icon: const Icon(Icons.add),
        ),
      ]),
    );
  }

  Widget _endsRow(BuildContext context) {
    final l10n = context.l10n;
    final schedule = _schedule!;
    return MenuRow(
      key: const ValueKey('recurrence.ends'),
      title: formLabel(context, l10n.expenseRepeatEnds),
      value: Text(switch (schedule.end) {
        RecurrenceEnd.never => l10n.expenseRepeatEndNever,
        RecurrenceEnd.count => l10n.expenseRepeatTimes(schedule.count ?? 1),
        RecurrenceEnd.date => l10n.expenseRepeatEndLabel,
      }, style: formValueStyle(context)),
      onOpened: () => FocusScope.of(context).unfocus(),
      items: [
        AppMenuItem(
          label: l10n.expenseRepeatEndNever,
          checked: schedule.end == RecurrenceEnd.never,
          onSelected: () => _changed(() => _m.setRecurrenceEnd(RecurrenceEnd.never)),
        ),
        AppMenuItem(
          label: l10n.expenseRepeatEndCount,
          checked: schedule.end == RecurrenceEnd.count,
          onSelected: () => _changed(() {
            final count = schedule.count ?? 2;
            _count.text = '$count';
            _m.setRecurrenceEnd(RecurrenceEnd.count, count: count);
          }),
        ),
        AppMenuItem(
          label: l10n.expenseRepeatEndDate,
          checked: schedule.end == RecurrenceEnd.date,
          onSelected: () => _changed(() => _m.setRecurrenceEnd(RecurrenceEnd.date)),
        ),
      ],
    );
  }

  Widget _countRow(BuildContext context) {
    final l10n = context.l10n;
    return formFieldRow(
      context,
      formLabel(context, l10n.expenseRepeatEndCountLabel),
      SizedBox(
        width: context.textScaled(64),
        child: TextField(
          key: const ValueKey('recurrence.count'),
          controller: _count,
          textAlign: TextAlign.end,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(counterText: '', hintText: '2'),
          onChanged: (text) => _typed(_count, 1, 9999, (count) => _m.setRecurrenceEnd(RecurrenceEnd.count, count: count)),
        ),
      ),
    );
  }

  Widget _endDateRow(BuildContext context) {
    final l10n = context.l10n;
    final day = _schedule?.endDate;
    return GroupedRow(
      key: const ValueKey('recurrence.endDate'),
      title: formLabel(context, l10n.expenseRepeatEndDateLabel),
      subtitle: day == null ? Text(l10n.expenseRepeatEndBeforeStart) : null,
      value: Text(
        day == null ? l10n.expenseRepeatEndLabel : formatDate(day, locale: context.appLocale),
        style: formValueStyle(context),
      ),
      onTap: _pickEndDate,
    );
  }
}
