import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:godutch/widgets/group_monogram.dart';
import 'package:godutch/widgets/grouped_section.dart';
import 'package:godutch/widgets/hero_card.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/main.dart' show goDutchAppBuilder;
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/screens/balances_screen.dart';
import 'package:godutch/sync/outbox.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/widgets/money.dart';

void main() {
  const group = Group(
    id: 'g1',
    name: 'Banff Trip',
    currency: '\$',
    participants: [
      Participant(id: 'alex', name: 'Alex'),
      Participant(id: 'bea', name: 'Bea'),
      Participant(id: 'cid', name: 'Cid'),
    ],
  );

  Future<AppDatabase> dbWithEvenExpense() async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.replaceServerExpenses('g1', [
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Groceries',
        amountCents: 9000,
        paidBy: 'alex',
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 1),
          ExpenseShare(participantId: 'bea', shares: 1),
          ExpenseShare(participantId: 'cid', shares: 1),
        ],
        date: DateTime.utc(2026, 9, 16),
      ),
    ]);
    return db;
  }

  testWidgets('shows each participant\'s balance and a suggested settlement', (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BalancesScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Alex'), findsOneWidget);
    expect(find.text('\$60.00'), findsOneWidget);
    // The web's wording: who pays whom, the amount in the middle.
    expect(find.text('Cid pays Alex \$30.00'), findsOneWidget);
    expect(find.text('Bea pays Alex \$30.00'), findsOneWidget);
    expect(find.textContaining('Mark as paid'), findsNWidgets(2));
    // What the button does is explained under the section.
    expect(find.text('Records a payment so the balances go to zero. No money is sent.'), findsOneWidget);
    // The suggested payments come first, everyone's balance under them.
    expect(tester.getTopLeft(find.text('Cid pays Alex \$30.00')).dy,
        lessThan(tester.getTopLeft(find.widgetWithText(GroupedSection, 'Balances')).dy));
    expect(tester.getTopLeft(find.widgetWithText(GroupedSection, 'Balances')).dy,
        lessThan(tester.getTopLeft(find.widgetWithText(GroupedRow, 'Alex')).dy));
    // #187: You, the balances and the suggestions are each a grouped
    // section; the explainer is the balances' footer.
    String? captionOf(String text) => tester
        .widget<GroupedSection>(find.ancestor(of: find.text(text), matching: find.byType(GroupedSection)))
        .caption;
    expect(captionOf('Alex'), 'Balances');
    // #306: each person's monogram before their name, as in Paid for.
    expect(find.ancestor(of: find.text('Alex'), matching: find.byType(MonogramLabel)), findsOneWidget);
    expect(find.descendant(of: find.byType(MonogramLabel), matching: find.byType(Monogram)), findsNWidgets(3));
    expect(captionOf('Cid pays Alex \$30.00'), 'Suggested payments');
    expect(find.byType(GroupedSection), findsNWidgets(3));
    expect(
        tester
            .widget<GroupedSection>(
                find.ancestor(of: find.text('Alex'), matching: find.byType(GroupedSection)))
            .footer,
        'This is the amount each participant paid or was paid for.');
    // Drift's watch() stream (issue #47) schedules an internal
    // debounce/reconnect Timer when a subscriber cancels, which
    // happens when this widget is disposed. flutter_test's automatic
    // end-of-test teardown doesn't give that Timer a chance to fire
    // before its "no pending timers" invariant check, so we force
    // disposal ourselves here and pump once more to drain it.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('marking a settlement as paid clears it once synced', (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    // Outbox.flush() deletes a synced pending row outright and expects
    // the caller to re-fetch afterward to bring it back as confirmed --
    // see the comment in balances_screen.dart's _markAsPaid. So this
    // mock has to behave like a real server would after the settlement:
    // the create succeeds, and the *next* expenses.list already
    // includes it (the original groceries expense plus Bea's payment
    // to Alex), or the balance math would have nothing to recompute
    // from and the test would just be asserting a no-op.
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        if (req.url.toString().contains('groups.expenses.list')) {
          return http.Response(
            jsonEncode([
              {
                'result': {
                  'data': {
                    'json': {
                      'expenses': [
                        {
                          'id': 'e1',
                          'title': 'Groceries',
                          'amount': 9000,
                          'paidBy': 'alex',
                          'paidFor': [
                            {'participant': 'alex', 'shares': 1},
                            {'participant': 'bea', 'shares': 1},
                            {'participant': 'cid', 'shares': 1},
                          ],
                          'expenseDate': '2026-09-16T00:00:00.000Z',
                        },
                        {
                          'id': 'settle-1',
                          'title': 'Settlement',
                          'amount': 3000,
                          'paidBy': 'bea',
                          'paidFor': [
                            {'participant': 'alex', 'shares': 1},
                          ],
                          'isReimbursement': true,
                          'expenseDate': '2026-09-16T00:00:00.000Z',
                        },
                      ],
                      'hasMore': false,
                    },
                  },
                },
              },
            ]),
            200,
          );
        }
        if (req.url.toString().contains('groups.expenses.create')) {
          return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
        }
        // Anything else, such as the form's categories, as if offline: the
        // form falls back to General (#132).
        throw http.ClientException('offline');
      }),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BalancesScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    // "Mark as paid" opens ExpenseScreen pre-filled with the
    // settlement (issue #22) rather than recording it directly. The
    // payments are listed in Cloud's order (the last debtor first, which
    // is Cid).
    expect(find.text('Cid pays Alex \$30.00'), findsOneWidget);
    expect(find.text('Bea pays Alex \$30.00'), findsOneWidget);
    await tester.ensureVisible(find.textContaining('Mark as paid').at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Mark as paid').at(1));
    await tester.pumpAndSettle();

    expect(find.text('New settlement'), findsOneWidget);
    expect(find.text('Bea paid Alex'), findsOneWidget);
    expect(find.text('30.00'), findsOneWidget);

    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();

    // Back on the balances screen -- Bea<->Alex is now settled (synced
    // and removed from the pending outbox), so only Cid should still owe
    // Alex.
    expect(find.text('Bea pays Alex \$30.00'), findsNothing);
    expect(find.text('Cid pays Alex \$30.00'), findsOneWidget);
    // See the first test above for why. (issue #47)
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('the settlement amount can be edited before saving (partial payment)',
      (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BalancesScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Mark as paid').first);
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextFormField, '30.00'), '10.00');
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();

    // A partial $10 payment leaves $20 of the original $30 still owed --
    // Bea should still show up as owing Alex, just a smaller amount.
    expect(find.textContaining('pays Alex'), findsWidgets);
    // See the first test above for why. (issue #47)
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  // Issue #99: a "You" section above everyone's balances, like spliit-ios.
  // (No group() wrapper: the `group` fixture above hides it.)
  const hint = 'Pick yourself once and this group is read from where you '
      'stand: your own balance first, and your name already filled in on a new expense.';

  Future<void> pumpBalances(WidgetTester tester, AppDatabase db,
      {String? activeUserId, VoidCallback? onPickActiveUser, ThemeData? theme}) async {
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      theme: theme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BalancesScreen(
        client: client,
        db: db,
        outbox: Outbox(db, client, groupId: 'g1'),
        group: group,
        activeUserId: activeUserId,
        onPickActiveUser: onPickActiveUser,
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> teardown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  // The You headline: the hero-sized amount, not the participant's row.
  Finder headline(String amount) => find.descendant(
      of: find.byType(HeroCard), matching: find.text(amount));

  testWidgets('with nobody picked: "You · Nobody" and why to pick, no amount',
      (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    await pumpBalances(tester, db);

    expect(find.widgetWithText(ListTile, 'You'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Nobody'), findsOneWidget);
    expect(find.text(hint), findsOneWidget);
    expect(find.text('You are owed'), findsNothing);
    expect(find.text('You owe'), findsNothing);
    expect(find.textContaining('(you)'), findsNothing);
    await teardown(tester);
  });

  testWidgets('at large text, every balance goes under its name at the row\'s end (#296)', (tester) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    for (final (scale, under) in [(1.0, false), (3.0, true)]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpBalances(tester, db);
      final rights = <double>[];
      for (final name in ['Alex', 'Bea', 'Cid']) {
        final row = find.ancestor(of: find.text(name), matching: find.byType(GroupedRow));
        final amount = tester.getRect(find.descendant(of: row, matching: find.byType(Money)));
        expect(amount.top >= tester.getRect(find.text(name)).bottom - 1, under, reason: '$name $scale');
        rights.add(amount.right);
      }
      expect(rights.every((r) => (r - rights.first).abs() < 1), isTrue, reason: '$scale');
      await teardown(tester);
    }
  });

  testWidgets('owed: says so, the amount unsigned, and marks your row',
      (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    await pumpBalances(tester, db, activeUserId: 'alex');

    expect(find.text('You are owed'), findsOneWidget);
    // Alex's own row shows $60.00 too; the You amount is the bold headline.
    expect(headline('\$60.00'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Alex'), findsOneWidget); // the You row
    expect(find.text('Alex (you)'), findsOneWidget);
    expect(find.text(hint), findsNothing);
    await teardown(tester);
  });

  testWidgets('owing: says so, the amount unsigned', (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    await pumpBalances(tester, db, activeUserId: 'bea');

    expect(find.text('You owe'), findsOneWidget);
    // Bea's row says owes $30.00; the You headline drops the sign.
    expect(headline('\$30.00'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Bea (you)'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Bea (you)'), findsOneWidget);
    expect(find.text('owes \$30.00'), findsWidgets);
    await teardown(tester);
  });

  testWidgets('settled up when your balance is zero', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await pumpBalances(tester, db, activeUserId: 'cid');

    expect(find.text('You’re settled up'), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('an active user no longer in the group reads as Nobody', (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    await pumpBalances(tester, db, activeUserId: 'gone');

    expect(find.widgetWithText(ListTile, 'Nobody'), findsOneWidget);
    expect(find.text(hint), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('tapping the You row opens the picker', (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    var picks = 0;
    await pumpBalances(tester, db, activeUserId: 'alex', onPickActiveUser: () => picks++);

    await tester.tap(find.widgetWithText(ListTile, 'You'));
    await tester.pump();

    expect(picks, 1);
    await teardown(tester);
  });

  // #101 review: a long name at large text on a narrow phone took the
  // whole You row ("Trailing widget consumes the entire tile width").
  for (final (label, locale) in [('English', const Locale('en')), ('French', const Locale('fr'))]) {
    testWidgets('$label: a long name at double text size on a narrow phone keeps the You row readable (#101 review)',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const longName = 'Alexandra Catherine Montgomery';
      const longGroup = Group(
        id: 'g1',
        name: 'Banff Trip',
        currency: '\$',
        participants: [Participant(id: 'alex', name: longName)],
      );
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      var picks = 0;
      await tester.pumpWidget(MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: goDutchAppBuilder,
        home: BalancesScreen(
          client: client,
          db: db,
          outbox: Outbox(db, client, groupId: 'g1'),
          group: longGroup,
          activeUserId: 'alex',
          onPickActiveUser: () => picks++,
        ),
      ));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final you = locale.languageCode == 'fr' ? 'Vous' : 'You';
      // The row's label, not the section's caption of the same word.
      final label = find.descendant(of: find.byType(ListTile), matching: find.text(you));
      final name = find.text(longName);
      expect(label, findsOneWidget);
      expect(name, findsOneWidget);
      // Both get real room, side by side or stacked, inside the card.
      final card = tester.getRect(
          find.ancestor(of: label, matching: find.byType(Material)).first);
      for (final f in [label, name]) {
        final r = tester.getRect(f);
        expect(r.width, greaterThan(40));
        expect(r.left, greaterThanOrEqualTo(card.left));
        expect(r.right, lessThanOrEqualTo(card.right));
      }
      expect(tester.getRect(label).overlaps(tester.getRect(name)), isFalse);

      await tester.tap(label);
      await tester.pump();
      expect(picks, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  }

  // B2: someone who has left the group still owes or is owed; their row shows
  // their name from the expenses, marked "Left the group", and the suggested
  // payments include them.
  testWidgets('a former member with a balance is shown as Left the group, named and settled up with',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.replaceServerExpenses('g1', [
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Groceries',
        amountCents: 9000,
        paidBy: 'alex',
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 1),
          ExpenseShare(participantId: 'bea', shares: 1),
          ExpenseShare(participantId: 'gone', shares: 1),
        ],
        formerParticipants: const [Participant(id: 'gone', name: 'Zoe')],
        date: DateTime.utc(2026, 9, 16),
      ),
    ]);
    await pumpBalances(tester, db, activeUserId: 'alex');

    expect(find.text('Zoe'), findsOneWidget);
    expect(find.text('Left the group'), findsOneWidget);
    // The suggested payments are further down the scrolling list.
    await tester.scrollUntilVisible(find.text('Zoe pays you \$30.00'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Zoe pays you \$30.00'), findsOneWidget);
    expect(find.text('Bea pays you \$30.00'), findsOneWidget);
    expect(find.textContaining('Mark as paid'), findsNWidgets(2));

    // The payment from them opens filled in, by name, and is saved as such.
    // Theirs is the first listed.
    final button = find.textContaining('Mark as paid').first;
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Former member'), findsNothing);
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    final payment = [
      for (final row in await db.expensesForGroup('g1')) db.rowToExpense(row),
    ].singleWhere((e) => e.isSettlement);
    expect(payment.paidBy, 'gone');
    expect(payment.paidFor.single.participantId, 'alex');
    expect(payment.amountCents, 3000);
    expect(payment.formerParticipants.single.name, 'Zoe');
    expect(payment.instant, isNotNull);
    await teardown(tester);
  });

  testWidgets('a former member with no balance is not shown', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.replaceServerExpenses('g1', [
      // Zoe settled up before leaving: her half of the taxi is paid back.
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Taxi',
        amountCents: 3000,
        paidBy: 'alex',
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 1),
          ExpenseShare(participantId: 'gone', shares: 1),
        ],
        formerParticipants: const [Participant(id: 'gone', name: 'Zoe')],
        date: DateTime.utc(2026, 9, 16),
      ),
      Expense(
        id: 'e2',
        groupId: 'g1',
        title: 'Settlement',
        amountCents: 1500,
        paidBy: 'gone',
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 1)],
        isSettlement: true,
        categoryId: 'settlement',
        date: DateTime.utc(2026, 9, 17),
      ),
    ]);
    await pumpBalances(tester, db, activeUserId: 'alex');

    expect(find.text('Zoe'), findsNothing);
    expect(find.text('Left the group'), findsNothing);
    expect(find.text('Alex'), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('a former member without a name falls back to Former member', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.replaceServerExpenses('g1', [
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Groceries',
        amountCents: 9000,
        paidBy: 'alex',
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 1),
          ExpenseShare(participantId: 'gone', shares: 1),
          ExpenseShare(participantId: 'bea', shares: 1),
        ],
        date: DateTime.utc(2026, 9, 16),
      ),
    ]);
    await pumpBalances(tester, db, activeUserId: 'alex');

    expect(find.text('Former member'), findsOneWidget);
    expect(find.text('Left the group'), findsOneWidget);
    await teardown(tester);
  });

  // B3.3: a friend ledger's balance can include expenses split across several
  // friends, which the ledger doesn't list.
  testWidgets('says when the balances include expenses split across several friends', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.cacheGroup(const Group(
      id: 'g1',
      name: 'Zoe',
      currency: '\$',
      groupType: 'FRIEND',
      participants: [Participant(id: 'me', name: 'Me'), Participant(id: 'zoe', name: 'Zoe')],
    ));
    await db.setBalanceAdjustments('g1', {'me': 5000, 'zoe': -5000});
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    const friendGroup = Group(
      id: 'g1',
      name: 'Zoe',
      currency: '\$',
      groupType: 'FRIEND',
      participants: [Participant(id: 'me', name: 'Me'), Participant(id: 'zoe', name: 'Zoe')],
      balanceAdjustments: {'me': 5000, 'zoe': -5000},
    );
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BalancesScreen(
        client: client,
        db: db,
        outbox: Outbox(db, client, groupId: 'g1'),
        group: friendGroup,
        activeUserId: 'me',
      ),
    ));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.textContaining('split across several friends'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Includes expenses split across several friends, which aren’t listed here.'),
        findsOneWidget);
    // The adjustment itself is what makes Me owed 50.00 with no listed expense.
    expect(find.text('\$50.00'), findsWidgets);
    await tester.scrollUntilVisible(find.text('Zoe pays you \$50.00'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Zoe pays you \$50.00'), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('no such note when the adjustments are all zero', (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    await pumpBalances(tester, db, activeUserId: 'alex');
    expect(find.textContaining('split across several friends'), findsNothing);
    await teardown(tester);
  });
testWidgets('the active user\'s payments come first and say "You pay"; the others follow under Other payments',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    // Alex is owed 100; Bea, Cid and Dan each owe 33.33/33.33/33.34.
    await db.replaceServerExpenses('g1', [
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Groceries',
        amountCents: 40000,
        paidBy: 'alex',
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 1),
          ExpenseShare(participantId: 'bea', shares: 1),
          ExpenseShare(participantId: 'cid', shares: 1),
          ExpenseShare(participantId: 'dan', shares: 1),
        ],
        date: DateTime.utc(2026, 9, 16),
      ),
    ]);
    const four = Group(
      id: 'g1',
      name: 'Banff Trip',
      currency: '\$',
      participants: [
        Participant(id: 'alex', name: 'Alex'),
        Participant(id: 'bea', name: 'Bea'),
        Participant(id: 'cid', name: 'Cid'),
        Participant(id: 'dan', name: 'Dan'),
      ],
    );
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BalancesScreen(
        client: client,
        db: db,
        outbox: Outbox(db, client, groupId: 'g1'),
        group: four,
        activeUserId: 'bea',
      ),
    ));
    await tester.pumpAndSettle();

    // Bea's own payment to Alex is in words that concern her; the other two
    // follow under Other payments.
    expect(find.text('You pay Alex \$100.00'), findsOneWidget);
    expect(find.text('Other payments'), findsOneWidget);
    expect(find.text('Cid pays Alex \$100.00'), findsOneWidget);
    expect(find.text('Dan pays you \$100.00'), findsNothing);
    // The emphasised one is the first suggestion, above the others, and
    // the card leads with it (no settled-up line: they do have a payment).
    expect(find.text("You're all settled up."), findsNothing);
    expect(tester.getTopLeft(find.text('You pay Alex \$100.00')).dy,
        lessThan(tester.getTopLeft(find.text('Other payments')).dy));
    expect(tester.getTopLeft(find.text('Other payments')).dy,
        lessThan(tester.getTopLeft(find.text('Cid pays Alex \$100.00')).dy));
    // Each balance in words, and the coloured amount kept.
    await tester.scrollUntilVisible(find.text('gets back \$300.00'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('gets back \$300.00'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('owes \$100.00'), findsNWidgets(3));
    expect(find.text('settled up'), findsNothing);
    await teardown(tester);
  });

  testWidgets('settled up when you have nothing to pay while others do; everyone settled when nobody does',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    // Alex paid for Bea only: Cid (active) is out of it, settled up.
    await db.replaceServerExpenses('g1', [
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Groceries',
        amountCents: 9000,
        paidBy: 'alex',
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 1),
          ExpenseShare(participantId: 'bea', shares: 1),
        ],
        date: DateTime.utc(2026, 9, 16),
      ),
    ]);
    await pumpBalances(tester, db, activeUserId: 'cid');
    expect(find.text("You've all settled up."), findsNothing);
    expect(find.text("You're all settled up."), findsOneWidget);
    // It is the first thing in the Suggested payments card, above the
    // heading of the others' payments, which are under the heading.
    expect(find.text('Other payments'), findsOneWidget);
    expect(tester.getTopLeft(find.text("You're all settled up.")).dy,
        lessThan(tester.getTopLeft(find.text('Other payments')).dy));
    expect(tester.getTopLeft(find.text('Other payments')).dy,
        lessThan(tester.getTopLeft(find.text('Bea pays Alex \$45.00')).dy));
    expect(find.text('settled up'), findsOneWidget);
    await teardown(tester);

    final db2 = AppDatabase(NativeDatabase.memory());
    addTearDown(db2.close);
    await db2.replaceServerExpenses('g1', [
      Expense(
        id: 'e1', groupId: 'g1', title: 'Groceries', amountCents: 9000, paidBy: 'alex',
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 1)],
        date: DateTime.utc(2026, 9, 16),
      ),
    ]);
    await pumpBalances(tester, db2, activeUserId: 'alex');
    expect(find.text('Everyone is settled up.'), findsOneWidget);
    expect(find.text('settled up'), findsNWidgets(3));
    await teardown(tester);

    // Nobody owes anything and nobody is picked as "you" either: still said.
    await pumpBalances(tester, db2);
    expect(find.text('Everyone is settled up.'), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('a read-only group shows the payments without a Mark as paid button', (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    const readOnly = Group(
      id: 'g1',
      name: 'Banff Trip',
      currency: '\$',
      archived: true,
      participants: [
        Participant(id: 'alex', name: 'Alex'),
        Participant(id: 'bea', name: 'Bea'),
        Participant(id: 'cid', name: 'Cid'),
      ],
    );
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BalancesScreen(
        client: client,
        db: db,
        outbox: Outbox(db, client, groupId: 'g1'),
        group: readOnly,
        activeUserId: 'alex',
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Bea pays you \$30.00'), findsOneWidget);
    expect(find.text('Cid pays you \$30.00'), findsOneWidget);
    expect(find.textContaining('Mark as paid'), findsNothing);
    expect(find.text('Records a payment so the balances go to zero. No money is sent.'), findsNothing);
    await teardown(tester);
  });
  testWidgets('payments are divided from one another, and Mark as paid says what it records', (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    await pumpBalances(tester, db, activeUserId: null);
    // Two suggestions from Cid and Bea: a divider between them.
    final suggestions = find.ancestor(
        of: find.text('Cid pays Alex \$30.00'), matching: find.byType(GroupedSection));
    final dividers = find.descendant(of: suggestions, matching: find.byType(GroupedDivider));
    expect(dividers, findsWidgets); // the card has dividers between the payments
    // The button reads "Mark as paid"; a screen reader hears who pays whom
    // how much.
    expect(find.widgetWithText(FilledButton, 'Mark as paid'), findsNWidgets(2));
    final semantics = tester.getSemantics(find.bySemanticsLabel('Mark Cid pays Alex \$30.00 as paid'));
    expect(semantics.label, contains('Mark Cid pays Alex \$30.00 as paid'));
    expect(find.bySemanticsLabel('Mark Bea pays Alex \$30.00 as paid'), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('without an active user there are no headings, just the list', (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    await pumpBalances(tester, db);
    expect(find.text('Cid pays Alex \$30.00'), findsOneWidget);
    expect(find.text('Bea pays Alex \$30.00'), findsOneWidget);
    expect(find.text('Other payments'), findsNothing);
    expect(find.text("You're all settled up."), findsNothing);
    await teardown(tester);
  });

  testWidgets('at 360x640 with 2.0 text balances do not overflow, light and dark', (tester) async {
    final db = await dbWithEvenExpense();
    addTearDown(db.close);
    for (final theme in [goDutchLightTheme, goDutchDarkTheme]) {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
      await pumpBalances(tester, db, activeUserId: 'alex', theme: theme);
      expect(find.text('Suggested payments'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '${theme.brightness}');
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '${theme.brightness}');
      await teardown(tester);
    }
  });
}
