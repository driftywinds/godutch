import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/api/cloud_connection.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/main.dart';
import 'package:godutch/models/account.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/screens/account_screen.dart';
import 'package:godutch/screens/group_list_screen.dart';
import 'package:godutch/screens/welcome_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/error_log.dart';

// What happens to the session, and to what this phone alone has, when the
// connection or the server lets the app down.

const _base = 'https://example.test';
const _me = CloudAccount(id: 'me', name: 'Ken', email: 'ken@example.test');

typedef Answer = Future<http.Response> Function(http.Request request);

http.Response _ok(Object json) => http.Response(
    jsonEncode([
      {
        'result': {
          'data': {'json': json}
        }
      }
    ]),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'});

Future<http.Response> _healthy(http.Request request) async {
  final path = request.url.path;
  if (path.endsWith('/get-session')) {
    return http.Response(jsonEncode({'user': _me.toJson()}), 200);
  }
  if (path.endsWith('/sign-out')) return http.Response('{}', 200);
  if (path.endsWith('account.groups')) {
    return _ok({
      'groups': [
        {'id': 'g1', 'name': 'Trip', 'currency': '\$'}
      ]
    });
  }
  return _ok({});
}

void main() {
  late AppDatabase db;
  late CloudConnection connection;

  setUp(() async {
    SharedPreferences.setMockInitialValues(
        {'cloud_cache_owner': 'me', 'reopen_last_group': false});
    connection = CloudConnection(
        baseUrl: _base, account: _me, cookies: {'better-auth.session_token': 'tok'});
    db = AppDatabase(NativeDatabase.memory());
    await db.cacheGroup(const Group(
        id: 'g1',
        name: 'Trip',
        currency: '\$',
        currentParticipantId: 'p1',
        participants: [Participant(id: 'p1', name: 'Ken', accountId: 'me')]));
    await db.recordGroupOpened('g1', serverUrl: _base, at: DateTime(2026, 11, 1));
    // Added offline, and only on this phone.
    await db.into(db.expenses).insert(ExpensesCompanion.insert(
        id: 'local-1',
        groupId: 'g1',
        title: 'Offline dinner',
        amountCents: 5000,
        paidBy: 'p1',
        paidForJson: '[{"participantId":"p1","shares":100}]',
        date: DateTime.utc(2026, 11, 12),
        pending: const Value(true)));
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> launch(WidgetTester tester, Answer answer) async {
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      navigatorObservers: [groupListRouteObserver],
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: AppRoot(
          db: db,
          connection: connection,
          clientFactory: (_) => SpliitClient(
              baseUrl: _base,
              connection: connection,
              httpClient: MockClient(answer))),
    ));
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  }

  Future<int> unsent() async => (await db.pendingExpensesForGroup('g1')).length;

  testWidgets('opened with no connection, the app shows the saved groups',
      (tester) async {
    await launch(tester, (_) async => throw const SocketException('offline'));

    expect(find.byType(WelcomeScreen), findsNothing);
    expect(find.byType(GroupListScreen), findsOneWidget);
    expect(find.text('Trip'), findsOneWidget);
    expect(connection.hasSession, isTrue);
    expect(await unsent(), 1);
    await close(tester);
  });

  testWidgets('one request refused, with the session still good, changes nothing',
      (tester) async {
    expectUnexpectedError<SpliitApiException>('Refreshing cloud groups');
    await launch(tester, (request) async {
      if (request.url.path.endsWith('/get-session')) return _healthy(request);
      return http.Response('{}', 401);
    });

    expect(find.byType(GroupListScreen), findsOneWidget);
    expect(connection.hasSession, isTrue);
    expect(await unsent(), 1);
    await close(tester);
  });

  testWidgets('a session the server ended keeps what was not sent yet',
      (tester) async {
    await launch(tester, (request) async {
      if (request.url.path.endsWith('/get-session')) return http.Response('null', 200);
      return http.Response('{}', 401);
    });

    expect(connection.hasSession, isFalse);
    expect(connection.account?.id, 'me');
    expect(await unsent(), 1);
    expect(find.byType(GroupListScreen), findsOneWidget);
    await close(tester);
  });

  for (final offline in [false, true]) {
    testWidgets(
        'signing out ${offline ? 'offline' : 'online'} warns about the unsent expense, '
        'then clears the phone', (tester) async {
      await launch(tester, (request) async {
        if (offline && request.url.path.endsWith('/sign-out')) {
          throw const SocketException('offline');
        }
        return _healthy(request);
      });
      await tester.tap(find.byTooltip('Account'));
      await settle(tester);
      await tester.scrollUntilVisible(find.byIcon(Icons.logout), 200,
          scrollable: find.byType(Scrollable).last);
      await tester.tap(find.byIcon(Icons.logout));
      await settle(tester);

      final dialog = find.byWidgetPredicate((w) => w is AlertDialog);
      expect(dialog, findsOneWidget);
      expect(
          find.descendant(of: dialog, matching: find.textContaining('1 expense')),
          findsOneWidget);
      expect(await unsent(), 1, reason: 'nothing goes before the answer');

      await tester.tap(
          find.descendant(of: dialog, matching: find.byType(TextButton)).last);
      await settle(tester);

      // Clearing the phone is real work, which pumping doesn't wait for.
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await settle(tester);

      expect(connection.hasSession, isFalse);
      expect(find.byType(AccountScreen), findsNothing);
      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(await db.allJoinedGroups(), isEmpty);
      expect(await unsent(), 0);
      await close(tester);
    });
  }
}
