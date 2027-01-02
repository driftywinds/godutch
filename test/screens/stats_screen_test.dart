import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:godutch/widgets/category_icon.dart';
import 'package:godutch/widgets/group_monogram.dart';
import 'package:godutch/widgets/grouped_section.dart';
import 'package:godutch/widgets/hero_card.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/main.dart' show goDutchAppBuilder;
import 'package:godutch/models/category.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/screens/stats_screen.dart';
import 'package:godutch/sync/outbox.dart';

// Flat testWidgets calls, not group() -- `group` is also the fixture
// constant name below (see activity_screen_test.dart for the same note).
void main() {
  Finder headline(String amount) => 
      find.descendant(of: find.byType(HeroCard), matching: find.text(amount));

  const group = Group(
    id: 'g1',
    name: 'Banff Trip',
    currency: '\$',
    participants: [
      Participant(id: 'alex', name: 'Alex'),
      Participant(id: 'bea', name: 'Bea'),
    ],
  );

  Future<AppDatabase> dbWithExpenses() async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.replaceServerExpenses('g1', [
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Groceries',
        amountCents: 9000,
        paidBy: 'alex',
        category: 9,
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 1),
          ExpenseShare(participantId: 'bea', shares: 1),
        ],
        date: DateTime.utc(2026, 9, 1),
      ),
      Expense(
        id: 'e2',
        groupId: 'g1',
        title: 'Coffee',
        amountCents: 3000,
        paidBy: 'bea',
        category: 9,
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 1),
          ExpenseShare(participantId: 'bea', shares: 1),
        ],
        date: DateTime.utc(2026, 9, 10),
      ),
      Expense(
        id: 'e3',
        groupId: 'g1',
        title: 'Museum tickets',
        amountCents: 5000,
        paidBy: 'bea',
        // A different category from e1/e2 -- otherwise, with only one
        // category in play, its total would coincidentally equal the
        // group total (17000 = $170.00), making that text finder
        // ambiguous below.
        category: 4,
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 1),
          ExpenseShare(participantId: 'bea', shares: 1),
        ],
        date: DateTime.utc(2026, 9, 12),
      ),
    ]);
    return db;
  }

  testWidgets('shows the group total, participant, and category sections', (tester) async {
    // The Stats screen's ListView is taller than a default test
    // viewport once the group + participant + category sections
    // are all populated, so widgets past the fold wouldn't otherwise be
    // built -- size the viewport generously instead of scrolling.
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = await dbWithExpenses();
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => http.Response(
            jsonEncode([
              {
                'result': {
                  'data': {
                    'json': {
                      'categories': [
                        {'id': 9, 'name': 'Groceries', 'grouping': 'Food and Drink'},
                      ],
                    },
                  },
                },
              },
            ]),
            200,
          )),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: StatsScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    // #103: one figure for the group replaces the old Summary and Totals
    // cards, and the screen leads with it.
    expect(find.text('Total group spending'), findsOneWidget);
    expect(headline('\$170.00'), findsOneWidget);
    expect(find.text('Settling up is not spending, so settlements are left out of every figure here.'),
        findsOneWidget);
    for (final gone in ['Summary', 'Totals', 'Average expense', 'Largest expense', 'Active span', 'You paid', 'Your share']) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
    // Category name resolved via the live fetch.
    expect(find.text('Groceries'), findsWidgets);
    expect(find.text('Alex'), findsOneWidget);
    expect(find.text('Bea'), findsOneWidget);
    // #187: each a grouped section under its caption, the note under the
    // group's card.
    String? captionOf(String text) => tester
        .widget<GroupedSection>(find.ancestor(of: find.text(text), matching: find.byType(GroupedSection)))
        .caption;
    expect(captionOf('Alex'), 'By participant');
    // #306: a monogram before each person, the category's icon before
    // each category, as elsewhere.
    MonogramLabel labelOf(String text) =>
        tester.widget<MonogramLabel>(find.ancestor(of: find.text(text), matching: find.byType(MonogramLabel)));
    expect(labelOf('Alex').monogram, isA<Monogram>());
    expect(labelOf('Bea').monogram, isA<Monogram>());
    final groceries = find.ancestor(of: find.text('Groceries'), matching: find.byType(MonogramLabel));
    expect((tester.widget<MonogramLabel>(groceries.last).monogram as CategoryIconGlyph).category?.name, 'Groceries');
    expect(find.byType(GroupedSection), findsNWidgets(2));
    expect(find.byType(Card), findsNothing);
    expect(
        tester.getTopLeft(find.textContaining('Settling up is not spending')).dy,
        greaterThan(tester.getBottomLeft(find.text('\$170.00')).dy));
    // Drift's watch() stream (issue #47) schedules an internal
    // debounce/reconnect Timer when a subscriber cancels, which
    // happens when this widget is disposed. flutter_test's automatic
    // end-of-test teardown doesn't give that Timer a chance to fire
    // before its "no pending timers" invariant check, so we force
    // disposal ourselves here and pump once more to drain it.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  // #132: offline, names used to be id-based ("Category 9").
  testWidgets('someone who has left is listed once, however many expenses they are on',
      (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.replaceServerExpenses('g1', [
      for (final id in ['e1', 'e2'])
        Expense(
          id: id,
          groupId: 'g1',
          title: id,
          amountCents: 3000,
          paidBy: 'zoe',
          category: 9,
          paidFor: const [
            ExpenseShare(participantId: 'alex', shares: 1),
            ExpenseShare(participantId: 'zoe', shares: 1),
          ],
          formerParticipants: const [Participant(id: 'zoe', name: 'Zoe')],
          date: DateTime.utc(2026, 9, 1),
        ),
    ]);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: StatsScreen(
          client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Zoe'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('offline before the list was ever read, names come from Spliit\'s seeded list',
      (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = await dbWithExpenses();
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
      home: StatsScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Groceries'), findsOneWidget);
    expect(find.text('Category 9'), findsNothing);
    // See the first test above for why. (issue #47)
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });


  testWidgets('categories are resolved from the Cloud catalogue by id', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = await dbWithExpenses();
    addTearDown(db.close);
    await db.replaceCategories('https://example.test',
        const [Category(id: 0, name: 'General', grouping: 'Uncategorized')]);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: StatsScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Groceries'), findsOneWidget);
    // See the first test above for why. (issue #47)
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('shows an empty state with no expenses', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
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
      home: StatsScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.text('No expenses yet.'), findsOneWidget);
    // The friendly line says what to do first.
    expect(find.text('Add an expense to see where the group’s money goes.'), findsOneWidget);
    // See the first test above for why. (issue #47)
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  Future<void> pumpStats(WidgetTester tester, AppDatabase db,
      {Locale locale = const Locale('en'), TransitionBuilder? builder}) async {
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: builder,
      home: StatsScreen(client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), group: group),
    ));
    await tester.pumpAndSettle();
  }

  Expense expense(String id, int cents, {bool settlement = false}) => Expense(
        id: id,
        groupId: 'g1',
        title: 'Expense $id',
        amountCents: cents,
        paidBy: 'alex',
        paidFor: const [ExpenseShare(participantId: 'bea', shares: 1)],
        isSettlement: settlement,
        date: DateTime.utc(2026, 9, 1),
      );


  testWidgets('the group total leaves settlements out (#103)', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.replaceServerExpenses('g1', [expense('e1', 4000), expense('r1', 1500, settlement: true)]);
    await pumpStats(tester, db);

    expect(headline('\$40.00'), findsOneWidget);
    expect(find.text('\$55.00'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a negative total reads as earnings, unsigned (#103)', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.replaceServerExpenses('g1', [expense('e1', 1000), expense('e2', -2500)]);
    await pumpStats(tester, db);

    expect(find.text('Total group earnings'), findsOneWidget);
    expect(find.text('Total group spending'), findsNothing);
    expect(headline('\$15.00'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('only settlements: still the empty state', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.replaceServerExpenses('g1', [expense('r1', 1500, settlement: true)]);
    await pumpStats(tester, db);

    expect(find.text('No expenses yet.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  // The old Summary card overflowed on a phone (#103's first screenshot).
  for (final (label, locale) in [('English', const Locale('en')), ('French', const Locale('fr'))]) {
    testWidgets('$label at double text size on a narrow phone: the group section fits (#103)',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.replaceServerExpenses('g1', [expense('e1', 1307155)]);
      await pumpStats(tester, db, locale: locale, builder: goDutchAppBuilder);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  }
}
