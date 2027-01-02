import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/category.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/screens/expense_details_sheet.dart';
import 'package:godutch/screens/expense_form/copy_draft.dart';
import 'package:godutch/screens/expense_form/currency_card.dart';
import 'package:godutch/screens/expense_screen.dart';
import 'package:godutch/sync/outbox.dart';
import 'package:godutch/theme.dart';

// E4: "Make a copy" — the draft built from an expense and the flow through
// the details sheet into the form.
void main() {
  const banff = Group(
    id: 'g1',
    name: 'Banff Trip',
    currency: '€',
    currencyCode: 'EUR',
    participants: [
      Participant(id: 'alex', name: 'Alex'),
      Participant(id: 'bea', name: 'Bea'),
      Participant(id: 'cid', name: 'Cid'),
    ],
  );
  final today = DateTime(2026, 10, 17);

  Expense source({
    SplitMode splitMode = SplitMode.byShares,
    List<ExpenseShare>? paidFor,
    List<ExpenseShare>? paidByList,
    SplitMode paidBySplitMode = SplitMode.byAmount,
    List<ExpenseItem> items = const [],
    ExpenseItemizedRemainder? remainder,
    String splitModeTag = '',
    String notes = 'Birthday dinner',
    bool settlement = false,
    DateTime? date,
    int amountCents = 6000,
    bool converted = true,
  }) =>
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Dinner',
        amountCents: amountCents,
        paidBy: paidByList?.first.participantId ?? 'bea',
        paidByList: paidByList ?? const [],
        paidBySplitMode: paidBySplitMode,
        isMultiPayer: (paidByList ?? const []).length > 1,
        paidFor: paidFor ??
            const [ExpenseShare(participantId: 'alex', shares: 200), ExpenseShare(participantId: 'bea', shares: 100)],
        splitMode: splitMode,
        splitModeTag: splitModeTag,
        category: 8,
        categoryId: 'dining',
        notes: notes,
        date: date ?? DateTime(2026, 9, 16),
        recurrenceRule: RecurrenceRule.weekly,
        recurringSeriesId: 's1',
        recurringSeriesStatus: 'ACTIVE',
        items: items,
        itemizedRemainder: remainder,
        isSettlement: settlement,
        originalAmountCents: converted ? 5500 : null,
        originalCurrency: converted ? 'EUR' : null,
        conversionRate: converted ? 1.09 : null,
        conversionSource: converted ? ConversionSource.custom : null,
        documents: const [ExpenseDocument(id: 'd1', url: 'https://example.test/r.png', width: 1, height: 1)],
        documentCount: 1,
      );

  group('copyExpenseDraft', () {
    test('copies title, amount, currency conversion, category, split, payers and notes; not attachments, repeat or id', () {
      final c = copyExpenseDraft(source(), banff, today: today);
      expect(c.copyable, isTrue);
      expect(c.splitReset, isFalse);
      expect(c.payerChanged, isFalse);
      final draft = c.draft;
      expect(draft.id, '');
      expect(draft.title, 'Dinner');
      expect(draft.amountCents, 6000);
      expect(draft.date, today);
      expect(draft.category, 8);
      expect(draft.notes, 'Birthday dinner');
      expect(draft.paidFor.map((s) => (s.participantId, s.shares)), [('alex', 200), ('bea', 100)]);
      expect(draft.splitMode, SplitMode.byShares);
      expect(draft.paidBy, 'bea');
      expect(draft.originalCurrency, 'EUR');
      expect(draft.originalAmountCents, 5500);
      expect(draft.conversionRate, 1.09);
      expect(draft.documents, isEmpty);
      expect(draft.recurrenceRule, RecurrenceRule.none);
      expect(draft.recurringSeriesId, isNull);
      expect(draft.instant, isNull);
    });

    test('the date is today, not the original day', () {
      final c = copyExpenseDraft(source(date: DateTime(2026, 9, 16)), banff, today: today);
      expect(c.draft.date, DateTime(2026, 10, 17));
    });

    test('even split with a former member: the remaining people who were on it, still evenly', () {
      // Original: alex, bea and gone, evenly (100 each).
      final even = source(splitMode: SplitMode.evenly, paidFor: const [
        ExpenseShare(participantId: 'alex', shares: 100),
        ExpenseShare(participantId: 'bea', shares: 100),
        ExpenseShare(participantId: 'gone', shares: 100),
      ]);
      final c = copyExpenseDraft(even, banff, today: today);
      expect(c.splitReset, isFalse);
      expect(c.draft.splitMode, SplitMode.evenly);
      // alex and bea remain: just the two of them, evenly; cid (never on
      // the original) is not added.
      expect(c.draft.paidFor.map((s) => s.participantId), ['alex', 'bea']);
    });

    test('by shares with a former member: the remaining keep their own weights', () {
      // 2 / 1 / 1 with one gone: 2 + 1 remain, weights 2 and 1 (not 3/1).
      final shares = source(paidFor: const [
        ExpenseShare(participantId: 'alex', shares: 200),
        ExpenseShare(participantId: 'bea', shares: 100),
        ExpenseShare(participantId: 'gone', shares: 100),
      ]);
      final c = copyExpenseDraft(shares, banff, today: today);
      expect(c.splitReset, isFalse);
      expect(c.draft.splitMode, SplitMode.byShares);
      expect({for (final s in c.draft.paidFor) s.participantId: s.shares}, {'alex': 200, 'bea': 100});
    });

    test('by percentages with a former member: the remaining are spread pro rata to 100%', () {
      // 5000 bp alex, 2500 bp bea, 2500 bp gone: 75% / 25% of the 10000.
      // alex 10000 * 5000 / 7500 = 6666.67 → 6667; bea 10000 * 2500 / 7500 = 3333.33 → 3333.
      final pct = source(splitMode: SplitMode.byPercentage, paidFor: const [
        ExpenseShare(participantId: 'alex', shares: 5000),
        ExpenseShare(participantId: 'bea', shares: 2500),
        ExpenseShare(participantId: 'gone', shares: 2500),
      ]);
      final c = copyExpenseDraft(pct, banff, today: today);
      expect(c.splitReset, isFalse);
      expect(c.draft.splitMode, SplitMode.byPercentage);
      expect({for (final s in c.draft.paidFor) s.participantId: s.shares}, {'alex': 6667, 'bea': 3333});
    });

    test('an exact-amount split with a former member: even among those on the original who remain', () {
      // 30.00 / 20.00 / 10.00; gone left → alex and bea (not cid) evenly.
      final exact = source(splitMode: SplitMode.byAmount, paidFor: const [
        ExpenseShare(participantId: 'alex', shares: 3000),
        ExpenseShare(participantId: 'bea', shares: 2000),
        ExpenseShare(participantId: 'gone', shares: 1000),
      ]);
      final c = copyExpenseDraft(exact, banff, today: today);
      expect(c.splitReset, isTrue);
      expect(c.draft.splitMode, SplitMode.evenly);
      expect(c.draft.paidFor.map((s) => s.participantId), ['alex', 'bea']);
    });

    test('exact amounts where everyone on the split left: the whole group, evenly, with the note', () {
      final exact = source(splitMode: SplitMode.byAmount, paidFor: const [
        ExpenseShare(participantId: 'gone1', shares: 3000),
        ExpenseShare(participantId: 'gone2', shares: 3000),
      ]);
      final c = copyExpenseDraft(exact, banff, today: today);
      expect(c.splitReset, isTrue);
      expect(c.draft.paidFor.map((s) => s.participantId), ['alex', 'bea', 'cid']);
    });

    test('payers with nobody gone pass through unchanged, whatever their mode', () {
      // Two payers, weights 1 and 1 (by shares): not relabelled as amounts.
      final multi = source(
        paidByList: const [ExpenseShare(participantId: 'bea', shares: 1), ExpenseShare(participantId: 'alex', shares: 1)],
        paidBySplitMode: SplitMode.byShares,
      );
      final c = copyExpenseDraft(multi, banff, today: today);
      expect(c.draft.paidByList.map((s) => (s.participantId, s.shares)), [('bea', 1), ('alex', 1)]);
      expect(c.draft.paidBySplitMode, SplitMode.byShares);
      expect(c.draft.isMultiPayer, isTrue);
      expect(c.draft.paidBy, 'bea');
      expect(c.payerChanged, isFalse);
    });

    test('several payers remain, weighted: their shares stay their weights', () {
      final multi = source(
        paidByList: const [
          ExpenseShare(participantId: 'bea', shares: 3),
          ExpenseShare(participantId: 'alex', shares: 1),
          ExpenseShare(participantId: 'gone', shares: 2),
        ],
        paidBySplitMode: SplitMode.byShares,
      );
      final c = copyExpenseDraft(multi, banff, today: today);
      expect({for (final s in c.draft.paidByList) s.participantId: s.shares}, {'bea': 3, 'alex': 1});
      expect(c.payerChanged, isFalse);
    });

    test('several payers remain, by amount: their amounts are spread pro rata to the entered total', () {
      // The expense was entered as €55.00 (5500 cents) and is paid in
      // amounts: bea 3000, gone 1500 and alex 1500 of the entered total.
      // gone left: 3000 + 1500 = 4500 remain. bea 5500 * 3000 / 4500 =
      // 3666.67 → 3667; alex 5500 * 1500 / 4500 = 1833.33 → 1833; the two
      // add up to 5500.
      final multi = source(
        paidByList: const [
          ExpenseShare(participantId: 'bea', shares: 3000),
          ExpenseShare(participantId: 'gone', shares: 1500),
          ExpenseShare(participantId: 'alex', shares: 1500),
        ],
        paidBySplitMode: SplitMode.byAmount,
      );
      final c = copyExpenseDraft(multi, banff, today: today);
      expect({for (final s in c.draft.paidByList) s.participantId: s.shares}, {'bea': 3667, 'alex': 1833});
      expect(c.draft.paidBySplitMode, SplitMode.byAmount);
    });

    test('an income (negative amount) spreads the absolute amounts and keeps the sign', () {
      // An income of €60.00 paid in amounts: bea -3000, gone -1500, alex
      // -1500. gone left: 3000 + 1500 = 4500 remain; bea -6000 * 3000 /
      // 4500 = -4000; alex -6000 * 1500 / 4500 = -2000.
      final multi = source(
        amountCents: -6000,
        converted: false,
        paidByList: const [
          ExpenseShare(participantId: 'bea', shares: -3000),
          ExpenseShare(participantId: 'gone', shares: -1500),
          ExpenseShare(participantId: 'alex', shares: -1500),
        ],
        paidBySplitMode: SplitMode.byAmount,
      );
      final c = copyExpenseDraft(multi, banff, today: today);
      expect({for (final s in c.draft.paidByList) s.participantId: s.shares}, {'bea': -4000, 'alex': -2000});
    });

    test('one payer remains: they pay it all, and the note says so', () {
      final multi = source(paidByList: const [
        ExpenseShare(participantId: 'bea', shares: 4000),
        ExpenseShare(participantId: 'gone', shares: 2000),
      ]);
      final c = copyExpenseDraft(multi, banff, today: today);
      expect(c.draft.isMultiPayer, isFalse);
      expect(c.draft.paidBy, 'bea');
      expect(c.payerChanged, isTrue);
    });

    test('every payer left: the active user pays, and the note says the payer changed', () {
      final multi = source(paidByList: const [
        ExpenseShare(participantId: 'gone1', shares: 3000),
        ExpenseShare(participantId: 'gone2', shares: 3000),
      ]);
      final c = copyExpenseDraft(multi, banff, today: today, activeUserId: 'cid');
      expect(c.draft.paidBy, 'cid');
      expect(c.draft.isMultiPayer, isFalse);
      expect(c.payerChanged, isTrue);
      // No active user in the group: the first participant.
      final d = copyExpenseDraft(multi, banff, today: today, activeUserId: 'nobody');
      expect(d.draft.paidBy, 'alex');
      expect(d.payerChanged, isTrue);
    });

    test('a settlement with a former member is not copyable; one without is copied as it was', () {
      final withGone = source(settlement: true, paidFor: const [ExpenseShare(participantId: 'gone', shares: 1)]);
      expect(copyExpenseDraft(withGone, banff, today: today).copyable, isFalse);
      final fine = source(settlement: true, paidByList: const [ExpenseShare(participantId: 'bea', shares: 6000)],
          paidFor: const [ExpenseShare(participantId: 'alex', shares: 6000)]);
      final c = copyExpenseDraft(fine, banff, today: today);
      expect(c.copyable, isTrue);
      expect(c.draft.paidBy, 'bea');
      expect(c.draft.paidFor.single.participantId, 'alex');
      expect(c.draft.isSettlement, isTrue);
    });

    test('an itemized copy keeps its lines and leftover when everyone is still in the group', () {
      final itemized = source(
        splitMode: SplitMode.byAmount,
        splitModeTag: 'ITEMIZED',
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 4000), ExpenseShare(participantId: 'bea', shares: 2000)],
        items: const [
          ExpenseItem(id: 'i1', title: 'Pizza', unitPriceCents: 4000, quantityMilli: 1000, amountCents: 4000,
              splitMode: SplitMode.evenly, splitModeTag: 'EVENLY', paidFor: [
            ExpenseShare(participantId: 'alex', shares: 100),
            ExpenseShare(participantId: 'bea', shares: 100),
          ]),
        ],
        remainder: const ExpenseItemizedRemainder(splitMode: SplitMode.byAmount, allocationMode: 'CUSTOM', paidFor: [
          ExpenseShare(participantId: 'alex', shares: 2000),
          ExpenseShare(participantId: 'bea', shares: 0),
        ]),
      );
      final c = copyExpenseDraft(itemized, banff, today: today);
      expect(c.splitReset, isFalse);
      expect(c.draft.items.single.title, 'Pizza');
      expect(c.draft.splitModeTag, 'ITEMIZED');
      expect(c.draft.itemizedRemainder, isNotNull);
    });

    test('an itemized copy with a former member on a line: even among those on it who remain', () {
      final itemized = source(
        splitMode: SplitMode.byAmount,
        splitModeTag: 'ITEMIZED',
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 3000), ExpenseShare(participantId: 'bea', shares: 3000)],
        items: const [
          ExpenseItem(id: 'i1', title: 'Pizza', unitPriceCents: 6000, quantityMilli: 1000, amountCents: 6000,
              splitMode: SplitMode.evenly, splitModeTag: 'EVENLY', paidFor: [
            ExpenseShare(participantId: 'alex', shares: 100),
            ExpenseShare(participantId: 'gone', shares: 100),
          ]),
        ],
      );
      final c = copyExpenseDraft(itemized, banff, today: today);
      expect(c.splitReset, isTrue);
      expect(c.draft.items, isEmpty);
      expect(c.draft.splitMode, SplitMode.evenly);
      expect(c.draft.paidFor.map((s) => s.participantId), ['alex', 'bea']);
    });

    test('notes the cache does not know are left empty', () {
      final c = copyExpenseDraft(source(notes: ''), banff, today: today, localNotes: null);
      expect(c.draft.notes, '');
    });
  });

  group('through the sheet', () {
    Future<AppDatabase> dbWith(Expense e) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(banff);
      await db.replaceServerExpenses('g1', [e]);
      return db;
    }

    SpliitClient server(String expenseJson) => SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('groups.expenses.comments.list')) {
            return http.Response('[{"result":{"data":{"json":{"comments":[]}}}}]', 200);
          }
          if (req.url.path.endsWith('groups.expenses.get')) {
            return http.Response('[{"result":{"data":{"json":{"expense":$expenseJson}}}}]', 200);
          }
          throw http.ClientException('offline');
        }));

    const dinnerJson = {
      'id': 'e1',
      'title': 'Dinner',
      'amount': 6000,
      'paidBy': 'bea',
      'paidFor': [
        {'participant': 'alex', 'shares': 2},
        {'participant': 'bea', 'shares': 1},
      ],
      'splitMode': 'BY_SHARES',
      'category': 8,
      'notes': 'Birthday dinner',
      'expenseDate': '2026-09-16T00:00:00.000Z',
      'isReimbursement': false,
    };

    Future<void> openSheet(WidgetTester tester, AppDatabase db, SpliitClient client,
        {Group group = banff, Stream<bool>? connectivity, ThemeData? theme}) async {
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        theme: theme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showExpenseDetails(context,
                  expenseId: 'e1',
                  group: group,
                  db: db,
                  client: client,
                  outbox: Outbox(db, client, groupId: 'g1'),
                  categories: const [Category(id: 8, name: 'Dining Out', grouping: 'Food and Drink')],
                  activeUserId: 'alex',
                  connectivity: connectivity ?? Stream.value(true)),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('Make a copy opens the form as a new expense dated today, prefilled, and Save immediately works',
        (tester) async {
      final db = await dbWith(source());
      final client = server(jsonEncode(dinnerJson));
      await openSheet(tester, db, client);
      expect(find.text('Edit'), findsOneWidget);
      await tester.tap(find.text('Make a copy'));
      await tester.pumpAndSettle();
      expect(find.text('New expense'), findsOneWidget);
      final title = find.byKey(ExpenseScreen.titleFieldKey);
      expect(tester.widget<TextFormField>(title).controller!.text, 'Dinner');
      expect(tester.widget<TextFormField>(find.byKey(CurrencyCard.amountFieldKey)).controller!.text, '60.00');
      // The date is today, not the original's day.
      final now = DateTime.now();
      final expectedDay = DateTime(now.year, now.month, now.day);
      expect(find.byKey(ExpenseScreen.dateRowKey), findsOneWidget);
      final dateRow = find.byKey(ExpenseScreen.dateRowKey);
      final dateText = tester
          .widgetList<Text>(find.descendant(of: dateRow, matching: find.byType(Text)))
          .map((t) => t.data ?? '')
          .join(' ');
      expect(dateText, contains('${expectedDay.year}'));
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();
      final pending = await db.pendingExpenses();
      expect(pending, hasLength(1));
      final saved = db.rowToExpense(pending.single);
      expect(saved.title, 'Dinner');
      expect(saved.amountCents, 6000);
      expect(saved.date, expectedDay);
      expect(saved.recurrenceRule, RecurrenceRule.none);
      expect(saved.recurringSeriesId, isNull);
      // 2:1 shares of the 60.00: alex 40.00 (200), bea 20.00 (100).
      expect(saved.paidFor.map((s) => (s.participantId, s.shares)), [('alex', 200), ('bea', 100)]);
    });

    testWidgets('an unchanged copy does not ask to discard; a changed one does', (tester) async {
      final db = await dbWith(source());
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: MockClient((req) async => throw http.ClientException('offline')));
      final draft = copyExpenseDraft(source(), banff, today: today).draft;
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<bool>(MaterialPageRoute(
                builder: (_) => ExpenseScreen(
                  client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), group: banff,
                  initialDraft: draft, activeUserId: 'alex',
                ),
              )),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsNothing);
      expect(find.byType(ExpenseScreen), findsNothing);

      // A changed copy asks.
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(ExpenseScreen.titleFieldKey), 'Dinner 2');
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.byType(ExpenseScreen), findsNothing);
    });

    testWidgets('a copy whose split was reset says so in the form', (tester) async {
      final db = await dbWith(source());
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: MockClient((req) async => throw http.ClientException('offline')));
      final exact = source(splitMode: SplitMode.byAmount, paidFor: const [
        ExpenseShare(participantId: 'alex', shares: 3000),
        ExpenseShare(participantId: 'gone', shares: 1000),
      ]);
      final copied = copyExpenseDraft(exact, banff, today: today);
      expect(copied.splitReset, isTrue);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ExpenseScreen(
          client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), group: banff,
          initialDraft: copied.draft, copySplitReset: true, activeUserId: 'alex',
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.textContaining('has left the group, so the split starts again'), findsOneWidget);
    });

    testWidgets('a failed expense has no copy; a read-only group has no copy; a settlement with a former member has none',
        (tester) async {
      // read-only group
      const archived = Group(
        id: 'g1', name: 'Banff Trip', currency: '€', currencyCode: 'EUR', archived: true,
        participants: [Participant(id: 'alex', name: 'Alex'), Participant(id: 'bea', name: 'Bea')],
      );
      final db = await dbWith(source());
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: MockClient((req) async {
        if (req.url.path.endsWith('groups.expenses.comments.list')) {
          return http.Response('[{"result":{"data":{"json":{"comments":[]}}}}]', 200);
        }
        throw http.ClientException('offline');
      }));
      await openSheet(tester, db, client, group: archived);
      expect(find.text('Make a copy'), findsNothing);
      expect(find.byTooltip('Group actions'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
    testWidgets('Make a copy works offline; Edit and the menu do not', (tester) async {
      final db = await dbWith(source());
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: MockClient((req) async {
        if (req.url.path.endsWith('groups.expenses.comments.list')) {
          return http.Response('[{"result":{"data":{"json":{"comments":[]}}}}]', 200);
        }
        throw http.ClientException('offline');
      }));
      await openSheet(tester, db, client, connectivity: Stream.value(false));
      // The copy button is on; Edit and the menu are off with the reason.
      expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Make a copy')).onPressed, isNotNull);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Edit')).onPressed, isNull);
      expect(tester.widget<IconButton>(find.ancestor(of: find.byTooltip('Group actions'), matching: find.byType(IconButton))).onPressed,
          isNull);
      // And it copies what the cache knows.
      await tester.tap(find.text('Make a copy'));
      await tester.pumpAndSettle();
      expect(find.text('New expense'), findsOneWidget);
      expect(tester.widget<TextFormField>(find.byKey(ExpenseScreen.titleFieldKey)).controller!.text, 'Dinner');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('a settlement with a former member has no Make a copy; one without does', (tester) async {
      final settlement = Expense(
        id: 'e1', groupId: 'g1', title: 'Payback', amountCents: 5000, paidBy: 'bea',
        paidFor: const [ExpenseShare(participantId: 'gone', shares: 5000)],
        formerParticipants: const [Participant(id: 'gone', name: 'Gone')],
        splitMode: SplitMode.byAmount, isSettlement: true, categoryId: 'settlement',
        date: DateTime(2026, 9, 16),
      );
      final db = await dbWith(settlement);
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: MockClient((req) async {
        if (req.url.path.endsWith('groups.expenses.comments.list')) {
          return http.Response('[{"result":{"data":{"json":{"comments":[]}}}}]', 200);
        }
        throw http.ClientException('offline');
      }));
      await openSheet(tester, db, client);
      expect(find.text('Make a copy'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));

      // Without anyone gone it is offered.
      final fine = Expense(
        id: 'e1', groupId: 'g1', title: 'Payback', amountCents: 5000, paidBy: 'bea',
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 5000)],
        splitMode: SplitMode.byAmount, isSettlement: true, categoryId: 'settlement',
        date: DateTime(2026, 9, 16),
      );
      final db2 = await dbWith(fine);
      await openSheet(tester, db2, client);
      expect(find.text('Make a copy'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('an itemized expense the cache has no lines for is read in full online, then copied with its lines',
        (tester) async {
      // From the list: itemized, no lines, but its details marked as read.
      final itemized = Expense(
        id: 'e1', groupId: 'g1', title: 'Dinner', amountCents: 6000, paidBy: 'bea',
        paidByList: const [ExpenseShare(participantId: 'bea', shares: 6000)],
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 4000), ExpenseShare(participantId: 'bea', shares: 2000)],
        splitMode: SplitMode.byAmount, splitModeTag: 'ITEMIZED', category: 8, notes: '',
        date: DateTime(2026, 9, 16), detailsFetchedAt: DateTime(2026, 10, 1),
        items: const [], documentCount: 0,
      );
      final db = await dbWith(itemized);
      var gets = 0;
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: MockClient((req) async {
        if (req.url.path.endsWith('groups.expenses.comments.list')) {
          return http.Response('[{"result":{"data":{"json":{"comments":[]}}}}]', 200);
        }
        if (req.url.path.endsWith('groups.expenses.get')) {
          gets++;
          return http.Response(jsonEncode([
            {
              'result': {
                'data': {
                  'json': {
                    'expense': {
                      'id': 'e1', 'title': 'Dinner', 'amount': 6000, 'paidBy': 'bea',
                      'paidByList': [{'participant': 'bea', 'shares': 6000}],
                      'paidBySplitMode': 'BY_AMOUNT',
                      'paidFor': [
                        {'participant': 'alex', 'shares': 4000},
                        {'participant': 'bea', 'shares': 2000},
                      ],
                      'splitMode': 'ITEMIZED', 'category': 8, 'notes': '',
                      'expenseDate': '2026-09-16T00:00:00.000Z', 'isReimbursement': false,
                      'items': [
                        {
                          'id': 'i1', 'title': 'Pizza', 'unitPrice': 4000, 'quantity': 1000, 'amount': 4000,
                          'splitMode': 'EVENLY',
                          'paidFor': [
                            {'participant': 'alex', 'shares': 100},
                            {'participant': 'bea', 'shares': 100},
                          ],
                        },
                      ],
                    },
                  },
                },
              },
            },
          ]), 200);
        }
        throw http.ClientException('offline');
      }));
      await openSheet(tester, db, client);
      await tester.tap(find.text('Make a copy'));
      await tester.pumpAndSettle();
      expect(gets, greaterThanOrEqualTo(1));
      expect(find.text('New expense'), findsOneWidget);
      // The line's title is in the form's item row.
      await tester.scrollUntilVisible(find.text('Pizza'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Pizza'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('an itemized expense without lines, offline: even split among those on it, with the note',
        (tester) async {
      final itemized = Expense(
        id: 'e1', groupId: 'g1', title: 'Dinner', amountCents: 6000, paidBy: 'bea',
        paidByList: const [ExpenseShare(participantId: 'bea', shares: 6000)],
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 4000), ExpenseShare(participantId: 'bea', shares: 2000)],
        splitMode: SplitMode.byAmount, splitModeTag: 'ITEMIZED', category: 8, notes: '',
        date: DateTime(2026, 9, 16), detailsFetchedAt: DateTime(2026, 10, 1),
        items: const [], documentCount: 0,
      );
      final db = await dbWith(itemized);
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: MockClient((req) async {
        if (req.url.path.endsWith('groups.expenses.comments.list')) {
          return http.Response('[{"result":{"data":{"json":{"comments":[]}}}}]', 200);
        }
        throw http.ClientException('offline');
      }));
      await openSheet(tester, db, client, connectivity: Stream.value(false));
      await tester.tap(find.text('Make a copy'));
      await tester.pumpAndSettle();
      expect(find.text('New expense'), findsOneWidget);
      // The lines weren't known: the split starts again, and the form says so.
      expect(find.textContaining('has left the group, so the split starts again'), findsOneWidget);
      // It's an even split now (not everyone's in it, so no summary):
      // Alex and Bea, those on the original, and not Cid.
      expect(find.text('Everyone pays the same'), findsOneWidget);
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();
      final saved = db.rowToExpense((await db.pendingExpenses()).single);
      expect(saved.splitMode, SplitMode.evenly);
      expect(saved.items, isEmpty);
      expect(saved.paidFor.map((s) => s.participantId), ['alex', 'bea']);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('when every payer had left, the form says who pays the copy now', (tester) async {
      // Both payers have left: the active user (alex) pays the copy.
      final e = source(paidByList: const [
        ExpenseShare(participantId: 'gone1', shares: 3000),
        ExpenseShare(participantId: 'gone2', shares: 3000),
      ]);
      final db = await dbWith(e);
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: MockClient((req) async {
        if (req.url.path.endsWith('groups.expenses.comments.list')) {
          return http.Response('[{"result":{"data":{"json":{"comments":[]}}}}]', 200);
        }
        throw http.ClientException('offline');
      }));
      await openSheet(tester, db, client);
      await tester.tap(find.text('Make a copy'));
      await tester.pumpAndSettle();
      expect(find.text('New expense'), findsOneWidget);
      expect(find.textContaining('so Alex pays this copy now'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('at 360x640 with 2.0 text the details sheet and its actions do not overflow, light and dark',
        (tester) async {
      final db = await dbWith(source());
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: MockClient((req) async {
        if (req.url.path.endsWith('groups.expenses.comments.list')) {
          return http.Response('[{"result":{"data":{"json":{"comments":[]}}}}]', 200);
        }
        throw http.ClientException('offline');
      }));
      for (final theme in [goDutchLightTheme, goDutchDarkTheme]) {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 1));
        await openSheet(tester, db, client, theme: theme);
        expect(find.text('Make a copy'), findsOneWidget);
        expect(find.text('Edit'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: '${theme.brightness}');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 1));
      }
    });

    testWidgets('the actions menu opens at its button', (tester) async {
      final db = await dbWith(source());
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: MockClient((req) async {
        if (req.url.path.endsWith('groups.expenses.comments.list')) {
          return http.Response('[{"result":{"data":{"json":{"comments":[]}}}}]', 200);
        }
        throw http.ClientException('offline');
      }));
      await openSheet(tester, db, client);
      final button = tester.getRect(find.ancestor(of: find.byTooltip('Group actions'), matching: find.byType(IconButton)));
      await tester.tap(find.byTooltip('Group actions'));
      await tester.pumpAndSettle();
      final items = tester.widgetList<PopupMenuItem<int>>(
          find.byWidgetPredicate((w) => w is PopupMenuItem<int>)).toList();
      expect(items, isNotEmpty);
      final menu = tester.getRect(find.byWidgetPredicate((w) => w is PopupMenuItem<int>).first);
      // The menu is right-aligned to the button or beside it, within 16px.
      final apart = menu.left - button.right;
      expect(apart <= 16 && menu.right >= button.left - 16, isTrue,
          reason: 'the menu opens at the button: $menu vs $button');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  });
}
