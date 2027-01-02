import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/screens/group_settings_screen.dart';
import 'package:godutch/screens/members_screen.dart';
import 'package:godutch/services/settings_service.dart';
import 'package:godutch/widgets/app_switch.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A client for tests about local data only: the settings screen asks the
/// server for pending invitations, which are none here.
http.Client localClient() => MockClient((req) async => http.Response(
    '[{"result":{"data":{"json":{"invitations":[]}}}}]', 200));

void main() {
  const group = Group(
    id: 'g1',
    name: 'Banff Trip',
    currency: '\$',
    role: 'ADMIN',
    participants: [
      Participant(id: 'alex', name: 'Alex'),
      Participant(id: 'bea', name: 'Bea'),
    ],
  );

  String freshGroupResponse(Map<String, dynamic> g) => jsonEncode([
        {
          'result': {
            'data': {
              'json': {'group': g},
            },
          },
        },
      ]);

  testWidgets('saving a rename posts groups.update and pops the fresh group', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    http.Request? updateRequest;
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        if (req.url.toString().contains('groups.update')) {
          updateRequest = req;
          return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
        }
        // groups.get: return the renamed group as the server's truth.
        return http.Response(
          freshGroupResponse({
            'id': 'g1',
            'name': 'Renamed Trip',
            'currency': '\$',
            'participants': [
              {'id': 'alex', 'name': 'Alex'},
              {'id': 'bea', 'name': 'Bea'},
            ],
          }),
          200,
        );
      }),
    );

    Group? popped;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async {
            popped = await Navigator.of(context).push<Group>(
              MaterialPageRoute(
                builder: (_) => GroupSettingsScreen(client: client, db: db, group: group),
              ),
            );
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, 'Banff Trip'), 'Renamed Trip');
    await tester.tap(find.byIcon(Icons.check));
    await tester.pumpAndSettle();

    expect(updateRequest, isNotNull);
    final sent = jsonDecode(updateRequest!.body) as Map<String, dynamic>;
    final formValues =
        (sent['0'] as Map<String, dynamic>)['json']['groupFormValues'] as Map<String, dynamic>;
    expect(formValues['name'], 'Renamed Trip');

    expect(popped, isNotNull);
    expect(popped!.name, 'Renamed Trip');
    // The fresh group should also have landed in the local cache.
    expect((await db.cachedGroup('g1'))?.name, 'Renamed Trip');
    // Same drift-stream-cancel/pending-Timer workaround
    // group_screen_test.dart already uses throughout (issue #57):
    // cancelling GroupSettingsScreen's watchExpensesForGroup
    // subscription in dispose() schedules a zero-duration Timer
    // (drift's StreamQueryStore.markAsClosed) that needs one more
    // pump to fire, or flutter_test's automatic end-of-test teardown
    // trips "A Timer is still pending even after the widget tree was
    // disposed" before it gets the chance.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });


  testWidgets('blank group name blocks save with an inline error', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    var updateCalled = false;
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        if (req.url.toString().contains('groups.update')) updateCalled = true;
        return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
      }),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupSettingsScreen(client: client, db: db, group: group),
    ));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, 'Banff Trip'), '');
    await tester.tap(find.byIcon(Icons.check));
    await tester.pumpAndSettle();

    expect(updateCalled, isFalse);
    expect(find.text('Group name is required.'), findsOneWidget);
    // Same drift-stream-cancel/pending-Timer workaround
    // group_screen_test.dart already uses throughout (issue #57):
    // cancelling GroupSettingsScreen's watchExpensesForGroup
    // subscription in dispose() schedules a zero-duration Timer
    // (drift's StreamQueryStore.markAsClosed) that needs one more
    // pump to fire, or flutter_test's automatic end-of-test teardown
    // trips "A Timer is still pending even after the widget tree was
    // disposed" before it gets the chance.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a group with no currencyCode shows Custom, prefilled with its symbol (issue #23)',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => http.Response('[{"result":{"data":{"json":{}}}}]', 200)),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupSettingsScreen(client: client, db: db, group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Custom'), findsOneWidget);
    expect(find.widgetWithText(TextField, '\$'), findsOneWidget);
    // Same drift-stream-cancel/pending-Timer workaround
    // group_screen_test.dart already uses throughout (issue #57):
    // cancelling GroupSettingsScreen's watchExpensesForGroup
    // subscription in dispose() schedules a zero-duration Timer
    // (drift's StreamQueryStore.markAsClosed) that needs one more
    // pump to fire, or flutter_test's automatic end-of-test teardown
    // trips "A Timer is still pending even after the widget tree was
    // disposed" before it gets the chance.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('clearing the custom currency symbol blocks save with an inline error',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    var updateCalled = false;
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        if (req.url.toString().contains('groups.update')) updateCalled = true;
        return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
      }),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupSettingsScreen(client: client, db: db, group: group),
    ));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, '\$'), '');
    await tester.tap(find.byIcon(Icons.check));
    await tester.pumpAndSettle();

    expect(updateCalled, isFalse);
    expect(find.text('Enter at least one character.'), findsOneWidget);
    // Same drift-stream-cancel/pending-Timer workaround
    // group_screen_test.dart already uses throughout (issue #57):
    // cancelling GroupSettingsScreen's watchExpensesForGroup
    // subscription in dispose() schedules a zero-duration Timer
    // (drift's StreamQueryStore.markAsClosed) that needs one more
    // pump to fire, or flutter_test's automatic end-of-test teardown
    // trips "A Timer is still pending even after the widget tree was
    // disposed" before it gets the chance.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('picking a real currency from the picker fills the symbol and sends its code',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    http.Request? updateRequest;
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        if (req.url.toString().contains('groups.update')) {
          updateRequest = req;
          return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
        }
        // Encoded as UTF-8: http.Response(String) is Latin-1 only, and '€'
        // isn't in it.
        return http.Response.bytes(
          utf8.encode(freshGroupResponse({
            'id': 'g1',
            'name': 'Banff Trip',
            'currency': '€',
            'currencyCode': 'EUR',
            'participants': [
              {'id': 'alex', 'name': 'Alex'},
              {'id': 'bea', 'name': 'Bea'},
            ],
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupSettingsScreen(client: client, db: db, group: group),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(InputDecorator, 'Custom'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Search currency...'), 'Euro');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Euro (EUR)'));
    await tester.pumpAndSettle();

    // Custom's symbol field should be gone now that a real currency is
    // selected -- nothing left to validate as "at least one character".
    expect(find.text('Currency symbol'), findsNothing);

    await tester.tap(find.byIcon(Icons.check));
    await tester.pumpAndSettle();

    expect(updateRequest, isNotNull);
    final sent = jsonDecode(updateRequest!.body) as Map<String, dynamic>;
    final formValues =
        (sent['0'] as Map<String, dynamic>)['json']['groupFormValues'] as Map<String, dynamic>;
    expect(formValues['currency'], '€');
    expect(formValues['currencyCode'], 'EUR');
    // Same drift-stream-cancel/pending-Timer workaround
    // group_screen_test.dart already uses throughout (issue #57):
    // cancelling GroupSettingsScreen's watchExpensesForGroup
    // subscription in dispose() schedules a zero-duration Timer
    // (drift's StreamQueryStore.markAsClosed) that needs one more
    // pump to fire, or flutter_test's automatic end-of-test teardown
    // trips "A Timer is still pending even after the widget tree was
    // disposed" before it gets the chance.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('editing group information sends it in the update request', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    http.Request? updateRequest;
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        if (req.url.toString().contains('groups.update')) {
          updateRequest = req;
          return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
        }
        return http.Response(
          freshGroupResponse({
            'id': 'g1',
            'name': 'Banff Trip',
            'currency': '\$',
            'information': 'Split hotel evenly.',
            'participants': [
              {'id': 'alex', 'name': 'Alex'},
              {'id': 'bea', 'name': 'Bea'},
            ],
          }),
          200,
        );
      }),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupSettingsScreen(client: client, db: db, group: group),
    ));
    await tester.pumpAndSettle();
    // The Appearance card's preview added a row above the notes field.
    await tester.scrollUntilVisible(find.widgetWithText(TextField, 'Group information'), 150,
        scrollable: find.byType(Scrollable).first);
    await tester.enterText(
      find.widgetWithText(TextField, 'Group information'),
      'Split hotel evenly.',
    );
    await tester.tap(find.byIcon(Icons.check));
    await tester.pumpAndSettle();

    expect(updateRequest, isNotNull);
    final sent = jsonDecode(updateRequest!.body) as Map<String, dynamic>;
    final formValues =
        (sent['0'] as Map<String, dynamic>)['json']['groupFormValues'] as Map<String, dynamic>;
    expect(formValues['information'], 'Split hotel evenly.');
    // Same drift-stream-cancel/pending-Timer workaround
    // group_screen_test.dart already uses throughout (issue #57):
    // cancelling GroupSettingsScreen's watchExpensesForGroup
    // subscription in dispose() schedules a zero-duration Timer
    // (drift's StreamQueryStore.markAsClosed) that needs one more
    // pump to fire, or flutter_test's automatic end-of-test teardown
    // trips "A Timer is still pending even after the widget tree was
    // disposed" before it gets the chance.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  // Issue #55: date span shown on this screen, computed from the
  // group's cached expenses -- first expense date to last.
  // Local, date-only DateTimes -- see the comment on date_span_calculator_test.dart's
  // expense() helper: AppDatabase's drift round-trip only preserves a
  // DateTime.utc(...) fixture's calendar date on a machine at UTC+0, and
  // shifts it a day west of UTC otherwise.
  testWidgets('shows the date span computed from the earliest and latest cached expense dates',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.replaceServerExpenses('g1', [
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Dinner',
        amountCents: 1000,
        paidBy: 'alex',
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 1)],
        date: DateTime(2026, 1, 2),
      ),
      Expense(
        id: 'e2',
        groupId: 'g1',
        title: 'Hotel',
        amountCents: 5000,
        paidBy: 'alex',
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 1)],
        date: DateTime(2026, 6, 15),
      ),
    ]);

    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: localClient(),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupSettingsScreen(client: client, db: db, group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Jan 2, 2026 – Jun 15, 2026'), findsOneWidget);
    // Same drift-stream-cancel/pending-Timer workaround
    // group_screen_test.dart already uses throughout (issue #57):
    // cancelling GroupSettingsScreen's watchExpensesForGroup
    // subscription in dispose() schedules a zero-duration Timer
    // (drift's StreamQueryStore.markAsClosed) that needs one more
    // pump to fire, or flutter_test's automatic end-of-test teardown
    // trips "A Timer is still pending even after the widget tree was
    // disposed" before it gets the chance.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('shows the em-dash placeholder when the group has no cached expenses',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: localClient(),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupSettingsScreen(client: client, db: db, group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.text('—'), findsOneWidget);
    // Same drift-stream-cancel/pending-Timer workaround
    // group_screen_test.dart already uses throughout (issue #57):
    // cancelling GroupSettingsScreen's watchExpensesForGroup
    // subscription in dispose() schedules a zero-duration Timer
    // (drift's StreamQueryStore.markAsClosed) that needs one more
    // pump to fire, or flutter_test's automatic end-of-test teardown
    // trips "A Timer is still pending even after the widget tree was
    // disposed" before it gets the chance.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  // Per-group mute: device-local, applied at once, apart from the form's
  // Save.
  testWidgets('notifications can be muted for this group alone', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.cacheGroup(group);
    await db.setNotificationsChecked('g1', at: DateTime(2026, 1, 1));

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupSettingsScreen(
        client: SpliitClient(
            baseUrl: 'https://example.test', httpClient: localClient()),
        db: db,
        group: group,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Notify me'), 150,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();

    expect(find.text('New expenses, payments and members.'), findsOneWidget);
    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();

    expect(await SettingsService().notificationMutedGroups(), {'g1'});
    expect(find.text('Muted: nothing from this group is notified about.'),
        findsOneWidget);

    // Unmuting starts from now rather than ringing for what was missed:
    // with no connection to read the newest entry, the next check does.
    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();
    expect(await SettingsService().notificationMutedGroups(), isEmpty);
    final row = (await db.groupRow('g1'))!;
    expect(row.notificationsCheckedAt, isNull);
    expect(row.notificationsCheckedActivityId, isNull);

    // See the first test for why. (issue #57)
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  // B6: deleting a group is scheduled seven days ahead, not immediate.
  testWidgets('delete schedules the group, says so, and keeps it cached and read-only', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.cacheGroup(group.copyWith(role: 'ADMIN'));
    http.Request? deleteRequest;
    final until = DateTime.utc(2026, 11, 10, 8);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        if (req.url.toString().contains('groups.delete')) {
          deleteRequest = req;
          return http.Response(
              '[{"result":{"data":{"json":{"scheduledDeletionAt":"${until.toIso8601String()}"}}}}]',
              200);
        }
        if (req.url.toString().contains('groups.get')) {
          return http.Response(
            freshGroupResponse({
              'id': 'g1',
              'name': 'Banff Trip',
              'currency': '\$',
              'role': 'ADMIN',
              'scheduledDeletionAt': until.toIso8601String(),
              'participants': [
                {'id': 'alex', 'name': 'Alex'},
              ],
            }),
            200,
          );
        }
        return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
      }),
    );

    Group? popped;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async {
            popped = await Navigator.of(context).push<Group>(
              MaterialPageRoute(
                builder: (_) => GroupSettingsScreen(
                    client: client, db: db, group: group.copyWith(role: 'ADMIN')),
              ),
            );
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text('Delete group'), 150,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Delete group'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete group'));
    await tester.pumpAndSettle();

    // Cloud's words: scheduled, read-only, seven days, can be cancelled.
    expect(find.text('Schedule this group for deletion?'), findsOneWidget);
    expect(
        find.text('“Banff Trip” will become read-only and be permanently deleted in seven days. '
            'You can cancel the deletion before then.'),
        findsOneWidget);
    expect(find.text('Deletion happens in seven days'), findsOneWidget);
    expect(find.text('Deletion does not settle outstanding debts.'), findsOneWidget);

    await tester.tap(find.text('Schedule deletion'));
    await tester.pumpAndSettle();

    expect(deleteRequest, isNotNull);
    expect(deleteRequest!.url.toString(), contains('groups.delete'));
    // Not treated as gone: stored with its date, and settings stays open.
    final cached = await db.cachedGroup('g1');
    expect(cached, isNotNull);
    expect(cached!.scheduledDeletionAt!.isAtSameMomentAs(until), isTrue);
    expect(cached.isReadOnly, isTrue);
    expect(popped, isNotNull);
    expect(popped!.scheduledDeletionAt!.isAtSameMomentAs(until), isTrue);

    // See the first test for why. (issue #57)
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a group scheduled for deletion is read-only in settings: no archive, delete or invites', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final deleting = group.copyWith(role: 'ADMIN', scheduledDeletionAt: DateTime.utc(2026, 11, 10, 8));
    await db.cacheGroup(deleting);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupSettingsScreen(
        client: SpliitClient(baseUrl: 'https://example.test', httpClient: localClient()),
        db: db,
        group: deleting,
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Changes are disabled because deletion is scheduled.'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsNothing, reason: 'nothing to save');
    await tester.scrollUntilVisible(find.text('Members'), 150, scrollable: find.byType(Scrollable).first);
    expect(find.byTooltip('Invite people'), findsNothing);
    await tester.scrollUntilVisible(find.text('Leave group'), 150, scrollable: find.byType(Scrollable).first);
    final leave = tester.widget<ListTile>(find.ancestor(of: find.text('Leave group'), matching: find.byType(ListTile)));
    expect(leave.enabled, isFalse);
    expect(find.text('Archive'), findsNothing);
    expect(find.text('Delete group'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  // B3: a friend ledger can't be renamed, archived, left or invited to.
  testWidgets('a friend ledger hides the actions Cloud refuses', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    const friend = Group(
      id: 'f1',
      name: 'Zoe',
      currency: '\$',
      groupType: 'FRIEND',
      role: 'ADMIN',
      participants: [
        Participant(id: 'me', name: 'Me'),
        Participant(id: 'zoe', name: 'Zoe'),
      ],
    );
    await db.cacheGroup(friend);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupSettingsScreen(
        client: SpliitClient(baseUrl: 'https://example.test', httpClient: localClient()),
        db: db,
        group: friend,
      ),
    ));
    await tester.pumpAndSettle();

    // The name can't be changed: Cloud names a friend ledger after the friend.
    final name = tester.widget<TextField>(find.widgetWithText(TextField, 'Zoe'));
    expect(name.readOnly, isTrue);
    await tester.scrollUntilVisible(find.text('Members'), 150, scrollable: find.byType(Scrollable).first);
    expect(find.byTooltip('Invite people'), findsNothing);
    expect(find.text('Leave group'), findsNothing);
    expect(find.text('Archive'), findsNothing);
    await tester.scrollUntilVisible(find.text('Delete friend ledger'), 150,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Delete friend ledger'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  // D4: the group's emoji and color, with the file's fixtures in reach.
  void appearanceTests() {
    const banff = Group(
      id: 'g1',
      name: 'Banff Trip',
      currency: '\$',
      role: 'ADMIN',
      participants: [
        Participant(id: 'alex', name: 'Alex'),
        Participant(id: 'bea', name: 'Bea'),
      ],
    );
    // The groups.create / groups.update body's groupFormValues.
    Map<String, dynamic> formValues(http.Request request) {
      final sent = jsonDecode(request.body) as Map<String, dynamic>;
      return (sent['0'] as Map<String, dynamic>)['json']['groupFormValues'] as Map<String, dynamic>;
    }

    http.Client recordingClient(void Function(http.Request) onWrite,
        {Map<String, dynamic>? group}) =>
        MockClient((req) async {
          final url = req.url.toString();
          if (url.contains('groups.create') || url.contains('groups.update')) {
            onWrite(req);
            if (url.contains('groups.create')) {
              return http.Response('[{"result":{"data":{"json":{"groupId":"g9"}}}}]', 200);
            }
            return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
          }
          if (url.contains('groups.get')) {
            return http.Response.bytes(
              utf8.encode(freshGroupResponse(group ??
                  {
                    'id': 'g1',
                    'name': 'Banff Trip',
                    'currency': '\$',
                    'participants': [
                      {'id': 'alex', 'name': 'Alex'},
                      {'id': 'bea', 'name': 'Bea'},
                    ],
                  })),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (url.contains('invitations.list')) {
            return http.Response('[{"result":{"data":{"json":{"invitations":[]}}}}]', 200);
          }
          return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
        });

    Future<void> pickEmoji(WidgetTester tester, String emoji) async {
      await tester.scrollUntilVisible(find.text('Group emoji'), 150,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Group emoji'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel(emoji).last, warnIfMissed: false);
      await tester.pumpAndSettle();
    }

    Future<void> pickColor(WidgetTester tester, String name) async {
      await tester.scrollUntilVisible(find.text('Group color'), 150,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Group color'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel(name).last, warnIfMissed: false);
      await tester.pumpAndSettle();
    }

    testWidgets('creating sends the emoji and color picked', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      http.Request? create;
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: recordingClient((r) => create ??= r,
            group: {
              'id': 'g9',
              'name': 'Lisbon Trip',
              'currency': '\$',
              'emoji': '🏖️',
              'color': 'teal',
              'participants': [
                {'id': 'p1', 'name': 'Me'},
              ],
            }),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupSettingsScreen.create(db: db, client: client),
      ));
      await tester.pumpAndSettle();

      await tester.enterText(find.widgetWithText(TextField, 'Group name'), 'Lisbon Trip');
      await pickEmoji(tester, '🏖️');
      await pickColor(tester, 'Teal');
      expect(find.text('🏖️'), findsWidgets, reason: 'preview shows the pick');

      await tester.tap(find.byIcon(Icons.check));
      await tester.pumpAndSettle();

      expect(create, isNotNull);
      final sent = formValues(create!);
      expect(sent['emoji'], '🏖️');
      expect(sent['color'], 'teal');
      final cached = await db.cachedGroup('g9');
      expect(cached?.emoji, '🏖️');
      expect(cached?.color, 'teal');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('a custom emoji typed in the field is taken, and plain text refused', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: recordingClient((_) {}));
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupSettingsScreen.create(db: db, client: client),
      ));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('Group emoji'), 150,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Group emoji'));
      await tester.pumpAndSettle();
      final field = find.widgetWithText(TextField, 'Type or paste any emoji');
      await tester.enterText(field, 'abc');
      await tester.pumpAndSettle();
      expect(find.text('Enter a single emoji.'), findsOneWidget);
      expect(find.byType(BottomSheet), findsOneWidget, reason: 'still choosing');
      await tester.enterText(field, '🦕');
      await tester.pumpAndSettle();
      // Taken: the sheet closes with the emoji as the preview.
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('🦕'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('editing sends only what changed: an unchanged look sends neither', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(banff);
      http.Request? update;
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: recordingClient((r) => update = r),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupSettingsScreen(client: client, db: db, group: banff),
      ));
      await tester.pumpAndSettle();

      await tester.enterText(find.widgetWithText(TextField, 'Banff Trip'), 'Renamed Trip');
      await tester.tap(find.byIcon(Icons.check));
      await tester.pumpAndSettle();
      expect(update, isNotNull);
      final sent = formValues(update!);
      expect(sent.containsKey('emoji'), isFalse);
      expect(sent.containsKey('color'), isFalse);

      update = null;
      final withLook = banff.copyWith(emoji: '🏠', color: 'blue');
      await db.cacheGroup(withLook);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupSettingsScreen(client: client, db: db, group: withLook),
      ));
      await tester.pumpAndSettle();
      // Change only the color: the emoji stays as it is.
      await pickColor(tester, 'Pink');
      await tester.tap(find.byIcon(Icons.check));
      await tester.pumpAndSettle();
      expect(update, isNotNull);
      final second = formValues(update!);
      expect(second['color'], 'pink');
      expect(second.containsKey('emoji'), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('clearing the emoji and the color sends the empty values', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final withLook = banff.copyWith(emoji: '🏠', color: 'blue');
      await db.cacheGroup(withLook);
      http.Request? update;
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: recordingClient((r) => update = r, group: {
          'id': 'g1',
          'name': 'Banff Trip',
          'currency': '\$',
          'emoji': '',
          'color': '',
          'participants': [
            {'id': 'alex', 'name': 'Alex'},
            {'id': 'bea', 'name': 'Bea'},
          ],
        }),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupSettingsScreen(client: client, db: db, group: withLook),
      ));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('Group emoji'), 150,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Group emoji'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('No emoji'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Group color'), 150,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Group color'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('No color').last, warnIfMissed: false);
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.check));
      await tester.pumpAndSettle();

      expect(update, isNotNull);
      final sent = formValues(update!);
      expect(sent['emoji'], '');
      expect(sent['color'], isNull);
      final cached = await db.cachedGroup('g1');
      expect(cached?.emoji, '');
      expect(cached?.color, '');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('an unsaved emoji or color counts as a change: leaving asks', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(banff);
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: recordingClient((_) {}));
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => GroupSettingsScreen(client: client, db: db, group: banff))),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await pickColor(tester, 'Red');
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('a friend ledger has no appearance card, and the Members row opens the Members screen', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const friend = Group(
        id: 'f1',
        name: 'Zoe',
        currency: '\$',
        groupType: 'FRIEND',
        role: 'ADMIN',
        participants: [
          Participant(id: 'me', name: 'Me'),
          Participant(id: 'zoe', name: 'Zoe'),
        ],
      );
      await db.cacheGroup(friend);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupSettingsScreen(
          client: SpliitClient(baseUrl: 'https://example.test', httpClient: localClient()),
          db: db,
          group: friend,
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Appearance'), findsNothing);
      await tester.scrollUntilVisible(find.text('Members'), 150, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Members'));
      await tester.pumpAndSettle();
      expect(find.byType(MembersScreen), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Members'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    for (final (symbol, code) in [('Rs', 'INR'), ('₹', 'INR'), ('Rs.', null), ('XX', 'XAF')]) {
      testWidgets('a new emoji sends the currency back as Cloud stores it ($symbol, $code)', (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        http.Request? update;
        final client = SpliitClient(
          baseUrl: 'https://example.test',
          httpClient: recordingClient((r) => update ??= r, group: {
            'id': 'g1',
            'name': 'Banff Trip',
            'ledger': {'currency': symbol, 'currencyCode': code},
            'participants': [
              {'id': 'alex', 'name': 'Alex'},
              {'id': 'bea', 'name': 'Bea'},
            ],
          }),
        );
        // As the app has it: read from the server, so shown its own way.
        final group = (await tester.runAsync(() => client.fetchGroup('g1')))!.copyWith(role: 'ADMIN');
        await tester.pumpWidget(MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: GroupSettingsScreen(client: client, db: db, group: group),
        ));
        await tester.pumpAndSettle();
        await pickEmoji(tester, '🏖️');
        await tester.tap(find.byIcon(Icons.check));
        await tester.pumpAndSettle();

        // Cloud refuses any difference from the stored pair once there are
        // expenses, an unset code read as ''.
        final sent = formValues(update!);
        expect(sent['emoji'], '🏖️');
        expect(sent['currency'], symbol);
        expect(sent['currencyCode'], code ?? '');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 1));
      });
    }

    testWidgets('a cache refresh does not throw away an unsaved emoji or color, nor typed text', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(banff.copyWith(emoji: '🏠', color: 'blue'));
      final client = SpliitClient(baseUrl: 'https://example.test', httpClient: recordingClient((_) {}));
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupSettingsScreen(client: client, db: db, group: banff.copyWith(emoji: '🏠', color: 'blue')),
      ));
      await tester.pumpAndSettle();

      // Pick another emoji and color, and type a new name and note.
      await pickEmoji(tester, '🏖️');
      await pickColor(tester, 'Pink');
      // Back up the form to the name, then the notes.
      await tester.scrollUntilVisible(find.widgetWithText(TextField, 'Group name'), -150,
          scrollable: find.byType(Scrollable).first);
      await tester.enterText(find.widgetWithText(TextField, 'Group name'), 'Banff 2027');
      await tester.scrollUntilVisible(find.widgetWithText(TextField, 'Group information'), 150,
          scrollable: find.byType(Scrollable).first);
      await tester.enterText(find.widgetWithText(TextField, 'Group information'), 'Bring skis.');
      await tester.pumpAndSettle();

      // A background refresh rewrites the group in the cache (same look).
      await db.cacheGroup(banff.copyWith(emoji: '🏠', color: 'blue'));
      await tester.pumpAndSettle();

      // The picks are still shown, and the form is still dirty: Save enabled.
      expect(find.text('🏖️'), findsWidgets, reason: 'the picked emoji is still the preview');
      expect(find.text('Pink'), findsOneWidget, reason: 'the picked color still shows');
      expect(find.text('Banff 2027'), findsOneWidget);
      expect(find.text('Bring skis.'), findsOneWidget);
      expect(tester.widget<IconButton>(
          find.ancestor(of: find.byIcon(Icons.check), matching: find.byType(IconButton))).onPressed,
          isNotNull);
      // Leaving asks about the unsaved changes.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  }

  appearanceTests();
}