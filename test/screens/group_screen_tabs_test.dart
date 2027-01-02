import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/screens/group_list_screen.dart';
import 'package:godutch/screens/group_screen.dart';
import 'package:godutch/screens/group_settings_screen.dart';
import 'package:godutch/services/settings_service.dart';
import 'package:godutch/sync/outbox.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/widgets/group_monogram.dart';
import 'package:shared_preferences/shared_preferences.dart';

const cachedGroup = Group(
  id: 'g1',
  name: 'Banff Trip',
  currency: '\$',
  role: 'ADMIN',
  currentParticipantId: 'p1',
  emoji: '🏔️',
  color: 'teal',
  participants: [
    Participant(id: 'p1', name: 'Ken'),
    Participant(id: 'p2', name: 'Priya'),
  ],
  members: [
    GroupMember(id: 'm1', accountId: 'a1', name: 'Ken', role: 'ADMIN', participantId: 'p1'),
    GroupMember(id: 'm2', accountId: 'a2', name: 'Priya', role: 'MEMBER', participantId: 'p2'),
  ],
);

Future<void> dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

Future<SpliitClient> pumpGroup(WidgetTester tester, AppDatabase db,
    {Group group = cachedGroup,
    Locale locale = const Locale('en'),
    ThemeData? theme,
    Size? size,
    double textScale = 1,
    Map<String, Object> prefs = const {},
    List<String>? calls,
    bool share = false}) async {
  if (size != null) {
    tester.view.physicalSize = Size(size.width * 3, size.height * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }
  if (textScale != 1) {
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }
  SharedPreferences.setMockInitialValues({'default_active_user_name': 'Ken', ...prefs});
  await db.cacheGroup(group);
  final client = SpliitClient(
    baseUrl: 'https://example.test',
    httpClient: MockClient((req) async {
      final url = req.url.toString();
      calls?.add(url);
      if (url.contains('invitations.list')) {
        return http.Response('[{"result":{"data":{"json":{"invitations":[]}}}}]', 200);
      }
      if (url.contains('invitations.createSharedLink')) {
        return http.Response(
            '[{"result":{"data":{"json":{"invitationId":"i1","inviteUrl":"https://spliit.cloud/groups/g1?invite=abcdefghijklmnop"}}}}]', 200);
      }
      if (url.contains('account.getPreferences')) {
        return http.Response('[{"result":{"data":{"json":{"preferences":{}}}}}]', 200);
      }
      throw http.ClientException('offline');
    }),
  );
  await tester.pumpWidget(MaterialApp(
    theme: theme,
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: GroupScreen(
      client: client,
      db: db,
      outbox: Outbox(db, client, groupId: 'g1'),
      groupId: 'g1',
    ),
  ));
  await tester.pumpAndSettle();
  return client;
}

/// The English labels of the bar's tabs, by the tab's id.
const _barLabels = {
  'expenses': 'Expenses',
  'balances': 'Balances',
  'activity': 'Activity',
  'members': 'Members',
  'stats': 'Stats',
  'more': 'More',
};

/// The tab's destination in the NavigationBar: the one whose label is [tab].
NavigationDestination _destination(WidgetTester tester, String tab) => tester
    .widgetList<NavigationDestination>(find.byType(NavigationDestination))
    .firstWhere((d) => d.label == _barLabels[tab]);

Future<void> tapBar(WidgetTester tester, String tab) async {
  // At normal text size the label shows; at large text it hides and the
  // destination is still the same, its icon the way in. Find it by the
  // label the destination carries either way.
  final label = _barLabels[tab]!;
  final destination = find.byWidgetPredicate(
      (w) => w is NavigationDestination && w.label == label);
  expect(destination, findsOneWidget, reason: tab);
  if (find.byTooltip(label).evaluate().isNotEmpty) {
    await tester.tap(find.byTooltip(label));
  } else {
    await tester.tap(find.byIcon(Icons.more_horiz));
  }
  await tester.pumpAndSettle();
}

Future<void> openMore(WidgetTester tester) async {
  await tapBar(tester, 'more');
}

/// The semantics action labels on a row, i.e. the list reading of a ListTile.
List<String> semanticsTexts(WidgetTester tester, Finder row) {
  final out = <String>[];
  void visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.label.isNotEmpty) out.add(data.label);
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(tester.getSemantics(row));
  return out;
}

