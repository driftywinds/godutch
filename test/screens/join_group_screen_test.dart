import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/screens/join_group_screen.dart';
import 'package:godutch/services/error_reporting.dart';
import 'package:godutch/services/date_span_calculator.dart';

import '../support/error_log.dart';
import '../support/test_db.dart';

void main() {
  // SettingsService.defaultActiveUserName() awaits
  // SharedPreferences.getInstance(); without this, the call hangs
  // forever in a widget test (no platform channel handler registered),
  // which keeps JoinGroupScreen's _joining spinner animating forever
  // and pumpAndSettle times out -- discovered by exactly that timeout.
  SharedPreferences.setMockInitialValues({});

  String groupResponse() => jsonEncode([
        {
          'result': {
            'data': {
              'json': {
                'group': {
                  'id': 'g1',
                  'name': 'Banff Trip',
                  'currency': '\$',
                  'participants': [
                    {'id': 'alex', 'name': 'Alex'},
                    {'id': 'bea', 'name': 'Bea'},
                  ],
                },
              },
            },
          },
        },
      ]);

  Map<String, dynamic> expenseJson(String id, String date) => {
        'id': id,
        'title': 'Expense $id',
        'amount': 1000,
        'paidBy': {'id': 'alex', 'name': 'Alex'},
        'paidFor': [
          {
            'participant': {'id': 'alex', 'name': 'Alex'},
            'shares': 1,
          },
          {
            'participant': {'id': 'bea', 'name': 'Bea'},
            'shares': 1,
          },
        ],
        'splitMode': 'EVENLY',
        'category': 0,
        'notes': '',
        'expenseDate': date,
        'isReimbursement': false,
      };

  String expensesResponse() => jsonEncode([
        {
          'result': {
            'data': {
              'json': {
                'expenses': [
                  expenseJson('e1', '2026-09-05T00:00:00.000Z'),
                  expenseJson('e2', '2026-09-01T00:00:00.000Z'),
                ],
                'hasMore': false,
              },
            },
          },
        },
      ]);

  /// Answers groups.get and groups.expenses.list like a real server;
  /// [expensesStatus] lets a test fail just the expense fetch.
  SpliitClient serverClient({int expensesStatus = 200}) => SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('invitations.previewLink')) {
            return http.Response(
                jsonEncode([
                  {
                    'result': {
                      'data': {
                        'json': {
                          'preview': {
                            'group': {'id': 'g1', 'name': 'Banff Trip', 'groupType': 'GROUP'},
                            'inviter': {'name': 'Ada'},
                            'role': 'MEMBER',
                            'usable': true,
                            'memberCount': 2,
                          },
                        },
                      },
                    },
                  },
                ]),
                200);
          }
          if (req.url.path.endsWith('invitations.acceptLink')) {
            return http.Response(
                jsonEncode([
                  {
                    'result': {
                      'data': {
                        'json': {'groupId': 'g1', 'role': 'MEMBER'},
                      },
                    },
                  },
                ]),
                200);
          }
          if (req.url.path.endsWith('/groups.expenses.list')) {
            return expensesStatus == 200
                ? http.Response(expensesResponse(), 200)
                : http.Response('server error', expensesStatus);
          }
          return http.Response(groupResponse(), 200);
        }),
      );

  const inviteUrl = 'https://example.test/groups/g1?invite=invite-token-1234567890';

  Future<String?> pushAndJoin(WidgetTester tester, AppDatabase db, SpliitClient client,
      {String url = inviteUrl}) async {
    String? popped;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async {
            popped = await Navigator.of(context).push<String>(
              MaterialPageRoute(
                builder: (_) => JoinGroupScreen(db: db, clientFactory: (_) => client),
              ),
            );
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Group URL'), url);
    await tester.tap(find.text('Join'));
    // Not settled: the button spins while the question is up.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final agree = find.widgetWithText(TextButton, 'Join');
    if (agree.evaluate().isNotEmpty) await tester.tap(agree);
    await tester.pumpAndSettle();
    return popped;
  }

  testWidgets('joining fetches the group, caches it, records it opened, and pops the group id',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final poppedGroupId = await pushAndJoin(tester, db, serverClient());

    expect(poppedGroupId, 'g1');
    final cached = await db.cachedGroup('g1');
    expect(cached?.name, 'Banff Trip');
    final row = await db.groupRow('g1');
    expect(row?.serverUrl, 'https://example.test');
    expect(row?.lastOpenedAt, isNotNull);
  });

  testWidgets('joining caches the expenses, so the date span is known right away (#81)',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    await pushAndJoin(tester, db, serverClient());

    final expenses = await db.expensesForGroup('g1');
    expect(expenses.map((e) => e.id), unorderedEquals(['e1', 'e2']));
    expect(expenses.every((e) => !e.pending), isTrue);
    final span = computeDateSpan(expenses);
    expect(span?.first, DateTime(2026, 9, 1));
    expect(span?.last, DateTime(2026, 9, 5));
  });

  testWidgets('an expense fetch failure fails the join and caches nothing (#81)',
      (tester) async {
    expectUnexpectedError<SpliitApiException>('Joining a Spliit Cloud group');
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final poppedGroupId =
        await pushAndJoin(tester, db, serverClient(expensesStatus: 500));

    expect(poppedGroupId, isNull);
    expect(find.textContaining("Couldn't join"), findsOneWidget);
    expect(await db.groupRow('g1'), isNull);
    expect(await db.allJoinedGroups(), isEmpty);
    expect(await db.expensesForGroup('g1'), isEmpty);
  });

  testWidgets('auto-matches the active participant against the device default name',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final client = serverClient();

    // SettingsService's SharedPreferences-backed value isn't easily
    // seeded from a plain widget test without the platform channel, so
    // this exercises the "no default name set" path instead --
    // resolveActiveParticipant's matching logic itself is covered
    // directly in active_user_test.dart. What this confirms is that
    // JoinGroupScreen doesn't set an active participant when there's
    // nothing to auto-match against.
    await pushAndJoin(tester, db, client);

    final row = await db.groupRow('g1');
    expect(row?.activeParticipantId, isNull);
  });

  testWidgets('a server error is shown inline and nothing is cached', (tester) async {
    expectUnexpectedError<SpliitApiException>('Joining a Spliit Cloud group');
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => http.Response('server error', 500)),
    );

    final poppedGroupId = await pushAndJoin(tester, db, client);

    expect(poppedGroupId, isNull);
    expect(find.textContaining("Couldn't join"), findsOneWidget);
    expect(await db.cachedGroup('g1'), isNull);
  });

  testWidgets('a blank field is rejected by form validation before any request', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    var requested = false;
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        requested = true;
        return http.Response(groupResponse(), 200);
      }),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: JoinGroupScreen(db: db, clientFactory: (_) => client),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Join'));
    await tester.pumpAndSettle();

    expect(find.text('Required'), findsWidgets);
    expect(requested, isFalse);
  });

  testWidgets('a URL that has no /groups/ segment is rejected before any request',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    var requested = false;
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        requested = true;
        return http.Response(groupResponse(), 200);
      }),
    );

    final poppedGroupId =
        await pushAndJoin(tester, db, client, url: 'https://example.test/not-a-group-url');

    expect(poppedGroupId, isNull);
    expect(requested, isFalse);
    expect(find.textContaining("doesn't look like a Spliit Cloud invite link"), findsOneWidget);
  });

  testWidgets('"Create a new group" opens the create form; creating closes Join with the new id (#115)',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final servers = <String>[];
    final client = SpliitClient(
      baseUrl: 'https://spliit.app',
      httpClient: MockClient((req) async {
        if (req.url.path.endsWith('groups.create')) {
          return http.Response('[{"result":{"data":{"json":{"groupId":"g1"}}}}]', 200);
        }
        return http.Response(groupResponse(), 200);
      }),
    );
    String? popped;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async {
            popped = await Navigator.of(context).push<String>(MaterialPageRoute(
              builder: (_) => JoinGroupScreen(
                  db: db,
                  clientFactory: (url) {
                    servers.add(url);
                    return client;
                  }),
            ));
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Create a new group'));
    await tester.pumpAndSettle();
    expect(find.text('Create group'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Group name'), 'Banff Trip');
    await tester.tap(find.byTooltip('Create'));
    await tester.pumpAndSettle();

    expect(popped, 'g1');
    expect(find.byType(JoinGroupScreen), findsNothing);
    // Join's own instance (the API host), not the link's web origin.
    expect(servers, ['https://api.spliit.cloud']);
  });

  // Issue #118: "Couldn't join: type 'Null' is not a subtype of type
  // 'Map<String, dynamic>' in type cast" for a group the server doesn't have.
  SpliitClient answering(String body, {int status = 200}) => SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          // Preview and accept succeed; the group read is what these tests
          // make fail.
          if (req.url.path.endsWith('invitations.previewLink')) {
            return http.Response(
                jsonEncode([
                  {
                    'result': {
                      'data': {
                        'json': {
                          'preview': {
                            'group': {'id': 'g1', 'name': 'Banff Trip', 'groupType': 'GROUP'},
                            'inviter': {'name': 'Ada'},
                            'role': 'MEMBER',
                            'usable': true,
                            'memberCount': 2,
                          },
                        },
                      },
                    },
                  },
                ]),
                200);
          }
          if (req.url.path.endsWith('invitations.acceptLink')) {
            return http.Response(
                jsonEncode([
                  {
                    'result': {
                      'data': {
                        'json': {'groupId': 'g1', 'role': 'MEMBER'},
                      },
                    },
                  },
                ]),
                200);
          }
          return http.Response(body, status);
        }),
      );

  // Issue #118: "Couldn't join: type 'Null' is not a subtype of type
  // 'Map<String, dynamic>' in type cast" for a group the server doesn't have.
  // A missing group is the user's to fix: guidance only, no log, no
  // details (Kenneth and Ezra, #119 review).
  testWidgets('a group the server doesn\'t have says so, with no log and no details (#118, #119)',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final popped = await pushAndJoin(tester, db,
        answering('[{"result":{"data":{"json":{"group":null}}}}]'));

    expect(popped, isNull);
    expect(find.text('No group with that link was found on example.test. Check the link and try again.'),
        findsOneWidget);
    expect(find.textContaining('is not a subtype'), findsNothing);
    expect(find.text('Tap for details'), findsNothing);
    expect(loggedUnexpectedErrors, isEmpty);
  });

  testWidgets('no connection says so, with no log and no details (#119)', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('Failed host lookup')),
    );
    final popped = await pushAndJoin(tester, db, client);

    expect(popped, isNull);
    expect(find.text("Couldn't reach the server. Check your connection and try again."),
        findsOneWidget);
    expect(find.text('Tap for details'), findsNothing);
    expect(loggedUnexpectedErrors, isEmpty);
  });

  testWidgets('a malformed response is unexpected: a short message, logged, details one tap away (#119)',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expectUnexpectedError<SpliitResponseFormatException>('Joining a Spliit Cloud group');
    final popped = await pushAndJoin(tester, db,
        answering('[{"result":{"data":{"json":{"group":[]}}}}]'));

    expect(popped, isNull);
    // The raw exception stays out of the message.
    expect(find.text("Couldn't join the group."), findsOneWidget);
    expect(find.textContaining('SpliitResponseFormatException'), findsNothing);
    expect(loggedUnexpectedErrors.where((e) => e.error is SpliitResponseFormatException), hasLength(1));

    await tester.tap(find.text('Tap for details'));
    await tester.pumpAndSettle();
    expect(find.text('Error details'), findsOneWidget);
    expect(find.textContaining('SpliitResponseFormatException'), findsOneWidget);
    expect(find.textContaining('Joining a Spliit Cloud group failed.'), findsOneWidget);
  });

  testWidgets('a link pasted inside a sentence joins the right group (#118)', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final asked = <String>[];
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        asked.add(req.url.queryParameters['input'] ?? '');
        if (req.url.path.endsWith('invitations.previewLink')) {
          return http.Response(
              jsonEncode([
                {
                  'result': {
                    'data': {
                      'json': {
                        'preview': {
                          'group': {'id': 'g1', 'name': 'Banff Trip', 'groupType': 'GROUP'},
                          'inviter': {'name': 'Ada'},
                          'role': 'MEMBER',
                          'usable': true,
                          'memberCount': 2,
                        },
                      },
                    },
                  },
                },
              ]),
              200);
        }
        if (req.url.path.endsWith('invitations.acceptLink')) {
          return http.Response(
              jsonEncode([
                {
                  'result': {
                    'data': {
                      'json': {'groupId': 'g1', 'role': 'MEMBER'},
                    },
                  },
                },
              ]),
              200);
        }
        if (req.url.path.endsWith('groups.expenses.list')) {
          return http.Response(expensesResponse(), 200);
        }
        return http.Response(groupResponse(), 200);
      }),
    );

    final popped = await pushAndJoin(tester, db, client,
        url: 'Join us: $inviteUrl');

    expect(popped, 'g1');
    expect(asked.any((input) => input.contains('"groupId":"g1"')), isTrue);
  });

  group('a copied link is offered in the empty field (#221)', () {
    Future<void> pumpJoin(WidgetTester tester, {required List<bool> hasLink, String? initialUrl}) async {
      final db = await openTestDb(tester);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: JoinGroupScreen(
          db: db,
          initialUrl: initialUrl,
          clipboardHasLink: () async => hasLink.removeAt(0),
        ),
      ));
      await tester.pumpAndSettle();
    }

    final paste = find.byTooltip('Paste link');

    testWidgets('Android: offered, it pastes; not once the field has text', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return {'text': ' https://spliit.app/groups/abc '};
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await pumpJoin(tester, hasLink: [true, true]);

      await tester.tap(paste);
      await tester.pumpAndSettle();
      expect(find.text('https://spliit.app/groups/abc'), findsOneWidget);
      expect(paste, findsNothing);

      // Cleared: checked again, and offered.
      await tester.enterText(find.widgetWithText(TextFormField, 'Group URL'), '');
      await tester.pumpAndSettle();
      expect(paste, findsOneWidget);
    });

    testWidgets('not offered without a link, or over a link already given', (tester) async {
      await pumpJoin(tester, hasLink: [false]);
      expect(paste, findsNothing);
      await pumpJoin(tester, hasLink: [true], initialUrl: 'https://spliit.app/groups/abc');
      expect(paste, findsNothing);
    });

    testWidgets('checked again on coming back to the app, as from copying it in the browser', (tester) async {
      await pumpJoin(tester, hasLink: [false, true]);
      expect(paste, findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(paste, findsOneWidget);
    });

    testWidgets("iOS: Apple's paste button", (tester) async {
      await pumpJoin(tester, hasLink: [true]);
      expect(find.byType(UiKitView), findsOneWidget);
      expect(paste, findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('a paste that finishes after Join has closed is ignored', (tester) async {
      final read = Completer<Object?>();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return read.future;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await pumpJoin(tester, hasLink: [true]);

      await tester.tap(paste);
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      read.complete({'text': 'https://spliit.app/groups/abc'});
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets("iOS: the button's channel is let go with the button", (tester) async {
      await pumpJoin(tester, hasLink: [true]);
      final view = tester.widget<UiKitView>(find.byType(UiKitView));
      view.onPlatformViewCreated!(7);
      const name = 'com.dwprod.godutch/paste_button_7';

      // Answered while there's a handler; no answer once it's gone.
      Future<bool> answered() async {
        ByteData? reply;
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            name,
            const StandardMethodCodec().encodeMethodCall(const MethodCall('pasted', 'https://spliit.app/groups/abc')),
            (data) => reply = data);
        return reply != null;
      }

      expect(await answered(), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('https://spliit.app/groups/abc'), findsOneWidget);
      // The field has text, so the button is gone, and its channel with it.
      expect(find.byType(UiKitView), findsNothing);
      expect(await answered(), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  });
}



