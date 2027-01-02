import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:godutch/api/cloud_connection.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/models/account.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/screens/members_screen.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/widgets/group_monogram.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/error_log.dart';

const me = CloudAccount(id: 'me', name: 'Amogh', email: 'me@example.test');

/// The group's full read as the server answers it: id, name, roster, members
/// with their accounts and roles, and the pending invitations.
const people = [
  Participant(id: 'p1', name: 'Amogh', accountId: 'me'),
  Participant(id: 'p2', name: 'Priya', accountId: 'a2'),
  Participant(id: 'p3', name: 'Jonas', accountId: 'a3'),
  Participant(id: 'p4', name: 'Mei'),
];

const admins = Group(
  id: 'g1',
  name: 'Lisbon 2026',
  currency: '€',
  currencyCode: 'EUR',
  role: 'ADMIN',
  currentParticipantId: 'p1',
  participants: people,
  memberCount: 3,
  members: [
    GroupMember(id: 'm1', accountId: 'me', name: 'Amogh', role: 'ADMIN', participantId: 'p1'),
    GroupMember(id: 'm2', accountId: 'a2', name: 'Priya', role: 'ADMIN', participantId: 'p2'),
    GroupMember(id: 'm3', accountId: 'a3', name: 'Jonas', role: 'MEMBER', participantId: 'p3'),
  ],
);

Expense paidBy(String payer, int cents, List<String> forWho, {String id = 'e1'}) => Expense(
      id: id,
      groupId: 'g1',
      title: 'Dinner',
      amountCents: cents,
      paidBy: payer,
      paidFor: [for (final p in forWho) ExpenseShare(participantId: p, shares: 1)],
      splitMode: SplitMode.evenly,
      date: DateTime.utc(2026, 11, 1),
    );

SpliitClient cloud({
  List<Map<String, dynamic>> invites = const [],
  void Function(String)? onMutate,
  String? updatedRole,
  bool preconditionFailed = false,
  List<Map<String, dynamic>>? members,
}) {
  final connection = CloudConnection(baseUrl: 'https://example.test', account: me, cookies: {'better-auth.session_token': 't'});
  return SpliitClient(
    baseUrl: 'https://example.test',
    connection: connection,
    httpClient: MockClient((req) async {
      final path = req.url.path;
      String ok(Object json) => '{"result":{"data":{"json":${jsonEncode(json)}}}}';
      // Encoded as UTF-8: http.Response(String) is Latin-1 only, and '€'
      // isn't in it.
      http.Response json(String body, [int status = 200]) => http.Response.bytes(utf8.encode(body), status,
          headers: {'content-type': 'application/json; charset=utf-8'});
      if (path.endsWith('invitations.list')) {
        return json('[${ok({'invitations': invites})}]');
      }
      if (path.endsWith('groups.members.updateRole')) {
        onMutate?.call('role:${req.body}');
        return json('[${ok({})}]');
      }
      if (path.endsWith('groups.members.remove')) {
        onMutate?.call('remove:${req.body}');
        if (preconditionFailed && !req.body.contains('settleBalances')) {
          return json('[{"error":{"json":{"data":{"code":"PRECONDITION_FAILED"},"message":"Unsettled balances"}}}]', 412);
        }
        return json('[${ok({})}]');
      }
      if (path.endsWith('invitations.revoke')) {
        onMutate?.call('revoke:${req.body}');
        return json('[${ok({})}]');
      }
      if (path.contains('groups.get')) {
        final group = {
          'group': {
            'id': 'g1',
            'name': 'Lisbon 2026',
            'currency': '€',
            'currencyCode': 'EUR',
            'role': 'ADMIN',
            'members': members ??
                [
                  {'id': 'm1', 'accountId': 'me', 'account': {'id': 'me', 'name': 'Amogh'}, 'role': 'ADMIN', 'status': 'ACTIVE', 'ledgerParticipant': {'id': 'p1'}},
                  {'id': 'm2', 'accountId': 'a2', 'account': {'id': 'a2', 'name': 'Priya'}, 'role': 'ADMIN', 'status': 'ACTIVE', 'ledgerParticipant': {'id': 'p2'}},
                  {'id': 'm3', 'accountId': 'a3', 'account': {'id': 'a3', 'name': 'Jonas'}, 'role': updatedRole ?? 'MEMBER', 'status': 'ACTIVE', 'ledgerParticipant': {'id': 'p3'}},
                ],
            'participants': [
              {'id': 'p1', 'name': 'Amogh'},
              {'id': 'p2', 'name': 'Priya'},
              {'id': 'p3', 'name': 'Jonas'},
              {'id': 'p4', 'name': 'Mei'},
            ],
          },
        };
        return json('[${ok(group)}]');
      }
      throw http.ClientException('offline');
    }),
  );
}