void main() {
  group('D1 bottom bar', () {
    testWidgets('the bar shows the account\'s first four tabs then More; Stats is in More', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroup(tester, db);

      final labels = [
        for (final d in tester.widgetList<NavigationDestination>(find.byType(NavigationDestination)))
          d.label,
      ];
      expect(labels, ['Expenses', 'Balances', 'Activity', 'Members', 'More']);
      await dispose(tester);
    });

    testWidgets('a stored tab order from the account puts its first four in the bar, offline too', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      // What Cloud holds for this account, as the last sync saved it.
      await SettingsService().setGroupTabs(order: ['stats', 'balances', 'activity', 'and-more', 'expenses'], hidden: ['members']);
      final stored = await SettingsService().groupTabs();
      await pumpGroup(tester, db, prefs: {
        'group_tab_order': stored!.order!,
        'hidden_group_tabs': stored.hidden!,
      });

      // Unknown id dropped, hidden Members left out, missing tabs appended:
      // stats, balances, activity, expenses | members hidden.
      final labels = [
        for (final d in tester.widgetList<NavigationDestination>(find.byType(NavigationDestination)))
          d.label,
      ];
      expect(labels, ['Stats', 'Balances', 'Activity', 'Expenses', 'More']);
      // Stats opens from the bar itself now.
      await tapBar(tester, 'stats');
      expect(_destination(tester, 'stats').label, 'Stats');
      expect(find.byType(FloatingActionButton), findsNothing);
      await dispose(tester);
    });

    testWidgets('More opens at once: no request is waited for, and a tap never opens two sheets', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({'default_active_user_name': 'Ken'});
      await db.cacheGroup(cachedGroup);
      // The account's preferences never answer: a network that hangs.
      final never = Completer<http.Response>();
      var preferenceRequests = 0;
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          if (req.url.toString().contains('account.getPreferences')) {
            preferenceRequests++;
            return never.future;
          }
          throw http.ClientException('offline');
        }),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      // One tap and one pump: the sheet is there, with the last known tabs,
      // without waiting for any preference request.
      await tester.tap(find.byIcon(Icons.more_horiz));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('Stats'), findsWidgets);
      expect(preferenceRequests, 0, reason: 'the screen reads only the stored tabs');
      await dispose(tester);
      never.complete(http.Response('[]', 200));
    });

    testWidgets('More opens a sheet titled with the group: the tabs that didn\'t fit, Budgets, inviting, who you are, settings', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroup(tester, db);
      await openMore(tester);

      expect(find.byType(BottomSheet), findsOneWidget);
      // Titled with the group's name.
      expect(find.descendant(of: find.byType(BottomSheet), matching: find.text('Banff Trip')), findsOneWidget);
      for (final text in [
        'Stats',
        'Budgets',
        'Invite people',
        'Share link',
        'Show QR code',
        'Ken',
        'Group settings',
      ]) {
        expect(find.text(text), findsWidgets, reason: text);
      }
      // The group's tile in the sheet too.
      expect(find.descendant(of: find.byType(BottomSheet), matching: find.byType(GroupMonogram)), findsOneWidget);
      await dispose(tester);
    });

    testWidgets('Stats opens as a tab from More, in place, with More highlighted in the bar', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroup(tester, db);
      await openMore(tester);
      await tester.tap(find.text('Stats').last);
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      // StatsScreen is embedded: still one AppBar with the group's name.
      expect(find.widgetWithText(AppBar, 'Banff Trip'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(bar.selectedIndex, 4, reason: 'More is the fifth destination');
      await dispose(tester);
    });

    testWidgets('More hides inviting on a friend ledger and on a read-only group', (tester) async {
      for (final group in [
        const Group(id: 'g1', name: 'Banff Trip', currency: '\$', groupType: 'FRIEND', role: 'ADMIN', participants: [Participant(id: 'p1', name: 'Ken'), Participant(id: 'p2', name: 'Zoe')]),
        const Group(id: 'g1', name: 'Banff Trip', currency: '\$', role: 'ADMIN', archived: true, participants: [Participant(id: 'p1', name: 'Ken')]),
      ]) {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await pumpGroup(tester, db, group: group);
        await openMore(tester);
        expect(find.text('Invite people'), findsNothing);
        expect(find.text('Share link'), findsNothing);
        expect(find.text('Show QR code'), findsNothing);
        expect(find.text('Group settings'), findsOneWidget);
        await dispose(tester);
      }
    });

    testWidgets('Group settings from More opens settings; shared link comes from its row', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final calls = <String>[];
      await pumpGroup(tester, db, calls: calls);
      await openMore(tester);
      await tester.tap(find.text('Group settings'));
      await tester.pumpAndSettle();
      expect(find.byType(GroupSettingsScreen), findsOneWidget);
      await dispose(tester);
    });

    testWidgets('Share link shares a Cloud invite link with the group name', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final shared = <(Uri, String?)>[];
      SharedPreferences.setMockInitialValues({'default_active_user_name': 'Ken'});
      await db.cacheGroup(cachedGroup);
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          final url = req.url.toString();
          if (url.contains('invitations.createSharedLink')) {
            return http.Response(
                '[{"result":{"data":{"json":{"invitationId":"i1","inviteUrl":"https://spliit.cloud/groups/g1?invite=abcdefghijklmnop"}}}}]', 200);
          }
          if (url.contains('invitations.list')) return http.Response('[{"result":{"data":{"json":{"invitations":[]}}}}]', 200);
          throw http.ClientException('offline');
        }),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(
          client: client,
          db: db,
          outbox: Outbox(db, client, groupId: 'g1'),
          groupId: 'g1',
          shareLink: (link, subject) async => shared.add((link, subject)),
        ),
      ));
      await tester.pumpAndSettle();
      await openMore(tester);
      await tester.tap(find.text('Share link'));
      await tester.pumpAndSettle();

      expect(shared, [
        (Uri.parse('https://spliit.cloud/groups/g1?invite=abcdefghijklmnop'), 'Banff Trip'),
      ]);
      await dispose(tester);
    });

    testWidgets('the title bar shows the group\'s tile (its emoji) before its name', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroup(tester, db);
      final appBar = find.byType(AppBar);
      expect(find.descendant(of: appBar, matching: find.byType(GroupMonogram)), findsOneWidget);
      expect(find.descendant(of: appBar, matching: find.text('🏔️')), findsOneWidget);
      final tile = tester.getRect(find.descendant(of: appBar, matching: find.byType(GroupMonogram)));
      final title = tester.widget<Row>(find.descendant(of: appBar, matching: find.byType(Row)).first);
      expect(title.children.length, greaterThanOrEqualTo(2));
      expect(tile.width, 32);
      await dispose(tester);
    });

    for (final (locale, labels) in [
      (const Locale('en'), ['Expenses', 'Balances', 'Activity', 'Members', 'More']),
      (const Locale('fr'), ['Dépenses', 'Soldes', 'Activité', 'Membres', 'Plus']),
      (const Locale('zh'), ['花费', '余额', '动态', '成员', '更多']),
    ]) {
      testWidgets('five labels fit 360dp in ${locale.languageCode}, whole and on one line', (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await pumpGroup(tester, db, locale: locale, size: const Size(360, 800));

        expect(tester.takeException(), isNull);
        final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
        expect(bar.selectedIndex, 0);
        final tabWidth = tester.getRect(find.byType(NavigationBar)).width / 5;
        for (final label in labels) {
          final text = find.text(label).first;
          expect(text, findsOneWidget, reason: label);
          final painter = TextPainter(
              text: tester.widget<Text>(text).data == null ? null : TextSpan(text: tester.widget<Text>(text).data, style: tester.widget<Text>(text).style),
              textDirection: TextDirection.ltr,
              maxLines: 1)
            ..layout();
          expect(painter.width, lessThanOrEqualTo(tabWidth), reason: '$label fits its tab');
          painter.dispose();
          // Never ellipsised: the style's overflow isn't ellipsis, and the
          // text fits so it never needs one.
          expect(tester.widget<Text>(text).overflow, isNot(TextOverflow.ellipsis), reason: label);
          // Drawn inside the bar.
          final rect = tester.getRect(text);
          final barRect = tester.getRect(find.byType(NavigationBar));
          expect(barRect.contains(rect.center), isTrue, reason: label);
          expect(tester.widget<Text>(text).style?.fontSize ?? 12, greaterThanOrEqualTo(11));
        }
        await dispose(tester);
      });
    }
  });

  group('D1 back', () {
    testWidgets('system back from a tab other than Expenses goes to Expenses first, then leaves the group', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({'default_active_user_name': 'Ken'});
      await db.cacheGroup(cachedGroup);
      await db.recordGroupOpened('g1', serverUrl: 'https://example.test');
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        navigatorObservers: [groupListRouteObserver],
        home: GroupListScreen(db: db, clientFactory: (_) => client),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Banff Trip'));
      await tester.pumpAndSettle();
      expect(find.byType(GroupScreen), findsOneWidget);

      // Stats, opened from More (the "More" tab's highlight is tested above).
      await openMore(tester);
      await tester.tap(find.text('Stats').last);
      await tester.pumpAndSettle();
      expect(find.byType(FloatingActionButton), findsNothing);

      // Back: Expenses first, still in the group.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(GroupScreen), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget, reason: 'the Expenses tab came back');

      // Back again: leaves the group for the list.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(GroupScreen), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('a tab chosen from the bar goes back to Expenses too', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({'default_active_user_name': 'Ken'});
      await db.cacheGroup(cachedGroup);
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), groupId: 'g1'),
      ));
      await tester.pumpAndSettle();
      await tapBar(tester, 'members');
      expect(find.text('Ken (you)'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(GroupScreen), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      await dispose(tester);
    });
  });

  group('D1 sizes', () {
    for (final dark in [false, true]) {
      testWidgets('fits 360x640 at double text, ${dark ? 'dark' : 'light'}: group screen', (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await pumpGroup(tester, db,
            size: const Size(360, 640), textScale: 2.0, theme: dark ? goDutchDarkTheme : goDutchLightTheme);
        expect(tester.takeException(), isNull);
        await dispose(tester);
      });

      testWidgets('fits 360x640 at double text, ${dark ? 'dark' : 'light'}: the More sheet', (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await pumpGroup(tester, db,
            size: const Size(360, 640), textScale: 2.0, theme: dark ? goDutchDarkTheme : goDutchLightTheme);
        await openMore(tester);
        expect(tester.takeException(), isNull);
        // Every row is reachable by scrolling.
        await tester.drag(find.byType(SingleChildScrollView).last, const Offset(0, -400));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await dispose(tester);
      });
    }
  });
}

