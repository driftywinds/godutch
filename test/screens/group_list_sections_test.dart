import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:godutch/api/cloud_connection.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/account.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/models/group_organization.dart';
import 'package:godutch/screens/friends_screen.dart';
import 'package:godutch/screens/group_list_screen.dart';
import 'package:godutch/screens/group_settings_screen.dart';
import 'package:godutch/screens/join_group_screen.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/widgets/group_monogram.dart';
import 'package:godutch/widgets/grouped_section.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

const me = CloudAccount(id: 'me', name: 'Amogh', email: 'me@example.test');

http.Client offline() => MockClient((req) async {
      if (req.url.toString().contains('account.friends')) {
        return http.Response('[{"result":{"data":{"json":{"friends":[]}}}}]', 200);
      }
      throw http.ClientException('offline');
    });

SpliitClient clientFor(http.Client httpClient) => SpliitClient(
      baseUrl: 'https://example.test',
      connection: CloudConnection(baseUrl: 'https://example.test', account: me, cookies: {'better-auth.session_token': 't'}),
      httpClient: httpClient,
    );

Future<void> dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

/// A group row, with [type] FRIEND for a friend ledger.
Future<void> seed(AppDatabase db, String id, String name,
    {String type = 'GROUP', GroupOrganization org = GroupOrganization.active, int openedDay = 1}) async {
  await db.cacheGroup(Group(
    id: id,
    name: name,
    currency: '€',
    currencyCode: 'EUR',
    groupType: type,
    participants: const [Participant(id: 'p1', name: 'Amogh'), Participant(id: 'p2', name: 'Zoe')],
    memberCount: 2,
  ));
  await db.recordGroupOpened(id, serverUrl: 'https://example.test', at: DateTime.utc(2026, 11, openedDay));
  if (org != GroupOrganization.active) await db.setGroupOrganization(id, org);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('sections in the web\'s order: Starred, Groups, Friends, Archived; empty ones hidden', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, 'g1', 'Lisbon');
    await seed(db, 'g2', 'Ski', org: GroupOrganization.favorite);
    await seed(db, 'f1', 'Zoe', type: 'FRIEND');
    await seed(db, 'f2', 'Mia', type: 'FRIEND', org: GroupOrganization.favorite);
    await seed(db, 'g3', 'Old', org: GroupOrganization.archived);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
    ));
    await tester.pumpAndSettle();

    // Captions, in order (Archived's is its own toggle row, not a
    // GroupedCaption).
    final captions = [
      for (final e in tester.widgetList<GroupedCaption>(find.byType(GroupedCaption))) e.caption,
    ];
    expect(captions, ['Starred', 'Groups', 'Friends']);
    expect(find.text('Archived'), findsOneWidget);
    // Starred friend leaders stay under Starred; Friends holds the rest.
    final starred = tester.getTopLeft(find.text('Mia')).dy < tester.getTopLeft(find.text('Zoe')).dy;
    expect(starred, isTrue);
    expect(tester.getTopLeft(find.text('Ski')).dy, lessThan(tester.getTopLeft(find.text('Lisbon')).dy));
    expect(tester.getTopLeft(find.text('Lisbon')).dy, lessThan(tester.getTopLeft(find.text('Zoe')).dy));
    // Archived is folded, its count on the header.
    expect(find.text('Old'), findsNothing);
    final header = find.bySemanticsLabel('Archived, 1');
    expect(header, findsOneWidget);
    await tester.ensureVisible(header);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archived'));
    await tester.pumpAndSettle();
    expect(find.text('Old'), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('without a friend ledger there is no Friends section', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, 'g1', 'Lisbon');
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Friends'), findsNothing);
    expect(find.text('All friends'), findsNothing);
    await dispose(tester);
  });

  testWidgets('All friends opens the friends screen', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, 'f1', 'Zoe', type: 'FRIEND');
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All friends'));
    await tester.pumpAndSettle();
    expect(find.byType(FriendsScreen), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('a group row says the balance in words, colored as Balances', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, 'g1', 'Owes');
    await seed(db, 'g2', 'Owed');
    await seed(db, 'g3', 'Settled');
    // g1: Zoe paid 20 for both: Amogh owes 10.
    await db.replaceServerExpenses('g1', [
      Expense(id: 'e1', groupId: 'g1', title: 'Dinner', amountCents: 2000, paidBy: 'p2',
          paidFor: const [ExpenseShare(participantId: 'p1', shares: 1), ExpenseShare(participantId: 'p2', shares: 1)],
          splitMode: SplitMode.evenly, date: DateTime.utc(2026, 11, 1)),
    ]);
    await db.replaceServerExpenses('g2', [
      Expense(id: 'e2', groupId: 'g2', title: 'Dinner', amountCents: 1200, paidBy: 'p1',
          paidFor: const [ExpenseShare(participantId: 'p1', shares: 1), ExpenseShare(participantId: 'p2', shares: 1)],
          splitMode: SplitMode.evenly, date: DateTime.utc(2026, 11, 1)),
    ]);
    await db.replaceServerExpenses('g3', [
      Expense(id: 'e3', groupId: 'g3', title: 'Dinner', amountCents: 1000, paidBy: 'p1',
          paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
          splitMode: SplitMode.evenly, date: DateTime.utc(2026, 11, 1)),
    ]);
    for (final id in ['g1', 'g2', 'g3']) {
      await db.setActiveParticipant(id, 'p1');
    }
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
    ));
    await tester.pumpAndSettle();

    const colors = SpliitColors.light;
    expect(find.text('You owe €10.00'), findsOneWidget);
    expect(tester.widget<Text>(find.text('You owe €10.00')).style?.color, colors.moneyNegative);
    expect(find.text('You are owed €6.00'), findsOneWidget);
    expect(tester.widget<Text>(find.text('You are owed €6.00')).style?.color, colors.moneyPositive);
    expect(find.text('Settled up'), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('a friend row is a round monogram of initials; a group row is the rounded tile', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, 'g1', 'Lisbon');
    await seed(db, 'f1', 'Zoe', type: 'FRIEND');
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
    ));
    await tester.pumpAndSettle();
    final zoe = find.ancestor(of: find.text('Zoe'), matching: find.byType(ListTile));
    expect(find.descendant(of: zoe, matching: find.byType(Monogram)), findsOneWidget);
    expect(find.descendant(of: zoe, matching: find.byType(GroupMonogram)), findsNothing);
    expect(find.descendant(of: zoe, matching: find.text('Z')), findsOneWidget);
    final lisbon = find.ancestor(of: find.text('Lisbon'), matching: find.byType(ListTile));
    expect(find.descendant(of: lisbon, matching: find.byType(GroupMonogram)), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('a group with an emoji shows it on its tile, in its color', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.cacheGroup(const Group(
      id: 'g1', name: 'Lisbon', currency: '€', currencyCode: 'EUR', emoji: '🏖️', color: 'teal',
      participants: [Participant(id: 'p1', name: 'Me')],
    ));
    await db.recordGroupOpened('g1', serverUrl: 'https://example.test');
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
    ));
    await tester.pumpAndSettle();
    final tile = tester.widget<GroupMonogram>(find.byType(GroupMonogram));
    expect(tile.emoji, '🏖️');
    expect(tile.color, 'teal');
    expect(find.descendant(of: find.byType(GroupMonogram), matching: find.text('🏖️')), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('the add button opens the three ways to start: create, join, scan', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, 'g1', 'Lisbon');
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();

    expect(find.text('Create a group'), findsWidgets);
    expect(find.text('Track shared expenses with friends, family, or roommates.'), findsOneWidget);
    expect(find.text('Join with a link or code'), findsWidgets);
    expect(find.textContaining('Have an invite link or code?'), findsOneWidget);
    expect(find.text('Scan QR code'), findsOneWidget);
    expect(find.textContaining('Point your camera'), findsOneWidget);

    await tester.tap(find.text('Create a group').first);
    await tester.pumpAndSettle();
    expect(find.byType(GroupSettingsScreen), findsOneWidget);
    expect(find.text('Create group'), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('Join with a link or code opens the join screen', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, 'g1', 'Lisbon');
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Join with a link or code').first);
    await tester.pumpAndSettle();
    expect(find.byType(JoinGroupScreen), findsOneWidget);
    await dispose(tester);
  });

  for (final dark in [false, true]) {
    testWidgets('fits 360x640 at double text, ${dark ? 'dark' : 'light'}: home list', (tester) async {
      tester.view.physicalSize = const Size(360 * 3, 640 * 3);
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seed(db, 'g1', 'Lisbon 2026', openedDay: 1);
      await seed(db, 'g2', 'Ski weekend', org: GroupOrganization.favorite, openedDay: 2);
      await seed(db, 'f1', 'Zoe', type: 'FRIEND', openedDay: 3);
      await seed(db, 'g3', 'Old flat', org: GroupOrganization.archived, openedDay: 4);
      // A balance in words for one of them: owes 10.
      await db.replaceServerExpenses('g1', [
        Expense(id: 'e1', groupId: 'g1', title: 'Dinner', amountCents: 2000, paidBy: 'p2',
            paidFor: const [ExpenseShare(participantId: 'p1', shares: 1), ExpenseShare(participantId: 'p2', shares: 1)],
            splitMode: SplitMode.evenly, date: DateTime.utc(2026, 11, 1)),
      ]);
      await db.setActiveParticipant('g1', 'p1');
      await tester.pumpWidget(MaterialApp(
        theme: dark ? goDutchDarkTheme : goDutchLightTheme,
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // The balance wraps under the name rather than being cut off.
      final words = find.text('You owe €10.00');
      expect(words, findsOneWidget);
      expect(tester.widget<Text>(words).maxLines, 2);
      await dispose(tester);
    });
  }

  group('empty state', () {
    testWidgets('no groups: a sentence on what groups are for, and two buttons', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
      ));
      await tester.pumpAndSettle();
      expect(find.text('No groups yet'), findsOneWidget);
      expect(find.textContaining('Share trip, rent or dinner costs'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Create a group'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Join with a link or code'), findsOneWidget);
      // Creating opens the create form, joining the join screen.
      await tester.tap(find.widgetWithText(OutlinedButton, 'Join with a link or code'));
      await tester.pumpAndSettle();
      expect(find.byType(JoinGroupScreen), findsOneWidget);
      await dispose(tester);
    });

    testWidgets('the empty state does not flash while the first load runs', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seed(db, 'g1', 'Lisbon');
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
      ));
      // First frame: loading, not the empty state.
      expect(find.text('No groups yet'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Lisbon'), findsOneWidget);
      expect(find.text('No groups yet'), findsNothing);
      await dispose(tester);
    });
  });

  group('row structure (review)', () {
    Future<AppDatabase> seedThree(WidgetTester tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await seed(db, 'g1', 'Owes', openedDay: 1);
      await seed(db, 'g2', 'A considerably longer group name here', openedDay: 2);
      await seed(db, 'g3', 'Settled', openedDay: 3);
      // g1: Zoe paid 20 for both: Amogh owes 10.
      await db.replaceServerExpenses('g1', [
        Expense(id: 'e1', groupId: 'g1', title: 'Dinner', amountCents: 2000, paidBy: 'p2',
            paidFor: const [ExpenseShare(participantId: 'p1', shares: 1), ExpenseShare(participantId: 'p2', shares: 1)],
            splitMode: SplitMode.evenly, date: DateTime.utc(2026, 11, 1)),
      ]);
      // g2: Amogh paid 1200 for both: owed 6.
      await db.replaceServerExpenses('g2', [
        Expense(id: 'e2', groupId: 'g2', title: 'Dinner', amountCents: 1200, paidBy: 'p1',
            paidFor: const [ExpenseShare(participantId: 'p1', shares: 1), ExpenseShare(participantId: 'p2', shares: 1)],
            splitMode: SplitMode.evenly, date: DateTime.utc(2026, 11, 1)),
      ]);
      // g3: settled.
      await db.replaceServerExpenses('g3', [
        Expense(id: 'e3', groupId: 'g3', title: 'Dinner', amountCents: 1000, paidBy: 'p1',
            paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
            splitMode: SplitMode.evenly, date: DateTime.utc(2026, 11, 1)),
      ]);
      for (final id in ['g1', 'g2', 'g3']) {
        await db.setActiveParticipant(id, 'p1');
      }
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
      ));
      await tester.pumpAndSettle();
      return db;
    }

    testWidgets('all three kinds of row have the same line order: name, balance, then date and count on one line', (tester) async {
      await seedThree(tester);
      final rows = [
        ('Owes', 'You owe €10.00'),
        ('A considerably longer group name here', 'You are owed €6.00'),
        ('Settled', 'Settled up'),
      ];
      for (final (name, balance) in rows) {
        final tile = find.ancestor(of: find.text(name), matching: find.byType(ListTile)).first;
        final nameY = tester.getRect(find.descendant(of: tile, matching: find.text(name))).center.dy;
        final balanceY = tester.getRect(find.descendant(of: tile, matching: find.text(balance))).center.dy;
        // The date text: the one next to the calendar icon.
        final calendar = find.descendant(of: tile, matching: find.byIcon(LucideIcons.calendar));
        expect(calendar, findsOneWidget);
        final dateText = tester
            .widgetList<Text>(find.descendant(
                of: find.ancestor(of: calendar, matching: find.byType(Row)).first,
                matching: find.byType(Text)))
            .map((t) => t.data ?? '')
            .firstWhere((s) => s.isNotEmpty);
        final dateRect = tester.getRect(find.descendant(of: tile, matching: find.text(dateText)));
        // The people count beside its icon: the one bare '2' in the row.
        final countFinder = find.descendant(
            of: tile,
            matching: find.byWidgetPredicate((w) => w is Text && (w.data ?? '') == '2'));
        final countRect = tester.getRect(countFinder.first);
        expect(find.descendant(of: tile, matching: find.byIcon(LucideIcons.users)), findsOneWidget);
        expect(nameY, lessThan(balanceY), reason: '$name: name above balance');
        expect(balanceY, lessThan(dateRect.center.dy), reason: '$name: balance above date');
        expect((dateRect.center.dy - countRect.center.dy).abs(), lessThan(1.0),
            reason: '$name: date and count share a line');
      }
      // All three rows are the same structure, so the same height.
      final heights = [
        for (final (name, _) in rows)
          tester
              .getRect(find.ancestor(of: find.text(name), matching: find.byType(ListTile)).first)
              .height,
      ];
      expect(heights.toSet().length, 1, reason: 'one row height: $heights');
      await dispose(tester);
    });
  });

  testWidgets('the Archived header is one 48dp button named "Archived, 3", its expanded state in step', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, 'a1', 'One', org: GroupOrganization.archived);
    await seed(db, 'a2', 'Two', org: GroupOrganization.archived);
    await seed(db, 'a3', 'Three', org: GroupOrganization.archived);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
    ));
    await tester.pumpAndSettle();
    final header = find.bySemanticsLabel('Archived, 3');
    expect(header, findsOneWidget);
    final data = tester.getSemantics(header).getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.flagsCollection.isExpanded.toString() == 'Tristate.isTrue', isFalse);
    await tester.ensureVisible(find.text('Archived'));
    await tester.pumpAndSettle();
    final rect = tester.getRect(header);
    expect(rect.height, greaterThanOrEqualTo(48));
    // The whole caption row toggles: a tap on the caption word opens it.
    await tester.tap(find.text('Archived'));
    await tester.pumpAndSettle();
    expect(find.text('One'), findsOneWidget);
    final open = tester.getSemantics(find.bySemanticsLabel('Archived, 3')).getSemanticsData();
    expect(open.flagsCollection.isExpanded.toString(), 'Tristate.isTrue');
    // The far end of the row toggles too (the count and chevron).
    final row = tester.getRect(find.bySemanticsLabel('Archived, 3'));
    await tester.tapAt(Offset(row.right - 12, row.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('One'), findsNothing, reason: 'closed again');
    await dispose(tester);
  });

  testWidgets('the row reads the participant count once, in words; the bare number is not read', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await seed(db, 'g1', 'Lisbon');
    await db.setActiveParticipant('g1', 'p1');
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupListScreen(db: db, clientFactory: (_) => clientFor(offline())),
    ));
    await tester.pumpAndSettle();
    final data = tester.getSemantics(find.byType(ListTile)).getSemanticsData();
    final spoken = data.label;
    expect(spoken, contains('2 participants'));
    expect(RegExp('2 participants').allMatches(spoken).length, 1,
        reason: 'the count is read once, inside its words');
    final countText = find.descendant(
        of: find.byType(ListTile),
        matching: find.byWidgetPredicate((w) => w is Text && (w.data ?? '') == '2'));
    expect(countText, findsOneWidget);
    expect(find.ancestor(of: countText, matching: find.byType(ExcludeSemantics)), findsWidgets);
    await dispose(tester);
  });
}
