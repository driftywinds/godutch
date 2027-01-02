import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:godutch/api/cloud_connection.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/account.dart';
import 'package:godutch/models/activity.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/services/notifications/activity_poller.dart';
import 'package:godutch/services/notifications/notification_message.dart';
import 'package:godutch/services/settings_service.dart';

import '../../support/error_log.dart';

/// Remembers what went to the shade, in order.
class RecordingSink implements NotificationSink {
  final shown = <NotificationMessage>[];
  final summaries = <NotificationMessage>[];

  /// What the phone's settings let through; null when nothing.
  Set<NotificationCategory>? allowed = NotificationCategory.values.toSet();

  /// How many it posts before it stops being able to.
  int? room;

  @override
  Future<Set<NotificationCategory>?> allowedCategories() async => allowed;

  @override
  Future<bool> show(NotificationMessage message) async {
    if (message.isSummary) {
      summaries.add(message);
      return true;
    }
    if (room case final room? when shown.length >= room) return false;
    shown.add(message);
    return true;
  }
}

void main() {
  const baseUrl = 'https://example.test';

  /// A new activity-log entry, as Cloud sends it: `data.summary` is the
  /// expense's title.
  Map<String, dynamic> entry({
    required String id,
    required String type,
    required DateTime at,
    String? actor = 'Ana',
    String? title = 'Lunch',
    String actorId = 'ana',
  }) =>
      {
        'id': id,
        'time': at.toUtc().toIso8601String(),
        'type': type,
        'actorId': actorId,
        'actorName': actor,
        'subjectType': title == null ? null : 'EXPENSE',
        'subjectId': title == null ? null : 'e-$id',
        'expense': null,
        'data': title == null
            ? null
            : {'kind': 'expense', 'summary': title, 'title': title},
      };

  String pageBody(List<Map<String, dynamic>> activities) => jsonEncode([
        {
          'result': {
            'data': {
              'json': {
                'activities': activities,
                'hasMore': false,
                'nextCursor': 20,
              }
            }
          }
        }
      ]);

  Future<AppDatabase> cachedGroup() async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.cacheGroup(const Group(
      id: 'g1',
      name: 'Banff Trip',
      currency: '\$',
      participants: [Participant(id: 'p1', name: 'Ken')],
    ));
    await db.recordGroupOpened('g1', serverUrl: baseUrl, at: DateTime(2026, 11, 1));
    return db;
  }

  /// The poller wired to a fake server that answers with [activities].
  Future<(ActivityPoller, RecordingSink, List<Uri>)> pollerFor(
    AppDatabase db,
    List<Map<String, dynamic>> activities, {
    DateTime? markAt,
    String? markId,
    Map<String, Object> prefs = const {'notifications_enabled': true},
    DateTime? now,
    Future<http.Response> Function(http.Request request)? answer,
    int maxGroups = 10,
  }) async {
    SharedPreferences.setMockInitialValues(prefs);
    if (markAt != null) {
      await db.setNotificationsChecked('g1', activityId: markId, at: markAt);
    }
    final requests = <Uri>[];
    final client = SpliitClient(
      baseUrl: baseUrl,
      connection: CloudConnection(
          baseUrl: baseUrl,
          account: const CloudAccount(
              id: 'me', name: 'Ken', email: 'ken@example.test'),
          cookies: {'better-auth.session_token': 'token'}),
      httpClient: MockClient((request) async {
        requests.add(request.url);
        if (answer != null) return answer(request);
        return http.Response(pageBody(activities), 200);
      }),
    );
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    final sink = RecordingSink();
    final poller = ActivityPoller(
      db: db,
      client: client,
      sink: sink,
      settings: SettingsService(),
      l10n: l10n,
      now: () => now ?? DateTime(2026, 11, 12, 12),
      maxGroups: maxGroups,
    );
    return (poller, sink, requests);
  }

  DateTime at(int hours, [int minutes = 0]) =>
      DateTime(2026, 11, 12, hours, minutes);

  test('notifies about what is newer than the last look, oldest first', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        entry(id: 'a4', type: 'EXPENSE_CREATED', at: at(11), title: 'Dinner'),
        entry(id: 'a3', type: 'EXPENSE_CREATED', at: at(10, 30), title: 'Coffee'),
        entry(id: 'a2', type: 'EXPENSE_CREATED', at: at(10), title: 'Older'),
        entry(id: 'a1', type: 'EXPENSE_CREATED', at: at(9), title: 'Oldest'),
      ],
      markAt: at(10),
      markId: 'a2',
    );

    expect(await poller.poll(), 2);
    expect([for (final n in sink.shown) n.body], [
      'Ana added “Coffee”.',
      'Ana added “Dinner”.',
    ]);
    expect(sink.shown.first.title, 'Banff Trip');
    expect(sink.shown.first.category, NotificationCategory.expenses);
    expect(sink.shown.first.groupId, 'g1');
    expect(sink.shown.first.expenseId, 'e-a3');
    // The poll moved on to the newest entry it saw.
    final row = (await db.groupRow('g1'))!;
    expect(row.notificationsCheckedActivityId, 'a4');
    expect(row.notificationsCheckedAt, at(11));
  });

  test('a kind switched off is read past, not left to come back', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        entry(id: 'a2', type: 'EXPENSE_COMMENT_CREATED', at: at(11), title: 'Lunch'),
        entry(id: 'a1', type: 'EXPENSE_CREATED', at: at(10, 30), title: 'Coffee'),
      ],
      markAt: at(10),
      prefs: const {
        'notifications_enabled': true,
        'notification_category.comments': false,
      },
    );

    expect(await poller.poll(), 1);
    expect(sink.shown.single.category, NotificationCategory.expenses);
    // The comment still moved the mark: it is never notified about later.
    expect((await db.groupRow('g1'))!.notificationsCheckedActivityId, 'a2');
  });

  test('events older than the window move the mark without ringing', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        entry(id: 'a1', type: 'EXPENSE_CREATED', at: DateTime(2026, 11, 11, 10), title: 'Old'),
      ],
      markAt: DateTime(2026, 11, 10),
    );

    expect(await poller.poll(), 0);
    expect(sink.shown, isEmpty);
    expect((await db.groupRow('g1'))!.notificationsCheckedActivityId, 'a1');
  });

  test('each kind goes on its own channel, and only real news does', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        entry(id: 'a5', type: 'INVITATION_ACCEPTED', at: at(12), actor: 'Bea', title: null),
        entry(id: 'a4', type: 'GROUP_UPDATED', at: at(11, 30), title: null),
        entry(id: 'a3', type: 'EXPENSE_PAID', at: at(11), title: 'Taxi'),
        entry(id: 'a2', type: 'INVITATION_CREATED', at: at(10, 30), title: null),
        entry(id: 'a1', type: 'EXPENSE_UPDATED', at: at(10), title: 'Dinner'),
      ],
      markAt: at(9),
    );

    expect(await poller.poll(), 3);
    expect([for (final n in sink.shown) n.category], [
      NotificationCategory.expenses,
      NotificationCategory.settlements,
      NotificationCategory.members,
    ]);
    expect(sink.shown.last.body, 'Bea joined the group.');
    expect(sink.shown[1].body, 'Ana recorded a payment for “Taxi”.');
  });

  test('one poll notifies about the newest few, and no more', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        for (var i = 7; i >= 1; i--)
          entry(id: 'a$i', type: 'EXPENSE_CREATED', at: at(10, i), title: 'Item $i'),
      ],
      markAt: at(9),
    );

    expect(await poller.poll(), 5);
    expect([for (final n in sink.shown) n.body], [
      'Ana added “Item 3”.',
      'Ana added “Item 4”.',
      'Ana added “Item 5”.',
      'Ana added “Item 6”.',
      'Ana added “Item 7”.',
    ]);
  });

  test('switched off, it asks the server nothing at all', () async {
    final db = await cachedGroup();
    final (poller, sink, requests) = await pollerFor(
      db,
      [entry(id: 'a1', type: 'EXPENSE_CREATED', at: at(11))],
      prefs: const {},
    );

    expect(await poller.poll(), 0);
    expect(sink.shown, isEmpty);
    expect(requests, isEmpty);
  });

  test('a muted group is not asked about at all', () async {
    final db = await cachedGroup();
    await db.cacheGroup(const Group(
        id: 'g2', name: 'Ski Trip', currency: '\$', participants: []));
    await db.recordGroupOpened('g2', serverUrl: baseUrl, at: DateTime(2026, 11, 2));
    final (poller, sink, requests) = await pollerFor(
      db,
      [entry(id: 'a1', type: 'EXPENSE_CREATED', at: at(11))],
      markAt: at(10),
      prefs: const {
        'notifications_enabled': true,
        'notification_muted_groups': <String>['g1'],
      },
    );

    expect(await poller.poll(), 0);
    expect(sink.shown, isEmpty);
    // The muted group costs no request; the other one is still checked.
    expect(requests, hasLength(1));
    expect(requests.single.query, contains('g2'));
  });

  test('a recurring expense instance is an expense too', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        entry(id: 'a2', type: 'RECURRING_EXPENSE_CREATED', at: at(11), title: 'Rent'),
        entry(
            id: 'a1',
            type: 'RECURRING_EXPENSE_CREATED',
            at: at(10, 30),
            title: 'Internet'),
      ],
      markAt: at(10),
    );

    expect(await poller.poll(), 2);
    expect([for (final n in sink.shown) n.category],
        everyElement(NotificationCategory.expenses));
    // Not "Ana added it": the series did.
    expect(sink.shown.first.body, '“Internet” was added again.');
    expect(sink.shown.last.body, '“Rent” was added again.');
    expect((await db.groupRow('g1'))!.notificationsCheckedActivityId, 'a2');
  });

  test('a recurring instance reads as a recurring expense in the activity list', () {
    expect(ActivityType.fromWire('RECURRING_EXPENSE_CREATED'),
        ActivityType.recurringExpense);
  });

  test('a group never polled before starts from its newest entry, quietly', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        entry(id: 'a2', type: 'EXPENSE_CREATED', at: at(11)),
        entry(id: 'a1', type: 'EXPENSE_CREATED', at: at(10)),
      ],
    );

    expect(await poller.poll(), 0);
    expect(sink.shown, isEmpty);
    // From here on, only what happens next is news.
    final row = (await db.groupRow('g1'))!;
    expect(row.notificationsCheckedActivityId, 'a2');
    expect(row.notificationsCheckedAt, at(11));
  });

  test('an anonymous account is named Someone, not its placeholder address', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        entry(
          id: 'a1',
          type: 'EXPENSE_CREATED',
          at: at(11),
          actor: 'guest-fab5012e@anonymous.placeholder.local',
        ),
      ],
      markAt: at(10),
    );

    await poller.poll();
    expect(sink.shown.single.body, 'Someone added “Lunch”.');
  });

  test('the payload reads back as where to go', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [entry(id: 'a1', type: 'EXPENSE_CREATED', at: at(11))],
      markAt: at(10),
    );

    await poller.poll();
    final target = NotificationTarget.fromPayload(sink.shown.single.payload);
    expect(target, isNotNull);
    expect(target!.groupId, 'g1');
    expect(target.expenseId, 'e-a1');
  });

  test('what you did yourself is not news, a recurring expense of yours is',
      () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        entry(id: 'a3', type: 'RECURRING_EXPENSE_CREATED', at: at(11, 30), actorId: 'me', title: 'Rent'),
        entry(id: 'a2', type: 'EXPENSE_CREATED', at: at(11), actorId: 'me', title: 'Mine'),
        entry(id: 'a1', type: 'EXPENSE_CREATED', at: at(10, 30), title: 'Hers'),
      ],
      markAt: at(10),
    );

    expect(await poller.poll(), 2);
    expect([for (final n in sink.shown) n.body],
        ['Ana added “Hers”.', '“Rent” was added again.']);
    expect((await db.groupRow('g1'))!.notificationsCheckedActivityId, 'a3');
  });

  test('the first thing to happen in a group with an empty log is news', () async {
    final db = await cachedGroup();
    final log = <Map<String, dynamic>>[];
    final (poller, sink, _) = await pollerFor(db, log);
    expect(await poller.poll(), 0);

    log.add(entry(id: 'a1', type: 'EXPENSE_CREATED', at: at(11)));
    expect(await poller.poll(), 1);
    expect(sink.shown.single.body, 'Ana added “Lunch”.');
  });

  test('several at once ring once, under one summary', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        for (var i = 3; i >= 1; i--)
          entry(id: 'a$i', type: 'EXPENSE_CREATED', at: at(10, i), title: 'Item $i'),
      ],
      markAt: at(9),
    );

    expect(await poller.poll(), 3);
    expect([for (final n in sink.shown) n.silent], [false, true, true]);
    expect(sink.summaries.single.groupId, 'g1');
    expect(sink.summaries.single.silent, isTrue);
  });

  test('notifications off in the phone: nothing is asked, and nothing is lost',
      () async {
    final db = await cachedGroup();
    final (poller, sink, requests) = await pollerFor(
      db,
      [entry(id: 'a1', type: 'EXPENSE_CREATED', at: at(11))],
      markAt: at(10),
      markId: 'a0',
    );
    sink.allowed = null;

    expect((await poller.run()).problem, PollProblem.blocked);
    expect(requests, isEmpty);
    expect((await db.groupRow('g1'))!.notificationsCheckedActivityId, 'a0');

    sink.allowed = NotificationCategory.values.toSet();
    expect(await poller.poll(), 1);
  });

  test('one the phone would not show is told next time, and only that one',
      () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        entry(id: 'a2', type: 'EXPENSE_CREATED', at: at(11), title: 'Second'),
        entry(id: 'a1', type: 'EXPENSE_CREATED', at: at(10, 30), title: 'First'),
      ],
      markAt: at(10),
    );
    sink.room = 1;

    final result = await poller.run();
    expect(result.shown, 1);
    expect(result.problem, PollProblem.notShown);

    sink.room = null;
    expect(await poller.poll(), 1);
    expect([for (final n in sink.shown) n.body],
        ['Ana added “First”.', 'Ana added “Second”.']);
  });

  Future<void> manyGroups(AppDatabase db, int count) async {
    for (var i = 1; i < count; i++) {
      final id = 'x${i.toString().padLeft(2, '0')}';
      await db.cacheGroup(
          Group(id: id, name: id, currency: '\$', participants: const []));
      await db.recordGroupOpened(id,
          serverUrl: baseUrl, at: DateTime(2026, 10, 1).add(Duration(hours: i)));
    }
  }

  test('with more groups than one run asks, every one gets its turn', () async {
    final db = await cachedGroup();
    await manyGroups(db, 13);
    final (poller, _, requests) = await pollerFor(db, [], maxGroups: 4);
    Set<String> asked() => {
          for (final url in requests)
            RegExp('"groupId":"([^"]+)"').firstMatch(Uri.decodeFull(url.query))!.group(1)!,
        };

    await poller.run();
    expect(requests, hasLength(4));
    for (var i = 0; i < 5; i++) {
      await poller.run();
    }
    expect(asked(), hasLength(13));

    requests.clear();
    await poller.run(all: true);
    expect(requests, hasLength(13));
  });

  /// A payload-carrying entry, as Cloud sends it for comments, settlements
  /// and the newer kinds.
  Map<String, dynamic> full(
    String id,
    String type,
    DateTime at, {
    String? actor = 'Ana',
    String actorId = 'ana',
    Map<String, dynamic>? data,
    Map<String, dynamic>? expense,
  }) =>
      {
        'id': id,
        'time': at.toUtc().toIso8601String(),
        'type': type,
        'actorId': actorId,
        'actorName': actor,
        'subjectType': 'EXPENSE',
        'subjectId': 'e-$id',
        'expense': expense,
        'data': data,
      };

  test('a comment says who commented, on what, and its text', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        full('c1', 'EXPENSE_COMMENTED', at(11), data: {
          'kind': 'expense_comment',
          'commentId': 'k1',
          'expenseTitle': 'Lunch with the team at the café downtown',
          'authorName': 'Bea',
          'excerpt': 'Thanks for covering me!',
        })
      ],
      markAt: at(10),
    );

    expect(await poller.poll(), 1);
    final n = sink.shown.single;
    expect(n.category, NotificationCategory.comments);
    expect(n.body, 'Ana commented on “Lunch with the team at the café downtown”: Thanks for covering me!');
    expect(n.expenseId, 'e-c1');
  });

  test('a settlement reads as a payment, not a new expense, also edited or deleted', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        full('d1', 'EXPENSE_DELETED', at(11, 30),
            data: {'kind': 'expense', 'title': 'Settlement', 'categoryId': 'settlement'}),
        full('c1', 'EXPENSE_CREATED', at(11),
            data: {'kind': 'expense', 'title': 'Settlement'},
            expense: {'id': 'e-c1', 'categoryId': 'settlement'}),
      ],
      markAt: at(10),
    );

    expect(await poller.poll(), 2);
    // Oldest first: the created payment, then the deleted one at 11:30.
    expect(sink.shown[0].category, NotificationCategory.settlements);
    expect(sink.shown[0].body, 'Ana recorded a payment for “Settlement”.');
    expect(sink.shown[0].expenseId, 'e-c1');
    expect(sink.shown[0].category, isNot(NotificationCategory.expenses));
    expect(sink.shown[1].category, NotificationCategory.settlements);
    expect(sink.shown[1].body, 'Ana deleted the payment “Settlement”.');
    expect(sink.shown[1].expenseId, isNull, reason: 'a deleted expense cannot be opened');
  });

  test('an older entry with only a summary is still named', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        full('u1', 'EXPENSE_UPDATED', at(11),
            data: {'kind': 'expense', 'summary': 'Lunch'},
            expense: {'id': 'e-u1', 'categoryId': 'dining'}),
      ],
      markAt: at(10),
    );

    expect(await poller.poll(), 1);
    expect(sink.shown.single.body, contains('Lunch'));
  });

  test('an edited settlement reads as a payment too', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        full('u1', 'EXPENSE_UPDATED', at(11),
            data: {'kind': 'expense', 'title': 'Settlement'},
            expense: {'id': 'e-u1', 'categoryId': 'settlement'}),
      ],
      markAt: at(10),
    );

    expect(await poller.poll(), 1);
    expect(sink.shown.single.category, NotificationCategory.settlements);
    expect(sink.shown.single.body, 'Ana changed the payment “Settlement”.');
  });

  test('the newer kinds go where the web would notify them, and the rest stay quiet', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        full('a9', 'EXPENSE_CATEGORIES_BULK_UPDATED', at(11, 50),
            data: {'kind': 'expense_categories_bulk_updated', 'count': 4}),
        full('a8', 'RECURRING_EXPENSE_STOPPED', at(11, 45),
            data: {'kind': 'recurring_expense_stopped', 'title': 'Rent'}),
        full('a7', 'EXPENSES_IMPORTED', at(11, 40),
            data: {'kind': 'import_summary', 'count': 25, 'sourceProvider': 'splitwise'}),
        full('a6', 'MEMBER_ROLE_CHANGED', at(11, 35),
            data: {'kind': 'member', 'targetDisplayName': 'Bea', 'previousRole': 'MEMBER', 'nextRole': 'ADMIN'}),
        full('a5', 'MEMBER_LEFT', at(11, 30), data: {'kind': 'member'}),
        full('a4', 'PARTICIPANT_REMOVED', at(11, 25), data: {'kind': 'group', 'summary': 'Zoe'}),
        full('a3', 'GROUP_ARCHIVED', at(11, 20), data: {'kind': 'group'}),
        full('a2', 'EXPENSE_UPDATED', at(11, 10),
            data: {'kind': 'expense', 'title': 'Dinner', 'changes': [{'field': 'amount', 'before': '12.00', 'after': '15.00'}]}),
        full('a1', 'SOME_FUTURE_TYPE', at(11), data: {'kind': 'mystery'}),
      ],
      markAt: at(10),
    );

    expect(await poller.poll(), 4);
    expect([for (final n in sink.shown) n.category], [
      NotificationCategory.expenses,
      NotificationCategory.expenses,
      NotificationCategory.expenses,
      NotificationCategory.expenses,
    ]);
    expect([for (final n in sink.shown) n.body], [
      'Ana changed “Dinner”.',
      'Ana imported 25 expenses.',
      'Ana stopped the recurring expense “Rent”.',
      'Ana updated the categories of the group’s expenses.',
    ]);
    // Everything, quiet or not, moved the mark.
    expect((await db.groupRow('g1'))!.notificationsCheckedActivityId, 'a9');
  });

  test('your own comment, payment or import is not news either', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        full('c1', 'EXPENSE_COMMENTED', at(11, 30), actorId: 'me',
            data: {'kind': 'expense_comment', 'expenseTitle': 'Lunch', 'authorName': 'Ken', 'excerpt': 'Mine'}),
        full('p1', 'EXPENSE_CREATED', at(11), actorId: 'me',
            data: {'kind': 'expense', 'title': 'Settlement'}, expense: {'id': 'e-p1', 'categoryId': 'settlement'}),
        full('i1', 'EXPENSES_IMPORTED', at(10, 30), actorId: 'me',
            data: {'kind': 'import_summary', 'count': 3}),
      ],
      markAt: at(10),
    );

    expect(await poller.poll(), 0);
    expect(sink.shown, isEmpty);
  });

  test('notification texts follow the language setting', () async {
    final db = await cachedGroup();
    final (poller, sink, _) = await pollerFor(
      db,
      [
        full('c1', 'EXPENSE_COMMENTED', at(11),
            data: {'kind': 'expense_comment', 'expenseTitle': 'Lunch', 'authorName': 'Bea', 'excerpt': 'Merci'}),
      ],
      markAt: at(10),
    );
    final fr = await AppLocalizations.delegate.load(const Locale('fr'));
    final frenchPoller = ActivityPoller(
      db: db,
      client: poller.client,
      sink: sink,
      settings: SettingsService(),
      l10n: fr,
      now: () => DateTime(2026, 11, 12, 12),
    );

    expect(await frenchPoller.poll(), 1);
    expect(sink.shown.single.category, NotificationCategory.comments);
    expect(sink.shown.single.body, 'Ana a commenté «\u00a0Lunch\u00a0» : Merci');
  });

  test('a session that is over stops the run, and says so', () async {
    final db = await cachedGroup();
    await manyGroups(db, 3);
    final (poller, _, requests) = await pollerFor(db, [],
        answer: (_) async => http.Response('{"error":{"message":"UNAUTHORIZED"}}', 401));
    final result = await poller.run();
    expect(result.problem, PollProblem.signedOut);
    expect(requests, hasLength(1));
  });

  test('no connection stops the run; a server error only skips its group',
      () async {
    final db = await cachedGroup();
    await manyGroups(db, 3);
    final (offline, _, tried) = await pollerFor(db, [],
        answer: (_) async => throw http.ClientException('offline'));
    expect((await offline.run()).problem, PollProblem.offline);
    expect(tried, hasLength(1));

    expectUnexpectedError<SpliitApiException>('Polling group g1');
    final (poller, _, requests) = await pollerFor(db, [],
        answer: (request) async => request.url.query.contains('g1')
            ? http.Response('boom', 500)
            : http.Response(pageBody(const []), 200));
    final result = await poller.run();
    expect(result.problem, PollProblem.server);
    expect(result.groups, 2);
    expect(requests, hasLength(3));
  });
}
