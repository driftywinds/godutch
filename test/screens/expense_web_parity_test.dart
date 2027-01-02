import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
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
import 'package:godutch/screens/expense_form/inline_number_field.dart';
import 'package:godutch/screens/expense_form/split_card.dart';
import 'package:godutch/screens/expense_screen.dart';
import 'package:godutch/services/device_time_zone.dart';
import 'package:godutch/services/exchange_rates.dart';
import 'package:godutch/sync/outbox.dart';
import 'package:godutch/widgets/grouped_section.dart';

import '../support/test_db.dart';

/// Editing expenses the way the web stores them: the moment paid and its
/// zone, the people who have left the group, how a currency conversion was
/// made, recurring series, and files that aren't photos.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const euro = Group(
    id: 'g4',
    name: 'Lisbon',
    currency: '€',
    currencyCode: 'EUR',
    participants: [
      Participant(id: 'alex', name: 'Alex'),
      Participant(id: 'bea', name: 'Bea'),
    ],
  );
  const plain = Group(
    id: 'g1',
    name: 'Banff',
    currency: '\$',
    participants: [
      Participant(id: 'alex', name: 'Alex'),
      Participant(id: 'bea', name: 'Bea'),
      Participant(id: 'cid', name: 'Cid'),
    ],
  );

  final updates = <Map<String, dynamic>>[];
  final deletes = <Map<String, dynamic>>[];
  final stops = <Map<String, dynamic>>[];

  Future<AppDatabase> pumpEdit(
    WidgetTester tester, {
    required Group group,
    required Expense editing,
  }) async {
    updates.clear();
    deletes.clear();
    stops.clear();
    final db = await openTestDb(tester);
    ExchangeRates.use(_FixedRates(db));
    final c = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        if (req.url.toString().contains('groups.expenses.update')) {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final input = body['0']['json'] as Map<String, dynamic>;
          updates.add({...input['expense'] as Map<String, dynamic>, '_scope': input['scope'] as Object?});
          return http.Response('[{"result":{"data":{"json":{"expenseId":"${editing.id}"}}}}]', 200);
        }
        if (req.url.toString().contains('groups.expenses.delete')) {
          deletes.add((jsonDecode(req.body) as Map<String, dynamic>)['0']['json'] as Map<String, dynamic>);
          return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
        }
        if (req.url.toString().contains('groups.expenses.stopRecurrence')) {
          stops.add((jsonDecode(req.body) as Map<String, dynamic>)['0']['json'] as Map<String, dynamic>);
          return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
        }
        throw http.ClientException('offline');
      }),
    );
    await db.cacheGroup(group);
    await db.replaceServerExpenses(group.id, [editing]);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ExpenseScreen(
        client: c,
        db: db,
        outbox: Outbox(db, c, groupId: group.id),
        group: group,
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

  Future<void> fillRequired(WidgetTester tester, {String amount = '90'}) async {
    await tester.enterText(find.widgetWithText(TextFormField, 'Title'), 'Groceries');
    await tester.enterText(find.byKey(CurrencyCard.amountFieldKey), amount);
  }

  /// Whether the open time picker has PM selected: the accessibility state
  /// of its period buttons, which the picker keeps in step with the time
  /// its OK button saves.
  bool pickerIsPm(WidgetTester tester) {
    final dialog = find.byType(Dialog);
    final pm = tester.getSemantics(find.descendant(of: dialog, matching: find.text('PM')));
    return pm.flagsCollection.isChecked.toString() == 'CheckedState.isTrue';
  }

  /// Opens the time picker on the form and types [hour]:[minute] into it,
  /// then taps the period asked for when the picker isn't on it already
  /// (tapping the selected one does nothing). A picker opened on an
  /// afternoon time stays on PM for any hour typed, 12 included.
  Future<void> pickTime(WidgetTester tester, String hour, String minute, {required bool pm}) async {
    final handle = tester.ensureSemantics();
    try {
      await tester.tap(find.byKey(const ValueKey('time.row')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Switch to text input mode'));
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      final fields = find.descendant(of: dialog, matching: find.byType(TextField));
      await tester.enterText(fields.at(0), hour);
      await tester.enterText(fields.at(1), minute);
      await tester.pump();
      // The period asked for is tapped unless it's the one already
      // selected (tapping the selected one does nothing).
      if (pickerIsPm(tester) != pm) {
        await tester.tap(find.descendant(of: dialog, matching: find.text(pm ? 'PM' : 'AM')));
        await tester.pump();
      }
      expect(pickerIsPm(tester), pm, reason: '$hour:$minute ${pm ? 'PM' : 'AM'}');
      await tester.tap(find.descendant(of: dialog, matching: find.text('OK')));
      await tester.pumpAndSettle();
    } finally {
      handle.dispose();
    }
  }

  // -----------------------------------------------------------------------
  group('A1: date, time and zone survive an edit', () {
    final parisExpense = Expense(
      id: 'e1',
      groupId: 'g1',
      title: 'Dinner',
      amountCents: 9000,
      paidBy: 'bea',
      paidFor: const [
        ExpenseShare(participantId: 'alex', shares: 100),
        ExpenseShare(participantId: 'bea', shares: 100),
      ],
      date: DateTime(2026, 9, 10),
      // 18:45 in Paris (UTC+2 in September), to the millisecond.
      instant: DateTime.utc(2026, 9, 10, 16, 45, 12, 345),
      timeZone: 'Europe/Paris',
      splitMode: SplitMode.evenly,
      paidByList: const [ExpenseShare(participantId: 'bea', shares: 100)],
    );

    testWidgets('shows the time on the expense\'s own clock, its zone under it', (tester) async {
      await pumpEdit(tester, group: plain, editing: parisExpense);
      expect(find.text('6:45 PM'), findsOneWidget);
      expect(find.text('Europe/Paris'), findsOneWidget);
      expect(find.text('Sep 10, 2026'), findsOneWidget);
    });

    testWidgets('the first expense after launch is on the phone\'s clock, not UTC', (tester) async {
      DeviceTimeZone.forgetName();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('flutter_timezone'), (_) async => 'Asia/Kolkata');
      addTearDown(() {
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(const MethodChannel('flutter_timezone'), null);
        DeviceTimeZone.useName('UTC');
      });
      final db = await openTestDb(tester);
      final c = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      await db.cacheGroup(plain);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ExpenseScreen(
          client: c,
          db: db,
          outbox: Outbox(db, c, groupId: plain.id),
          group: plain,
          activeUserId: 'alex',
          now: () => DateTime(2026, 9, 10, 18, 45),
        ),
      ));
      await tester.pumpAndSettle();
      await fillRequired(tester);
      await save(tester);
      final saved = db.rowToExpense((await tester.runAsync(() => db.expensesForGroup('g1')))!.single);
      // 18:45 in India (UTC+5:30).
      expect(saved.instant, DateTime.utc(2026, 9, 10, 13, 15));
      expect(saved.timeZone, 'Asia/Kolkata');
    });

    testWidgets('a title-only edit sends back the exact instant and zone, and caches them', (tester) async {
      final db = await pumpEdit(tester, group: plain, editing: parisExpense);
      await tester.enterText(find.widgetWithText(TextFormField, 'Dinner'), 'Dinner (fixed)');
      await save(tester);
      expect(updates.single['expenseDate'], '2026-09-10T16:45:12.345Z');
      expect(updates.single['expenseTimeZone'], 'Europe/Paris');
      expect(updates.single['title'], 'Dinner (fixed)');
      final cached = db.rowToExpense((await tester.runAsync(() => db.expensesForGroup('g1')))!.single);
      expect(cached.instant, parisExpense.instant);
      expect(cached.timeZone, 'Europe/Paris');
      expect(cached.date, DateTime(2026, 9, 10));
    });

    testWidgets('a changed time is the picked wall time in the expense\'s zone', (tester) async {
      await pumpEdit(tester, group: plain, editing: parisExpense);
      await pickTime(tester, '7', '30', pm: true); // 6:45 PM → 7:30 PM
      expect(find.text('7:30 PM'), findsOneWidget);
      await save(tester);
      // 19:30 Paris (UTC+2) is 17:30 UTC; the day stays the 10th in Paris.
      expect(updates.single['expenseDate'], DateTime.utc(2026, 9, 10, 17, 30).toIso8601String());
      expect(updates.single['expenseTimeZone'], 'Europe/Paris');
    });

    testWidgets('a changed day keeps the time the expense had, in its zone', (tester) async {
      final db = await pumpEdit(tester, group: plain, editing: parisExpense);
      await tester.tap(find.byKey(const ValueKey('date.row')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Sep 15, 2026'), findsOneWidget);
      expect(find.text('6:45 PM'), findsOneWidget);
      await save(tester);
      expect(updates.single['expenseDate'], DateTime.utc(2026, 9, 15, 16, 45).toIso8601String());
      expect(updates.single['expenseTimeZone'], 'Europe/Paris');
      final cached = db.rowToExpense((await tester.runAsync(() => db.expensesForGroup('g1')))!.single);
      expect(cached.date, DateTime(2026, 9, 15));
      expect(cached.instant, DateTime.utc(2026, 9, 15, 16, 45));
    });

    testWidgets('midnight in the expense\'s zone keeps its calendar day there', (tester) async {
      await pumpEdit(tester, group: plain, editing: parisExpense);
      await pickTime(tester, '12', '15', pm: false); // 6:45 PM; 12 swaps to AM
      await save(tester);
      // 00:15 on the 10th in Paris is 22:15 on the 9th in UTC.
      expect(updates.single['expenseDate'], DateTime.utc(2026, 9, 9, 22, 15).toIso8601String());
      expect(updates.single['expenseTimeZone'], 'Europe/Paris');
    });

    final old = Expense(
      id: 'e2',
      groupId: 'g1',
      title: 'Old',
      amountCents: 1000,
      paidBy: 'alex',
      paidFor: const [ExpenseShare(participantId: 'alex', shares: 100), ExpenseShare(participantId: 'bea', shares: 100)],
      date: DateTime(2026, 9, 10),
      splitMode: SplitMode.evenly,
      paidByList: const [ExpenseShare(participantId: 'alex', shares: 100)],
    );

    testWidgets('without a known instant it shows noon and sends none while the time isn\'t picked', (tester) async {
      await pumpEdit(tester, group: plain, editing: old);
      expect(find.text('12:00 PM'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextFormField, 'Old'), 'Older');
      await save(tester);
      // The client falls back to noon of the day in the phone's zone.
      expect(updates.single['expenseDate'], DateTime.utc(2026, 9, 10, 12).toIso8601String());
      expect(updates.single['expenseTimeZone'], 'UTC');
    });

    testWidgets('without a known instant, picking a time sends it', (tester) async {
      await pumpEdit(tester, group: plain, editing: old);
      await pickTime(tester, '9', '15', pm: false); // 12:00 PM → 9:15 AM
      await save(tester);
      expect(updates.single['expenseDate'], DateTime.utc(2026, 9, 10, 9, 15).toIso8601String());
    });

    testWidgets('a new expense starts at the current time; another day keeps the time picked', (tester) async {
      final db = await openTestDb(tester);
      final c = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      await db.cacheGroup(plain);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ExpenseScreen(client: c, db: db, outbox: Outbox(db, c, groupId: 'g1'), group: plain),
      ));
      await tester.pumpAndSettle();
      final now = DateTime.now();
      final at = MaterialLocalizations.of(tester.element(find.byType(ExpenseScreen)))
          .formatTimeOfDay(TimeOfDay(hour: now.hour, minute: now.minute), alwaysUse24HourFormat: false);
      expect(find.text(at), findsOneWidget);
      // No zone: the phone's clock.
      expect(find.text('UTC'), findsNothing);

      await pickTime(tester, '8', '15', pm: false); // now → 8:15 AM
      expect(find.text('8:15 AM'), findsOneWidget);

      final otherDay = now.day <= 20 ? 25 : 10;
      await tester.tap(find.byKey(const ValueKey('date.row')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('$otherDay'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('8:15 AM'), findsOneWidget);

      await fillRequired(tester);
      await save(tester);
      final saved = db.rowToExpense((await tester.runAsync(() => db.pendingExpenses()))!.single);
      expect(saved.timeZone, 'UTC');
      // 8:15 on the phone's zone (UTC in tests).
      expect(saved.instant, DateTime.utc(now.year, now.month, otherDay, 8, 15));
      expect(saved.date, DateTime(now.year, now.month, otherDay));
    });

    testWidgets('a new expense left on today sends the current time in the phone\'s zone', (tester) async {
      final db = await openTestDb(tester);
      final c = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      await db.cacheGroup(plain);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ExpenseScreen(client: c, db: db, outbox: Outbox(db, c, groupId: 'g1'), group: plain),
      ));
      await tester.pumpAndSettle();
      final now = DateTime.now();
      await fillRequired(tester);
      await save(tester);
      final saved = db.rowToExpense((await tester.runAsync(() => db.pendingExpenses()))!.single);
      // Within the minute the form opened.
      expect(saved.instant!.difference(DateTime.utc(now.year, now.month, now.day, now.hour, now.minute)).abs(),
          lessThan(const Duration(minutes: 2)));
      expect(saved.timeZone, 'UTC');
    });

    testWidgets('leaving the form untouched asks nothing about the time', (tester) async {
      final db = await openTestDb(tester);
      final c = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      await db.cacheGroup(plain);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => ExpenseScreen(
                  client: c,
                  db: db,
                  outbox: Outbox(db, c, groupId: 'g1'),
                  group: plain,
                  existingExpense: parisExpense,
                ),
              )),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Edit expense'), findsOneWidget);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsNothing);
      expect(find.text('Edit expense'), findsNothing);
    });
  });

  // -----------------------------------------------------------------------
  group('A2: people who left the group stay on the expense', () {
    // Dan has left: the group's participants no longer include him.
    const group = Group(
      id: 'g1',
      name: 'Banff',
      currency: '\$',
      participants: [
        Participant(id: 'alex', name: 'Alex'),
        Participant(id: 'bea', name: 'Bea'),
      ],
    );

    /// [splitMode] expense with Dan still on it.
    Expense withDan(SplitMode splitMode, {List<ExpenseShare>? paidFor, bool multiPayer = false, List<ExpenseItem> items = const [], ExpenseItemizedRemainder? remainder, String splitModeTag = ''}) =>
        Expense(
          id: 'e1',
          groupId: 'g1',
          title: 'Dinner',
          amountCents: 9000,
          paidBy: 'bea',
          paidFor: paidFor ??
              switch (splitMode) {
                SplitMode.evenly => const [
                    ExpenseShare(participantId: 'alex', shares: 100),
                    ExpenseShare(participantId: 'bea', shares: 100),
                    ExpenseShare(participantId: 'dan', shares: 100),
                  ],
                SplitMode.byShares => const [
                    ExpenseShare(participantId: 'alex', shares: 150),
                    ExpenseShare(participantId: 'bea', shares: 100),
                    ExpenseShare(participantId: 'dan', shares: 50),
                  ],
                SplitMode.byPercentage => const [
                    ExpenseShare(participantId: 'alex', shares: 5000),
                    ExpenseShare(participantId: 'bea', shares: 3000),
                    ExpenseShare(participantId: 'dan', shares: 2000),
                  ],
                SplitMode.byAmount =>
                  const [ExpenseShare(participantId: 'alex', shares: 4500), ExpenseShare(participantId: 'dan', shares: 4500)],
              },
          splitMode: splitMode,
          splitModeTag: splitModeTag,
          paidByList: multiPayer
              ? const [ExpenseShare(participantId: 'bea', shares: 6000), ExpenseShare(participantId: 'dan', shares: 3000)]
              : const [ExpenseShare(participantId: 'bea', shares: 100)],
          isMultiPayer: multiPayer,
          items: items,
          itemizedRemainder: remainder,
          date: DateTime(2026, 9, 10),
          instant: DateTime.utc(2026, 9, 10, 12),
          timeZone: 'UTC',
          formerParticipants: const [Participant(id: 'dan', name: 'Dan')],
        );

    testWidgets('Dan is offered by name, marked as having left; a new expense never has him', (tester) async {
      await pumpEdit(tester, group: group, editing: withDan(SplitMode.evenly));
      expect(find.text('Dan'), findsOneWidget);
      expect(find.text('Left the group'), findsOneWidget);
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();
      expect(updates.single['paidFor'], const [
        {'participant': 'alex', 'shares': 100},
        {'participant': 'bea', 'shares': 100},
        {'participant': 'dan', 'shares': 100},
      ]);
    });

    testWidgets('an unknown former person shows "Former member"', (tester) async {
      final e = Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Dinner',
        amountCents: 9000,
        paidBy: 'bea',
        paidFor: const [
          ExpenseShare(participantId: 'bea', shares: 100),
          ExpenseShare(participantId: 'zoe', shares: 100),
        ],
        splitMode: SplitMode.evenly,
        date: DateTime(2026, 9, 10),
        instant: DateTime.utc(2026, 9, 10, 12),
        timeZone: 'UTC',
      );
      await pumpEdit(tester, group: group, editing: e);
      expect(find.text('Former member'), findsWidgets);
      await save(tester);
      expect(updates.single['paidFor'], const [
        {'participant': 'bea', 'shares': 100},
        {'participant': 'zoe', 'shares': 100},
      ]);
    });

    testWidgets('unticking Dan takes him out of the split; ticking him again puts him back', (tester) async {
      await pumpEdit(tester, group: group, editing: withDan(SplitMode.evenly));
      Finder danSplitRow() => find.ancestor(
          of: find.descendant(of: find.byType(SplitCard), matching: find.text('Dan')),
          matching: find.byWidgetPredicate((w) => w is InkWell || w is InlineNumberField));
      bool danChecked() => tester
          .widget<Semantics>(find.ancestor(of: danSplitRow(), matching: find.byType(Semantics)).first)
          .properties
          .checked!;
      expect(danChecked(), isTrue);
      await tester.ensureVisible(danSplitRow());
      await tester.pumpAndSettle();
      await tester.tap(danSplitRow());
      await tester.pumpAndSettle();
      expect(danChecked(), isFalse);
      // Ticked again while the form is open.
      await tester.tap(danSplitRow());
      await tester.pumpAndSettle();
      expect(danChecked(), isTrue);
      await save(tester);
      expect(updates.single['paidFor'], const [
        {'participant': 'alex', 'shares': 100},
        {'participant': 'bea', 'shares': 100},
        {'participant': 'dan', 'shares': 100},
      ]);
    });

    testWidgets('Select none takes Dan out; Select all never adds him back', (tester) async {
      await pumpEdit(tester, group: group, editing: withDan(SplitMode.evenly));
      Finder danSplitRow() => find.ancestor(
          of: find.descendant(of: find.byType(SplitCard), matching: find.text('Dan')),
          matching: find.byWidgetPredicate((w) => w is InkWell || w is InlineNumberField));
      bool danChecked() => tester
          .widget<Semantics>(find.ancestor(of: danSplitRow(), matching: find.byType(Semantics)).first)
          .properties
          .checked!;
      await tester.ensureVisible(find.text('Select none'));
      await tester.tap(find.text('Select none'));
      await tester.pumpAndSettle();
      expect(danChecked(), isFalse);
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      expect(danChecked(), isFalse, reason: 'Dan has left: Select all leaves him out');
      await save(tester);
      expect(updates.single['paidFor'], const [
        {'participant': 'alex', 'shares': 100},
        {'participant': 'bea', 'shares': 100},
      ]);
    });

    for (final mode in [SplitMode.evenly, SplitMode.byShares, SplitMode.byPercentage, SplitMode.byAmount]) {
      testWidgets('a title-only edit of a ${mode.name} expense sends the same participants and shares', (tester) async {
        final e = withDan(mode);
        await pumpEdit(tester, group: group, editing: e);
        await tester.enterText(find.widgetWithText(TextFormField, 'Dinner'), 'Dinner at home');
        await save(tester);
        expect(updates.single['splitMode'], e.splitModeWireValue);
        expect(updates.single['paidFor'], [for (final s in e.paidFor) {'participant': s.participantId, 'shares': s.shares}]);
      });
    }

    testWidgets('a title-only edit of a many-payer expense keeps every payer and what each paid', (tester) async {
      final e = withDan(SplitMode.evenly, multiPayer: true);
      await pumpEdit(tester, group: group, editing: e);
      await tester.enterText(find.widgetWithText(TextFormField, 'Dinner'), 'Dinner at home');
      await save(tester);
      expect(updates.single['paidByList'], [
        {'participant': 'bea', 'shares': 6000},
        {'participant': 'dan', 'shares': 3000},
      ]);
      expect(updates.single['isMultiPayer'], true);
      expect(updates.single['paidFor'], const [
        {'participant': 'alex', 'shares': 100},
        {'participant': 'bea', 'shares': 100},
        {'participant': 'dan', 'shares': 100},
      ]);
    });

    testWidgets('a title-only edit of an itemized expense keeps its lines, leftover and shares', (tester) async {
      const items = [
        ExpenseItem(
          id: 'i1',
          title: 'Pizza',
          unitPriceCents: 6000,
          quantityMilli: 1000,
          amountCents: 6000,
          splitMode: SplitMode.byShares,
          paidFor: [
            ExpenseShare(participantId: 'alex', shares: 200),
            ExpenseShare(participantId: 'bea', shares: 100),
            ExpenseShare(participantId: 'dan', shares: 100),
          ],
        ),
      ];
      const remainder = ExpenseItemizedRemainder(
        splitMode: SplitMode.byAmount,
        allocationMode: 'CUSTOM',
        paidFor: [
          ExpenseShare(participantId: 'alex', shares: 1000),
          ExpenseShare(participantId: 'dan', shares: 2000),
        ],
      );
      // Shares with the odd cent placed by Cloud's own arithmetic.
      final e = withDan(SplitMode.byAmount,
          splitModeTag: 'ITEMIZED',
          items: items,
          remainder: remainder,
          paidFor: const [
            ExpenseShare(participantId: 'alex', shares: 5000),
            ExpenseShare(participantId: 'bea', shares: 2000),
            ExpenseShare(participantId: 'dan', shares: 2000),
          ]);
      await pumpEdit(tester, group: group, editing: e);
      await tester.enterText(find.widgetWithText(TextFormField, 'Dinner'), 'Dinner at home');
      await save(tester);
      expect(updates.single['splitMode'], 'ITEMIZED');
      expect(updates.single['paidFor'], [for (final s in e.paidFor) {'participant': s.participantId, 'shares': s.shares}]);
      final sentItems = updates.single['items'] as List;
      expect((sentItems.single as Map)['id'], 'i1');
      expect(((sentItems.single as Map)['paidFor'] as List).length, 3);
      expect(updates.single['itemizedRemainder'], {
        'splitMode': 'BY_AMOUNT',
        'allocationMode': 'CUSTOM',
        'paidFor': [
          {'participant': 'alex', 'shares': 1000},
          {'participant': 'dan', 'shares': 2000},
        ],
      });
    });

    testWidgets('the cached copy keeps what the edit didn\'t change, and the category picked replaces the old one',
        (tester) async {
      final db = await pumpEdit(tester, group: group, editing: withDan(SplitMode.byShares));
      await tester.enterText(find.widgetWithText(TextFormField, 'Dinner'), 'Dinner at home');
      // Pick another category.
      await tester.ensureVisible(find.widgetWithText(GroupedRow, 'General'));
      await tester.tap(find.widgetWithText(GroupedRow, 'General'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Search categories'), 'gro');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Groceries'));
      await tester.pumpAndSettle();
      await save(tester);
      final cached = db.rowToExpense((await tester.runAsync(() => db.expensesForGroup('g1')))!.single);
      expect(cached.title, 'Dinner at home');
      expect(cached.formerParticipants.map((p) => p.id), ['dan']);
      expect(cached.instant, DateTime.utc(2026, 9, 10, 12));
      expect(cached.timeZone, 'UTC');
      expect(cached.version, 2);
      expect(cached.canEdit, isTrue);
      // The category follows what was picked, on the wire and in the cache.
      expect(updates.single['category'], 'groceries');
      expect(cached.categoryId, 'groceries');
      expect(cached.category, 9);
    });

    testWidgets('a new expense stores the category picked as its slug', (tester) async {
      final db = await openTestDb(tester);
      final c = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      await db.cacheGroup(group);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ExpenseScreen(client: c, db: db, outbox: Outbox(db, c, groupId: 'g1'), group: group),
      ));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.widgetWithText(GroupedRow, 'General'));
      await tester.tap(find.widgetWithText(GroupedRow, 'General'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Search categories'), 'gro');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Groceries'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextFormField, 'Title'), 'Food');
      await tester.enterText(find.byKey(CurrencyCard.amountFieldKey), '30');
      // Let the form scroll the focused amount clear of the app bar (and its
      // cursor handle with it) before reaching for Save: with the amount at
      // the top the handle sits over the app bar in the overlay.
      await tester.pumpAndSettle();
      await save(tester);
      final saved = db.rowToExpense((await tester.runAsync(() => db.pendingExpenses()))!.single);
      expect(saved.categoryId, 'groceries');
      expect(saved.category, 9);
    });
  });

  // -----------------------------------------------------------------------
  group('A3: how a currency conversion was made survives an edit', () {
    /// A euro-group expense paid in yen at [rate], converted as [source].
    Expense converted(ConversionSource source, {int amountCents = 610, int originalAmountCents = 1000, double rate = 0.0061, DateTime? instant}) =>
        Expense(
          id: 'e1',
          groupId: 'g4',
          title: 'Ramen',
          amountCents: amountCents,
          paidBy: 'alex',
          paidFor: const [ExpenseShare(participantId: 'alex', shares: 100), ExpenseShare(participantId: 'bea', shares: 100)],
          splitMode: SplitMode.evenly,
          paidByList: const [ExpenseShare(participantId: 'alex', shares: 100)],
          date: DateTime(2026, 10, 1),
          instant: instant ?? DateTime.utc(2026, 10, 1, 12),
          timeZone: 'UTC',
          originalAmountCents: originalAmountCents,
          originalCurrency: 'JPY',
          conversionRate: rate,
          conversionSource: source,
        );

    testWidgets('an exchange conversion sends exchange back when nothing about it changes', (tester) async {
      await pumpEdit(tester, group: euro, editing: converted(ConversionSource.exchange));
      await tester.enterText(find.widgetWithText(TextFormField, 'Ramen'), 'Ramen and gyoza');
      await save(tester);
      expect(updates.single['conversion'], {'type': 'exchange', 'currency': 'JPY'});
      expect(updates.single['amount'], 1000);
    });

    testWidgets('changing only the original amount of an exchange conversion keeps exchange', (tester) async {
      await pumpEdit(tester, group: euro, editing: converted(ConversionSource.exchange));
      await tester.enterText(find.byKey(CurrencyCard.amountFieldKey), '2000');
      await tester.pumpAndSettle();
      await save(tester);
      expect(updates.single['conversion'], {'type': 'exchange', 'currency': 'JPY'});
      expect(updates.single['amount'], 2000);
      // The group total shown is the estimate the rate gives.
      expect(updates.single['conversion'].containsKey('rate'), isFalse);
    });

    testWidgets('changing the day of an exchange conversion keeps exchange', (tester) async {
      await pumpEdit(tester, group: euro, editing: converted(ConversionSource.exchange));
      await tester.tap(find.byKey(const ValueKey('date.row')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await save(tester);
      expect(updates.single['conversion'], {'type': 'exchange', 'currency': 'JPY'});
      expect(updates.single['expenseDate'], DateTime.utc(2026, 10, 15, 12).toIso8601String());
    });

    testWidgets('typing a rate by hand turns an exchange conversion into custom', (tester) async {
      await pumpEdit(tester, group: euro, editing: converted(ConversionSource.exchange));
      await tester.enterText(find.byKey(CurrencyCard.rateFieldKey), '164');
      await tester.pumpAndSettle();
      await save(tester);
      expect(updates.single['conversion'], {'type': 'custom', 'currency': 'JPY', 'rate': closeTo(1 / 164, 1e-9)});
    });

    testWidgets('an exact conversion keeps its group amount and sends exact', (tester) async {
      // Paid ¥1000, typed as €6.25 in the group's currency.
      final e = converted(ConversionSource.exact, amountCents: 625, rate: 0.00625);
      await pumpEdit(tester, group: euro, editing: e);
      expect(find.text('€6.25'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextFormField, 'Ramen'), 'Ramen and gyoza');
      await save(tester);
      expect(updates.single['conversion'], {'type': 'exact', 'currency': 'JPY', 'amount': 625});
      expect(updates.single['amount'], 1000);
    });

    testWidgets('changing the day of an exact conversion keeps its typed group amount and sends exact', (tester) async {
      final e = converted(ConversionSource.exact, amountCents: 625, rate: 0.00625);
      await pumpEdit(tester, group: euro, editing: e);
      expect(find.text('€6.25'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('date.row')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('€6.25'), findsOneWidget);
      await save(tester);
      expect(updates.single['conversion'], {'type': 'exact', 'currency': 'JPY', 'amount': 625});
      expect(updates.single['expenseDate'], DateTime.utc(2026, 10, 15, 12).toIso8601String());
    });

    testWidgets('editing the rate of an exact conversion makes it custom', (tester) async {
      final e = converted(ConversionSource.exact, amountCents: 625, rate: 0.00625);
      await pumpEdit(tester, group: euro, editing: e);
      await tester.enterText(find.byKey(CurrencyCard.rateFieldKey), '164');
      await tester.pumpAndSettle();
      await save(tester);
      final conversion = updates.single['conversion'] as Map<String, dynamic>;
      expect(conversion['type'], 'custom');
      expect(conversion['rate'], closeTo(1 / 164, 1e-9));
    });

    testWidgets('editing only the original amount of an exact conversion recomputes with the same rate, as custom',
        (tester) async {
      final e = converted(ConversionSource.exact, amountCents: 625, rate: 0.00625);
      await pumpEdit(tester, group: euro, editing: e);
      await tester.enterText(find.byKey(CurrencyCard.amountFieldKey), '2000');
      await tester.pumpAndSettle();
      await save(tester);
      expect(updates.single['conversion'], {'type': 'custom', 'currency': 'JPY', 'rate': 0.00625});
      expect(updates.single['amount'], 2000);
    });

    testWidgets('a custom conversion stays custom on a title-only edit, rate as stored', (tester) async {
      await pumpEdit(tester, group: euro, editing: converted(ConversionSource.custom, rate: 0.00565));
      await tester.enterText(find.widgetWithText(TextFormField, 'Ramen'), 'Ramen and gyoza');
      await save(tester);
      expect(updates.single['conversion'], {'type': 'custom', 'currency': 'JPY', 'rate': 0.00565});
    });

    testWidgets('an exchange conversion edited to the group\'s currency clears it, and the cache with it', (tester) async {
      final db = await pumpEdit(tester, group: euro, editing: converted(ConversionSource.exchange));
      await tester.tap(find.widgetWithText(GroupedRow, 'Paid in'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Search currency...'), 'Euro');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Euro (EUR)'));
      await tester.pumpAndSettle();
      await save(tester);
      expect(updates.single.containsKey('conversion'), isFalse);
      expect(updates.single['amount'], 610);
      final cached = db.rowToExpense((await tester.runAsync(() => db.expensesForGroup('g4')))!.single);
      expect(cached.originalCurrency, isNull);
      expect(cached.originalAmountCents, isNull);
      expect(cached.conversionRate, isNull);
      expect(cached.conversionSource, isNull);
    });

    testWidgets('a new expense in another currency stores and sends custom, with the rate looked up', (tester) async {
      final db = await openTestDb(tester);
      ExchangeRates.use(_FixedRates(db));
      final c = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      await db.cacheGroup(euro);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ExpenseScreen(client: c, db: db, outbox: Outbox(db, c, groupId: 'g4'), group: euro),
      ));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextFormField, 'Title'), 'Groceries');
      await tester.tap(find.widgetWithText(GroupedRow, 'Paid in'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Search currency...'), 'Yen');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Japanese Yen (JPY)'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(CurrencyCard.amountFieldKey), '1000');
      await tester.pumpAndSettle();
      await save(tester);
      final saved = db.rowToExpense((await tester.runAsync(() => db.pendingExpenses()))!.single);
      expect(saved.conversionSource, ConversionSource.custom);
      expect(saved.conversionRate, closeTo(1 / 163.934, 1e-12));
      expect(saved.originalCurrency, 'JPY');
    });
  });
}

/// Rates without the network: JPY → EUR at 0.0061.
class _FixedRates extends ExchangeRates {
  _FixedRates(super.db);

  @override
  Future<ExchangeRate> rate(DateTime date, String from, String to, {bool force = false}) async =>
      ExchangeRate(rate: 0.0061, publishedOn: DateTime.utc(2026, 10, 1), source: RateSource.ecb);
}
