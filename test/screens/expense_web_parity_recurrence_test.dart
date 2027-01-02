import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/screens/expense_form/currency_card.dart';
import 'package:godutch/screens/expense_screen.dart';
import 'package:godutch/services/exchange_rates.dart';
import 'package:godutch/sync/outbox.dart';
import 'package:godutch/widgets/grouped_section.dart';

import '../support/test_db.dart';

/// A recurring expense, edited like the web: the schedule's choices, the
/// scope a save or delete is for, and ending a series.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const banff = Group(
    id: 'g1',
    name: 'Banff',
    currency: '\$',
    participants: [
      Participant(id: 'alex', name: 'Alex'),
      Participant(id: 'bea', name: 'Bea'),
    ],
  );

  final updates = <Map<String, dynamic>>[];
  final deletes = <Map<String, dynamic>>[];
  final stops = <Map<String, dynamic>>[];

  Future<AppDatabase> pumpEdit(WidgetTester tester, Group group, {required Expense editing}) async {
    updates.clear();
    deletes.clear();
    stops.clear();
    final db = await openTestDb(tester);
    ExchangeRates.use(_FixedRates(db));
    final c = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        final url = req.url.toString();
        if (url.contains('groups.expenses.update')) {
          final input = (jsonDecode(req.body) as Map<String, dynamic>)['0']['json'] as Map<String, dynamic>;
          updates.add({...input['expense'] as Map<String, dynamic>, '_scope': input['scope'] as Object?});
          return http.Response('[{"result":{"data":{"json":{"expenseId":"${editing.id}"}}}}]', 200);
        }
        if (url.contains('groups.expenses.delete')) {
          deletes.add((jsonDecode(req.body) as Map<String, dynamic>)['0']['json'] as Map<String, dynamic>);
          return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
        }
        if (url.contains('groups.expenses.stopRecurrence')) {
          stops.add((jsonDecode(req.body) as Map<String, dynamic>)['0']['json'] as Map<String, dynamic>);
          return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
        }
        throw http.ClientException('offline');
      }),
    );
    await db.cacheGroup(banff);
    await db.replaceServerExpenses(group.id, [editing]);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ExpenseScreen(
        client: c,
        db: db,
        outbox: Outbox(db, c, groupId: banff.id),
        group: banff,
        existingExpense: editing,
      ),
    ));
    await tester.pumpAndSettle();
    return db;
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
  }

  /// A weekly expense that runs indefinitely, in a series that is active.
  Expense weekly({String title = 'Rent', String? status = 'ACTIVE', bool canManage = true, bool inSeries = true}) => Expense(
        id: 'e1',
        groupId: 'g1',
        title: title,
        amountCents: 9000,
        paidBy: 'bea',
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 100), ExpenseShare(participantId: 'bea', shares: 100)],
        splitMode: SplitMode.evenly,
        paidByList: const [ExpenseShare(participantId: 'bea', shares: 100)],
        date: DateTime(2026, 9, 10),
        instant: DateTime.utc(2026, 9, 10, 12),
        timeZone: 'UTC',
        recurrenceRule: RecurrenceRule.weekly,
        recurrence: const RecurrenceConfig(frequency: RecurrenceRule.weekly),
        recurringSeriesId: inSeries ? 's1' : null,
        recurringSeriesStatus: status,
        canManageRecurrence: canManage,
      );

  Future<void> chooseRepeat(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.byKey(ExpenseScreen.repeatRowKey));
    await tester.tap(find.byKey(ExpenseScreen.repeatRowKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  // -----------------------------------------------------------------------
  group('the form\'s Repeat choices', () {
    testWidgets('None, Daily, Weekly, Monthly, Yearly, one tap each, and no extra question', (tester) async {
      await pumpEdit(tester, groupDoc(), editing: weekly(inSeries: false, status: null));
      await tester.ensureVisible(find.byKey(ExpenseScreen.repeatRowKey));
      await tester.tap(find.byKey(ExpenseScreen.repeatRowKey));
      await tester.pumpAndSettle();
      expect(find.text('Never'), findsWidgets);
      expect(find.text('Daily'), findsOneWidget);
      expect(find.text('Weekly'), findsOneWidget);
      expect(find.text('Monthly'), findsOneWidget);
      expect(find.text('Yearly'), findsOneWidget);
      // Pick Yearly: one tap takes it, and the row says so in words.
      await tester.tap(find.text('Yearly'));
      await tester.pumpAndSettle();
      expect(find.text('Every year'), findsOneWidget);
      expect(find.byKey(ExpenseScreen.repeatOptionsKey), findsOneWidget);
      // A one-off given a schedule in an edit asks nothing.
      await tester.enterText(find.widgetWithText(TextFormField, 'Rent'), 'Rent (new)');
      await save(tester);
      expect(updates.single['recurrence'], {'frequency': 'YEARLY', 'interval': 1, 'end': {'type': 'INDEFINITE'}});
      expect(updates.single['_scope'], isNull);
      expect(updates.single['recurrenceRule'], 'NONE');
    });

    testWidgets('every 2 weeks, 6 times: the interval and the end in the options sheet', (tester) async {
      await pumpEdit(tester, groupDoc(), editing: weekly(inSeries: false, status: null));
      await tester.tap(find.byKey(ExpenseScreen.repeatOptionsKey));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('recurrence.interval')), '2');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('recurrence.ends')));
      await tester.tap(find.byKey(const ValueKey('recurrence.ends')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('After this many times').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('recurrence.count')), '6');
      await tester.pumpAndSettle();
      // The sheet's own summary says it in words.
      expect(find.text('Every 2 weeks, 6 times'), findsWidgets);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Every 2 weeks, 6 times'), findsOneWidget);
      await save(tester);
      expect(updates.single['recurrence'], {
        'frequency': 'WEEKLY',
        'interval': 2,
        'end': {'type': 'COUNT', 'count': 6},
      });
      expect(updates.single['_scope'], isNull);
    });

    testWidgets('the interval is held between 1 and 99', (tester) async {
      await pumpEdit(tester, groupDoc(), editing: weekly(inSeries: false, status: null));
      await tester.tap(find.byKey(ExpenseScreen.repeatOptionsKey));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('recurrence.interval')), '0');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('recurrence.interval'))).controller!.text, '1');
      await tester.enterText(find.byKey(const ValueKey('recurrence.interval')), '500');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('recurrence.interval'))).controller!.text, '99');
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await save(tester);
      expect((updates.single['recurrence'] as Map)['interval'], 99);
    });

    testWidgets('ends on a date, not before the expense\'s day, and the row summarises it', (tester) async {
      await pumpEdit(tester, groupDoc(), editing: weekly(inSeries: false, status: null));
      await tester.tap(find.byKey(ExpenseScreen.repeatOptionsKey));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('recurrence.ends')));
      await tester.tap(find.byKey(const ValueKey('recurrence.ends')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('On a date').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('recurrence.endDate')));
      await tester.tap(find.byKey(const ValueKey('recurrence.endDate')));
      await tester.pumpAndSettle();
      // The picker won't go before Sep 10, 2026: a day earlier is disabled.
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Every week, until'), findsOneWidget);
      await save(tester);
      expect(updates.single['recurrence'], {
        'frequency': 'WEEKLY',
        'interval': 1,
        'end': {'type': 'DATE', 'endDate': DateTime.utc(2026, 9, 10).toIso8601String()},
      });
    });

    testWidgets('when canManageRecurrence is false the schedule shows but cannot be changed', (tester) async {
      await pumpEdit(tester, groupDoc(), editing: weekly(canManage: false));
      expect(find.text('Every week'), findsOneWidget);
      expect(tester.widget<GroupedRow>(find.byKey(ExpenseScreen.repeatOptionsKey)).onTap, isNull);
      expect(tester.widget<GroupedRow>(find.byKey(ExpenseScreen.repeatOptionsKey)).enabled, isFalse);
      // A title still edits; the schedule goes back as it was.
      await tester.enterText(find.widgetWithText(TextFormField, 'Rent'), 'Rent 2');
      await save(tester);
      await tester.tap(find.text('This and future occurrences'));
      await tester.pumpAndSettle();
      expect(updates.single['recurrence'], {'frequency': 'WEEKLY', 'interval': 1, 'end': {'type': 'INDEFINITE'}});
      expect(updates.single['title'], 'Rent 2');
    });
  });

  // -----------------------------------------------------------------------
  group('editing a series\' expense', () {
    testWidgets('asks Only this occurrence / This and future occurrences; only this sends the scope and the old schedule',
        (tester) async {
      await pumpEdit(tester, groupDoc(), editing: weekly());
      await chooseRepeat(tester, 'Yearly');
      expect(find.text('Every year'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextFormField, 'Rent'), 'Rent 2');
      await save(tester);
      expect(find.text('Update recurring expense'), findsOneWidget);
      // The schedule changed, so the choice explains it changes for this
      // and future ones; only this occurrence isn't offered.
      expect(find.text('Only this occurrence'), findsNothing);
      expect(find.text('The schedule changes only for this and future occurrences.'), findsOneWidget);
      await tester.tap(find.text('This and future occurrences'));
      await tester.pumpAndSettle();
      expect(updates.single['_scope'], 'THIS_AND_FUTURE');
      expect(updates.single['recurrence'], {'frequency': 'YEARLY', 'interval': 1, 'end': {'type': 'INDEFINITE'}});
      expect(updates.single['title'], 'Rent 2');
    });

    testWidgets('with the schedule untouched both choices are offered; Only this keeps the series schedule', (tester) async {
      await pumpEdit(tester, groupDoc(), editing: weekly());
      await tester.enterText(find.widgetWithText(TextFormField, 'Rent'), 'Rent 2');
      await save(tester);
      await tester.tap(find.text('Only this occurrence'));
      await tester.pumpAndSettle();
      expect(updates.single['_scope'], 'OCCURRENCE');
      // Its schedule goes back as it was, whatever the form had.
      expect(updates.single['recurrence'], {'frequency': 'WEEKLY', 'interval': 1, 'end': {'type': 'INDEFINITE'}});
    });

    testWidgets('cancelling the scope sheet sends nothing and stays on the form', (tester) async {
      await pumpEdit(tester, groupDoc(), editing: weekly());
      await tester.enterText(find.widgetWithText(TextFormField, 'Rent'), 'Rent 2');
      await save(tester);
      expect(find.text('Update recurring expense'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(updates, isEmpty);
      expect(find.text('Edit expense'), findsOneWidget);
    });

    testWidgets('a yearly or every-2-weeks series keeps its schedule exactly on a title-only edit', (tester) async {
      final yearly = Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Insurance',
        amountCents: 9000,
        paidBy: 'bea',
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 100), ExpenseShare(participantId: 'bea', shares: 100)],
        splitMode: SplitMode.evenly,
        paidByList: const [ExpenseShare(participantId: 'bea', shares: 100)],
        date: DateTime(2026, 9, 10),
        instant: DateTime.utc(2026, 9, 10, 12),
        timeZone: 'UTC',
        recurrenceRule: RecurrenceRule.yearly,
        recurrence: RecurrenceConfig(
            frequency: RecurrenceRule.yearly,
            interval: 2,
            end: RecurrenceEnd.date,
            endDate: DateTime(2028, 9, 10)),
        recurringSeriesId: 's1',
        recurringSeriesStatus: 'ACTIVE',
      );
      await pumpEdit(tester, groupDoc(), editing: yearly);
      expect(find.text('Every 2 years, until Sep 10, 2028'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextFormField, 'Insurance'), 'Insurance 2');
      await save(tester);
      await tester.tap(find.text('This and future occurrences'));
      await tester.pumpAndSettle();
      expect(updates.single['_scope'], 'THIS_AND_FUTURE');
      expect(updates.single['recurrence'], {
        'frequency': 'YEARLY',
        'interval': 2,
        'end': {'type': 'DATE', 'endDate': DateTime.utc(2028, 9, 10).toIso8601String()},
      });
    });

    testWidgets('a series no longer active sends no scope and the recurrence it had', (tester) async {
      await pumpEdit(tester, groupDoc(), editing: weekly(status: 'CANCELLED'));
      await tester.enterText(find.widgetWithText(TextFormField, 'Rent'), 'Rent 2');
      await save(tester);
      expect(updates.single['_scope'], isNull);
      expect(updates.single['recurrence'], {'frequency': 'WEEKLY', 'interval': 1, 'end': {'type': 'INDEFINITE'}});
    });

    testWidgets('setting Repeat to None on an active series asks a permanent confirmation, then stops it', (tester) async {
      await pumpEdit(tester, groupDoc(), editing: weekly());
      await chooseRepeat(tester, 'Never');
      await save(tester);
      expect(find.text('Stop this recurrence?'), findsOneWidget);
      expect(find.textContaining('Stopping is permanent'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(updates, isEmpty);
      await save(tester);
      await tester.tap(find.text('Stop repeating'));
      await tester.pumpAndSettle();
      expect(updates.single['_scope'], 'THIS_AND_FUTURE');
      expect(updates.single['recurrence'], isNull);
    });

    testWidgets('the cached copy of a stopped series says cancelled, and an unstopped one-off leaves the series', (tester) async {
      final db = await pumpEdit(tester, groupDoc(), editing: weekly());
      await chooseRepeat(tester, 'Never');
      await save(tester);
      await tester.tap(find.text('Stop repeating'));
      await tester.pumpAndSettle();
      final cached = db.rowToExpense((await tester.runAsync(() => db.expensesForGroup('g1')))!.single);
      expect(cached.recurringSeriesStatus, 'CANCELLED');
      expect(cached.recurrence, isNull);
      expect(cached.recurrenceRule, RecurrenceRule.none);
    });

    testWidgets('a new expense queues an every-2-weeks schedule with its end', (tester) async {
      final db = await openTestDb(tester);
      final c = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      await db.cacheGroup(banff);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ExpenseScreen(client: c, db: db, outbox: Outbox(db, c, groupId: 'g1'), group: banff),
      ));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextFormField, 'Title'), 'Gym');
      await tester.enterText(find.byKey(CurrencyCard.amountFieldKey), '50');
      await chooseRepeat(tester, 'Weekly');
      await tester.tap(find.byKey(ExpenseScreen.repeatOptionsKey));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('recurrence.interval')), '2');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('recurrence.ends')));
      await tester.tap(find.byKey(const ValueKey('recurrence.ends')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('After this many times').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('recurrence.count')), '6');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await save(tester);
      final pending = (await tester.runAsync(() => db.pendingExpenses()))!.single;
      final saved = db.rowToExpense(pending);
      expect(saved.recurrence, const RecurrenceConfig(frequency: RecurrenceRule.weekly, interval: 2, end: RecurrenceEnd.count, count: 6));
      expect(saved.recurrenceRule, RecurrenceRule.weekly);
      expect(saved.instant, isNotNull);
      expect(saved.timeZone, isNotNull);
    });
  });
}

/// The group, as a function so the fixture reads as data in each test.
Group groupDoc() => const Group(
      id: 'g1',
      name: 'Banff',
      currency: '\$',
      participants: [
        Participant(id: 'alex', name: 'Alex'),
        Participant(id: 'bea', name: 'Bea'),
      ],
    );

/// Rates without the network.
class _FixedRates extends ExchangeRates {
  _FixedRates(super.db);

  @override
  Future<ExchangeRate> rate(DateTime date, String from, String to, {bool force = false}) async =>
      ExchangeRate(rate: 0.0061, publishedOn: DateTime.utc(2026, 10, 1), source: RateSource.ecb);
}
