import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/utils/recurrence_text.dart';

void main() {
  Locale locale = const Locale('en');
  Future<String?> summary(WidgetTester tester, RecurrenceConfig? schedule) async {
    String? text;
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(builder: (context) {
        text = recurrenceScheduleText(context, schedule);
        return const SizedBox.shrink();
      }),
    ));
    return text;
  }

  setUp(() => locale = const Locale('en'));

  testWidgets('a schedule in words: simple, every N, and how it ends', (tester) async {
    expect(await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.weekly)), 'Every week');
    expect(await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.daily)), 'Every day');
    expect(await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.monthly, interval: 2)), 'Every 2 months');
    expect(await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.yearly)), 'Every year');
    expect(
        await summary(tester,
            RecurrenceConfig(frequency: RecurrenceRule.weekly, interval: 2, end: RecurrenceEnd.date, endDate: DateTime(2027, 1, 31))),
        'Every 2 weeks, until Jan 31, 2027');
    expect(
        await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.weekly, end: RecurrenceEnd.count, count: 1)),
        'Every week, once');
    expect(
        await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.daily, interval: 3, end: RecurrenceEnd.count, count: 12)),
        'Every 3 days, 12 times');
    // Nothing to say for one that doesn't repeat.
    expect(await summary(tester, null), isNull);
    expect(await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.none)), isNull);
  });

  testWidgets('the same in French and Chinese', (tester) async {
    locale = const Locale('fr');
    expect(await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.weekly)), 'Chaque semaine');
    expect(await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.daily, interval: 3)), 'Tous les 3 jours');
    expect(await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.monthly, interval: 2, end: RecurrenceEnd.count, count: 3)),
        'Tous les 2 mois, 3 fois');
    locale = const Locale('zh');
    expect(await summary(tester, const RecurrenceConfig(frequency: RecurrenceRule.yearly, interval: 2)), '每 2 年');
    expect(
        await summary(tester,
            RecurrenceConfig(frequency: RecurrenceRule.weekly, end: RecurrenceEnd.date, endDate: DateTime(2027, 1, 31))),
        '每 1 周，直到 2027年1月31日');
  });

  testWidgets('an expense\'s schedule and a series\' state, in words', (tester) async {
    String? scheduleText;
    String? stateText;
    final expense = Expense(
      id: 'e1',
      groupId: 'g1',
      title: 'Rent',
      amountCents: 1000,
      paidBy: 'a',
      paidFor: const [ExpenseShare(participantId: 'a', shares: 100)],
      date: DateTime(2026, 1, 1),
      recurrenceRule: RecurrenceRule.yearly,
    );
    final full = Expense(
      id: 'e1',
      groupId: 'g1',
      title: 'Rent',
      amountCents: 1000,
      paidBy: 'a',
      paidFor: const [ExpenseShare(participantId: 'a', shares: 100)],
      date: DateTime(2026, 1, 1),
      recurrenceRule: RecurrenceRule.weekly,
      recurrence: const RecurrenceConfig(frequency: RecurrenceRule.weekly, interval: 2, end: RecurrenceEnd.count, count: 5),
    );
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(builder: (context) {
        // Without a full read: the frequency the list gave.
        scheduleText = expenseScheduleText(context, expense);
        stateText = recurrenceSeriesStateText(context, 'CANCELLED');
        // With one: the whole schedule.
        expect(expenseScheduleText(context, full), 'Every 2 weeks, 5 times');
        return const SizedBox.shrink();
      }),
    ));
    expect(scheduleText, 'yearly');
    expect(stateText, 'Stopped');
  });
}
