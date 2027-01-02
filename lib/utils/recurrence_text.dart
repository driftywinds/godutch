import 'package:flutter/widgets.dart' show BuildContext, Locale;

import '../l10n/context_l10n.dart';
import '../models/expense.dart';
import 'date_format.dart';

/// A recurring schedule in words, the same ones the form's Repeat row, the
/// details sheet and any other screen show: "Every 2 weeks, until 31 Jan
/// 2027", "Every day", "Every month, 12 times". Null for an expense that
/// doesn't repeat.
String? recurrenceScheduleText(
  BuildContext context,
  RecurrenceConfig? recurrence, {
  DateTime? endDate,
  Locale? locale,
}) {
  final schedule = recurrence;
  if (schedule == null || schedule.frequency == RecurrenceRule.none) return null;
  final l10n = context.l10n;
  final dayLocale = locale ?? context.appLocale;
  // One message per unit, so a language can say "Chaque semaine" for the
  // first and "Toutes les 2 semaines" after.
  final every = switch (schedule.frequency) {
    RecurrenceRule.daily => l10n.expenseRepeatEveryDay(schedule.interval),
    RecurrenceRule.weekly => l10n.expenseRepeatEveryWeek(schedule.interval),
    RecurrenceRule.monthly => l10n.expenseRepeatEveryMonth(schedule.interval),
    RecurrenceRule.yearly => l10n.expenseRepeatEveryYear(schedule.interval),
    RecurrenceRule.none => '',
  };
  final last = schedule.endDate ?? endDate;
  return switch (schedule.end) {
    RecurrenceEnd.never => every,
    RecurrenceEnd.count => l10n.expenseRepeatTimesTotal(every, schedule.count ?? 1),
    RecurrenceEnd.date when last != null => l10n.expenseRepeatUntil(every, formatDate(last, locale: dayLocale)),
    // A dated schedule without its day says the interval alone.
    RecurrenceEnd.date => every,
  };
}

/// A recurring schedule in words, for an [Expense]: its full schedule when
/// [Expense.recurrence] is known (a full read), otherwise the frequency
/// the list gave. Null when it doesn't repeat.
String? expenseScheduleText(BuildContext context, Expense expense) =>
    recurrenceScheduleText(context, expense.recurrence) ??
    switch (expense.recurrenceRule) {
      RecurrenceRule.daily => context.l10n.expenseRepeatDailyPlural,
      RecurrenceRule.weekly => context.l10n.expenseRepeatWeeklyPlural,
      RecurrenceRule.monthly => context.l10n.expenseRepeatMonthlyPlural,
      RecurrenceRule.yearly => context.l10n.expenseRepeatYearlyPlural,
      RecurrenceRule.none => null,
    };

/// A series' state in words when it's no longer running: cancelled
/// (stopped), completed or paused; null while it's active.
String? recurrenceSeriesStateText(BuildContext context, String? status) => switch (status) {
      'CANCELLED' => context.l10n.expenseSeriesStateStopped,
      'COMPLETED' => context.l10n.expenseSeriesStateCompleted,
      'PAUSED' => context.l10n.expenseSeriesStatePaused,
      _ => null,
    };