Future<void> pumpMembers(WidgetTester tester, AppDatabase db, Group group,
    {SpliitClient? client, String? activeUserId = 'p1', bool embedded = false, ThemeData? theme}) async {
  await tester.pumpWidget(MaterialApp(
    theme: theme,
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: embedded
        ? Scaffold(body: MembersScreen(client: client ?? cloud(), db: db, group: group, activeUserId: activeUserId, embedded: true))
        : MembersScreen(client: client ?? cloud(), db: db, group: group, activeUserId: activeUserId),
  ));
  await tester.pumpAndSettle();
}

Future<void> dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('lists everyone: roles, invite status, no account yet, and balances in words', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    // Priya paid 30 for Amogh, Priya and Jonas: Amogh owes 10, Priya gets 20
    // back, Jonas owes 10, Mei is settled.
    await db.replaceServerExpenses('g1', [paidBy('p2', 3000, ['p1', 'p2', 'p3'])]);
    await pumpMembers(tester, db, admins, embedded: true);

    // You first ("(you)"), then by name.
    final names = [
      for (final t in tester.widgetList<Text>(find.byType(Text)))
        if (const ['Amogh (you)', 'Jonas', 'Mei', 'Priya'].contains(t.data)) t.data,
    ];
    expect(names, ['Amogh (you)', 'Jonas', 'Mei', 'Priya']);
    expect(find.text('Admin'), findsNWidgets(2));
    expect(find.text('Member'), findsOneWidget);
    expect(find.text('No account yet'), findsOneWidget);
    // Balances in words: gets back green, owes red, settled muted.
    expect(find.text('gets back €20.00'), findsOneWidget);
    expect(find.text('owes €10.00'), findsNWidgets(2));
    expect(find.text('settled up'), findsOneWidget);
    final colors = SpliitColors.of(tester.element(find.byType(MembersScreen)));
    expect(tester.widget<Text>(find.text('gets back €20.00')).style?.color, colors.moneyPositive);
    expect(tester.widget<Text>(find.text('owes €10.00').first).style?.color, colors.moneyNegative);
    // Avatars are circles of initials, as other screens color people.
    expect(find.byType(Monogram), findsNWidgets(4));
    await dispose(tester);
  });

  testWidgets('pending invitations are listed with who may revoke them', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final client = cloud(invites: [
      {'id': 'i1', 'email': 'zed@example.test', 'temporaryName': 'Zed', 'role': 'MEMBER', 'status': 'PENDING', 'canRevoke': true},
      {'id': 'i2', 'email': 'rita@example.test', 'role': 'MEMBER', 'status': 'PENDING', 'canRevoke': false},
    ]);
    await pumpMembers(tester, db, admins, client: client, embedded: true);

    expect(find.textContaining('Invited'), findsNWidgets(2));
    expect(find.text('Zed'), findsOneWidget);
    expect(find.text('rita@example.test'), findsOneWidget);
    expect(find.byTooltip('Revoke invitation'), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('Invite people makes an invite link and shows it', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    var created = 0;
    final connection = CloudConnection(baseUrl: 'https://example.test', account: me, cookies: {'better-auth.session_token': 't'});
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      connection: connection,
      httpClient: MockClient((req) async {
        final path = req.url.path;
        if (path.endsWith('invitations.list')) return http.Response('[{"result":{"data":{"json":{"invitations":[]}}}}]', 200);
        if (path.endsWith('invitations.createSharedLink')) {
          created++;
          return http.Response(
              '[{"result":{"data":{"json":{"invitationId":"i1","inviteUrl":"https://spliit.cloud/groups/g1?invite=abc"}}}}]', 200);
        }
        throw http.ClientException('offline');
      }),
    );
    await pumpMembers(tester, db, admins, client: client);
    await tester.tap(find.text('Invite people'));
    await tester.pumpAndSettle();
    expect(created, 1);
    expect(find.textContaining('https://spliit.cloud/groups/g1?invite=abc'), findsWidgets);
    await dispose(tester);
  });

  testWidgets('an admin changes a role and the fresh group shows it', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final calls = <String>[];
    final client = cloud(onMutate: calls.add, updatedRole: 'ADMIN');
    await pumpMembers(tester, db, admins, client: client, embedded: true);

    // Jonas (member): tally is the only one with an action.
    expect(find.byIcon(Icons.more_horiz), findsNWidgets(2), reason: 'Priya and Jonas, not you, nor Mei');
    await tester.tap(find.ancestor(of: find.text('Jonas'), matching: find.byType(InkWell)).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Make admin'));
    await tester.pumpAndSettle();

    expect(calls.single, contains('"memberId":"m3"'));
    expect(calls.single, contains('"role":"ADMIN"'));
    expect(calls.single, contains('"groupId":"g1"'));
    // Read back and cached: Jonas is an admin now, as the list shows.
    expect(find.text('Admin'), findsNWidgets(3));
    expect((await db.cachedGroup('g1'))!.members.where((m) => m.role == 'ADMIN').length, 3);
    await dispose(tester);
  });

  testWidgets('removing a member asks first, then asks to settle unsettled balances', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final calls = <String>[];
    final client = cloud(onMutate: calls.add, preconditionFailed: true);
    await pumpMembers(tester, db, admins, client: client, embedded: true);

    await tester.tap(find.ancestor(of: find.text('Jonas'), matching: find.byType(InkWell)).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove member').last);
    await tester.pumpAndSettle();
    expect(find.text('Remove Jonas?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Remove member'));
    await tester.pumpAndSettle();
    expect(find.textContaining('unsettled balances'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Remove member'));
    await tester.pumpAndSettle();

    expect(calls, [
      contains('"memberId":"m3"'),
      contains('"settleBalances":true'),
    ]);
    await dispose(tester);
  });

  testWidgets('a non-admin sees nobody to manage and nobody to invite', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final member = Group(
      id: 'g1',
      name: 'Lisbon 2026',
      currency: '€',
      currencyCode: 'EUR',
      role: 'MEMBER',
      currentParticipantId: 'p1',
      participants: people,
      memberCount: 3,
      members: admins.members,
    );
    await pumpMembers(tester, db, member, embedded: true);

    expect(find.byIcon(Icons.more_horiz), findsNothing);
    expect(find.text('Invite people'), findsNothing);
    // Tapping someone does nothing: no tap target at all.
    final row = tester.widget<InkWell>(
        find.ancestor(of: find.text('Jonas'), matching: find.byType(InkWell)).first);
    expect(row.onTap, isNull);
    await tester.tap(find.text('Jonas'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    await dispose(tester);
  });

  testWidgets('works offline from the cache, with the balances it already has', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.replaceServerExpenses('g1', [paidBy('p2', 3000, ['p1', 'p2', 'p3'])]);
    final connection = CloudConnection(baseUrl: 'https://example.test', account: me, cookies: {'better-auth.session_token': 't'});
    final offline = SpliitClient(
      baseUrl: 'https://example.test',
      connection: connection,
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    await pumpMembers(tester, db, admins, client: offline);

    expect(find.text('Amogh (you)'), findsOneWidget);
    expect(find.text('owes €10.00'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    await dispose(tester);
  });

  testWidgets('a friend ledger has nobody to invite or manage', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    const friend = Group(
      id: 'f1',
      name: 'Zoe',
      currency: '€',
      currencyCode: 'EUR',
      groupType: 'FRIEND',
      role: 'ADMIN',
      currentParticipantId: 'p1',
      participants: [Participant(id: 'p1', name: 'Amogh', accountId: 'me'), Participant(id: 'p2', name: 'Zoe', accountId: 'a2')],
      members: [
        GroupMember(id: 'm1', accountId: 'me', name: 'Amogh', role: 'ADMIN', participantId: 'p1'),
        GroupMember(id: 'm2', accountId: 'a2', name: 'Zoe', role: 'MEMBER', participantId: 'p2'),
      ],
    );
    await pumpMembers(tester, db, friend, embedded: true);
    expect(find.text('Invite people'), findsNothing);
    expect(find.byIcon(Icons.more_horiz), findsNothing);
    expect(find.text('Amogh (you)'), findsOneWidget);
    expect(find.text('Zoe'), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('the standalone screen has an app bar', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await pumpMembers(tester, db, admins);
    expect(find.widgetWithText(AppBar, 'Members'), findsOneWidget);
    await dispose(tester);
  });

  for (final dark in [false, true]) {
    testWidgets('fits 360x640 at double text, ${dark ? 'dark' : 'light'}', (tester) async {
      tester.view.physicalSize = const Size(360 * 3, 640 * 3);
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.replaceServerExpenses('g1', [paidBy('p2', 300000, ['p1', 'p2', 'p3'])]);
      await pumpMembers(tester, db, admins, embedded: true, theme: dark ? goDutchDarkTheme : goDutchLightTheme);
      expect(tester.takeException(), isNull);
      await dispose(tester);
    });
  }

  group('review items', () {
    testWidgets('parent rebuilds do not re-request invitations: one list request over three rebuilds', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      var listRequests = 0;
      final connection = CloudConnection(baseUrl: 'https://example.test', account: me, cookies: {'better-auth.session_token': 't'});
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        connection: connection,
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('invitations.list')) {
            listRequests++;
            return http.Response('[{"result":{"data":{"json":{"invitations":[]}}}}]', 200);
          }
          throw http.ClientException('offline');
        }),
      );
      // A parent that rebuilds: a counter passed as the screen's key-less
      // wrapper, so the same State object gets didUpdateWidget each time.
      var rebuilds = 0;
      late StateSetter setOuter;
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: StatefulBuilder(builder: (context, setState) {
          setOuter = setState;
          return Scaffold(
            body: Column(children: [
              Text('rebuilds: $rebuilds'),
              Expanded(
                child: MembersScreen(
                    client: client, db: db, group: admins, activeUserId: 'p1', embedded: true),
              ),
            ]),
          );
        }),
      ));
      await tester.pumpAndSettle();
      expect(listRequests, 1);
      for (var i = 0; i < 3; i++) {
        setOuter(() => rebuilds++);
        await tester.pumpAndSettle();
      }
      expect(find.text('rebuilds: 3'), findsOneWidget);
      expect(listRequests, 1);
      await dispose(tester);
    });

    testWidgets('pull to refresh reloads the group; a failure shows the same error and keeps the list', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      var fail = false;
      var groupReads = 0;
      final connection = CloudConnection(baseUrl: 'https://example.test', account: me, cookies: {'better-auth.session_token': 't'});
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        connection: connection,
        httpClient: MockClient((req) async {
          final path = req.url.path;
          if (path.endsWith('invitations.list')) {
            return http.Response('[{"result":{"data":{"json":{"invitations":[]}}}}]', 200);
          }
          if (path.contains('groups.get')) {
            groupReads++;
            if (fail) return http.Response('server error', 500);
            return http.Response.bytes(utf8.encode(jsonEncode([
              {
                'result': {
                  'data': {
                    'json': {
                      'group': {
                        'id': 'g1',
                        'name': 'Lisbon 2027',
                        'currency': '€',
                        'currencyCode': 'EUR',
                        'role': 'ADMIN',
                        'members': [
                          {'id': 'm1', 'accountId': 'me', 'account': {'id': 'me', 'name': 'Amogh'}, 'role': 'ADMIN', 'status': 'ACTIVE', 'ledgerParticipant': {'id': 'p1'}},
                        ],
                        'participants': [
                          {'id': 'p1', 'name': 'Amogh'},
                          {'id': 'p2', 'name': 'Priya'},
                        ],
                      }
                    }
                  }
                }
              }
            ])), 200, headers: {'content-type': 'application/json; charset=utf-8'});
          }
          throw http.ClientException('offline');
        }),
      );
      await pumpMembers(tester, db, admins, client: client);
      expect(find.text('Amogh (you)'), findsOneWidget);

      // Pull down: the group is read again and the fresh one shows.
      await tester.fling(find.text('Amogh (you)'), const Offset(0, 400), 1200);
      await tester.pumpAndSettle();
      expect(groupReads, 1);
      expect(find.text('Amogh (you)'), findsOneWidget);
      expect(find.text('Jonas'), findsNothing, reason: 'the reloaded roster has no Jonas');
      expect((await db.cachedGroup('g1'))!.name, 'Lisbon 2027');

      // Pull down when the read fails: an error snack bar, the cached list
      // stays, and nothing crashes.
      expectUnexpectedError<SpliitApiException>('Reading the group back');
      fail = true;
      await tester.fling(find.text('Amogh (you)'), const Offset(0, 400), 1200);
      await tester.pumpAndSettle();
      expect(groupReads, 2);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text("The server couldn't do that."), findsOneWidget);
      expect(find.text('Amogh (you)'), findsOneWidget);
      await dispose(tester);
    });

    testWidgets('a pending participant and its matching invitation are one row, with Revoke', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const group = Group(
        id: 'g1',
        name: 'Lisbon 2026',
        currency: '€',
        currencyCode: 'EUR',
        role: 'ADMIN',
        currentParticipantId: 'p1',
        participants: [
          Participant(id: 'p1', name: 'Amogh', accountId: 'me'),
          Participant(id: 'p9', name: 'Eva', pending: true),
        ],
        members: [
          GroupMember(id: 'm1', accountId: 'me', name: 'Amogh', role: 'ADMIN', participantId: 'p1'),
        ],
      );
      // The server's invitation list names Eva by her temporary name.
      final client = cloud(invites: [
        {'id': 'i9', 'email': 'eva@example.test', 'temporaryName': 'Eva', 'role': 'MEMBER', 'status': 'PENDING', 'canRevoke': true},
      ]);
      await db.replaceServerExpenses('g1', [paidBy('p1', 2000, ['p1', 'p9'])]);
      await pumpMembers(tester, db, group, client: client, embedded: true);

      // The participant and the invitation are one row: "Eva" appears once.
      expect(find.text('Eva'), findsOneWidget);
      // Not in the Members section either (she's pending).
      expect(find.textContaining('Invited'), findsWidgets);
      // The revoke action is on the merged row.
      expect(find.byTooltip('Revoke invitation'), findsOneWidget);
      // Her balance is visible on the row.
      expect(find.textContaining('owes €10.00'), findsOneWidget);
      await dispose(tester);
    });
  });

  group('layout (review)', () {
    testWidgets('at 412dp the balance sits at the right, vertically centred on the row', (tester) async {
      tester.view.physicalSize = const Size(412 * 3, 892 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      // Priya paid 30 for Amogh, Priya and Jonas: Jonas owes 10.
      await db.replaceServerExpenses('g1', [paidBy('p2', 3000, ['p1', 'p2', 'p3'])]);
      await pumpMembers(tester, db, admins, embedded: true);

      final jonas = find.ancestor(of: find.text('Jonas'), matching: find.byType(InkWell)).first;
      final rowRect = tester.getRect(jonas);
      final balance = find.text('owes €10.00').last;
      final balanceRect = tester.getRect(balance);
      // The balance's centre is on the row's centre line (within a pixel).
      expect((balanceRect.center.dy - rowRect.center.dy).abs(), lessThan(1.0));
      // To the right of the name, not under the role.
      final nameRect = tester.getRect(find.text('Jonas'));
      expect(balanceRect.left, greaterThan(nameRect.right));
      final roleRect = tester.getRect(find.text('Member').first);
      expect(balanceRect.top, lessThan(roleRect.bottom));
      await dispose(tester);
    });

    testWidgets('a name is never broken to make room for the balance, at any text size', (tester) async {
      tester.view.physicalSize = const Size(360 * 3, 892 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final scale in [1.0, 1.25, 1.5, 1.75, 2.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await db.replaceServerExpenses('g1', [paidBy('p2', 300000, ['p1', 'p2', 'p3'])]);
        await pumpMembers(tester, db, admins, embedded: true);
        for (final text in [find.text('Jonas'), find.text('Member').first]) {
          final paragraph = tester.renderObject<RenderParagraph>(text);
          expect(paragraph.size.width, greaterThanOrEqualTo(paragraph.getMaxIntrinsicWidth(double.infinity) - 0.5),
              reason: '$scale');
        }
        await dispose(tester);
      }
    });

    testWidgets('at 360dp with double text the balance goes under the role, left aligned with the name, nothing overflows', (tester) async {
      tester.view.physicalSize = const Size(360 * 3, 640 * 3);
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final dark in [false, true]) {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await db.replaceServerExpenses('g1', [paidBy('p2', 300000, ['p1', 'p2', 'p3'])]);
        await pumpMembers(tester, db, admins, embedded: true,
            theme: dark ? goDutchDarkTheme : goDutchLightTheme);
        expect(tester.takeException(), isNull);

        final jonas = find.ancestor(of: find.text('Jonas'), matching: find.byType(InkWell)).first;
        final nameRect = tester.getRect(find.text('Jonas'));
        final roleRect = tester.getRect(find.text('Member').first);
        final balance = find.descendant(of: jonas, matching: find.text('owes €1,000.00'));
        expect(balance, findsOneWidget);
        final balanceRect = tester.getRect(balance);
        // Under the role, starting at the name's left edge (not cut off, not
        // centred at the right).
        expect(balanceRect.top, greaterThanOrEqualTo(roleRect.bottom - 0.5));
        // Its arrow starts at the name's left edge; the words follow the arrow.
        final arrow = find.descendant(of: jonas, matching: find.byIcon(Icons.arrow_upward));
        expect((tester.getRect(arrow).left - nameRect.left).abs(), lessThan(2.0));
        // Within the row.
        final rowRect = tester.getRect(jonas);
        expect(rowRect.contains(balanceRect.center), isTrue);
        expect(tester.takeException(), isNull);
        await dispose(tester);
      }
    });
  });
}
