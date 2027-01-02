import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:godutch/api/cloud_connection.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/services/balance_calculator.dart';
import 'package:godutch/services/device_time_zone.dart';

/// A client answering every call with [data], and what it last sent.
(SpliitClient, Map<String, dynamic> Function()) _client(Object? data) {
  var sent = <String, dynamic>{};
  final connection = CloudConnection(
    baseUrl: 'https://api.example.test',
    cookies: const {'__Secure-better-auth.session_token': 'test-token'},
  );
  final client = SpliitClient(
    baseUrl: connection.baseUrl,
    connection: connection,
    httpClient: MockClient((request) async {
      final body = request.method == 'GET'
          ? request.url.queryParameters['input']!
          : request.body;
      sent = ((jsonDecode(body) as Map)['0'] as Map)['json']
          as Map<String, dynamic>;
      return http.Response(
          jsonEncode([
            {
              'result': {
                'data': {'json': data}
              }
            }
          ]),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }),
  );
  return (client, () => sent);
}

Future<Map<String, dynamic>> _sentBy({
  RecurrenceConfig? recurrence,
  DateTime? instant,
  String? timeZone,
  ConversionSource? source,
  SeriesScope? scope,
  List<ExpenseDocument>? documents,
}) async {
  final (client, sent) = _client({'expenseId': 'e1'});
  await client.updateExpense(
    groupId: 'g1',
    expenseId: 'e1',
    title: 'Dinner',
    amountCents: 11000,
    paidBy: 'p1',
    paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
    originalAmountCents: 10000,
    originalCurrency: 'EUR',
    conversionRate: 1.1,
    date: DateTime(2026, 11, 3),
    instant: instant,
    timeZone: timeZone,
    conversionSource: source,
    recurrence: recurrence,
    scope: scope,
    documents: documents ?? const [],
    expectedVersion: 3,
  );
  return sent();
}

Map<String, dynamic> _expenseJson([Map<String, dynamic> extra = const {}]) => {
      'id': 'e1',
      'title': 'Dinner',
      'amount': 1000,
      'expenseDate': '2026-11-03T18:45:00.000Z',
      'expenseTimeZone': 'Europe/Paris',
      'splitMode': 'EVENLY',
      'paidByList': [
        {
          'ledgerParticipantId': 'p1',
          'shares': 1000,
          'ledgerParticipant': {'id': 'p1', 'name': 'Ana', 'removed': false},
        },
      ],
      'paidFor': [
        for (final (id, name, removed) in [
          ('p1', 'Ana', false),
          ('p9', 'Zoe', true)
        ])
          {
            'ledgerParticipantId': id,
            'shares': 100,
            'ledgerParticipant': {'id': id, 'name': name, 'removed': removed},
          },
      ],
      ...extra,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    DeviceTimeZone.dateInZone(DateTime.utc(2026, 1, 1), 'UTC');
  });

  test('an update sends the moment and zone it is given', () async {
    final sent = await _sentBy(
        instant: DateTime.utc(2026, 11, 3, 18, 45), timeZone: 'Europe/Paris');
    final expense = sent['expense'] as Map<String, dynamic>;
    expect(expense['expenseDate'], '2026-11-03T18:45:00.000Z');
    expect(expense['expenseTimeZone'], 'Europe/Paris');
    expect(sent.containsKey('scope'), isFalse);
  });

  test('a conversion keeps its kind', () async {
    Future<Object?> conversion(ConversionSource? source) async =>
        ((await _sentBy(source: source))['expense'] as Map)['conversion'];
    expect(await conversion(ConversionSource.exchange),
        {'type': 'exchange', 'currency': 'EUR'});
    expect(await conversion(ConversionSource.exact),
        {'type': 'exact', 'currency': 'EUR', 'amount': 11000});
    final custom = {'type': 'custom', 'currency': 'EUR', 'rate': 1.1};
    expect(await conversion(ConversionSource.custom), custom);
    expect(await conversion(null), custom);
  });

  test('a yearly schedule is sent whole, never as the old rule', () async {
    final sent = await _sentBy(
        scope: SeriesScope.thisAndFuture,
        recurrence: const RecurrenceConfig(
            frequency: RecurrenceRule.yearly,
            interval: 2,
            end: RecurrenceEnd.count,
            count: 5));
    expect(sent['scope'], 'THIS_AND_FUTURE');
    final expense = sent['expense'] as Map<String, dynamic>;
    expect(expense['recurrenceRule'], 'NONE');
    expect(expense['recurrence'], {
      'frequency': 'YEARLY',
      'interval': 2,
      'end': {'type': 'COUNT', 'count': 5},
    });
  });

  test('a document without a size is read, and sent back without one',
      () async {
    final document = ExpenseDocument.fromJson(const {
      'id': 'd1',
      'url': 'https://files.example.test/a.pdf',
      'width': null,
      'height': null,
      'fileName': 'a.pdf',
      'contentType': 'application/pdf',
    });
    expect(document.isImage, isFalse);
    final sent = await _sentBy(documents: [document]);
    expect((sent['expense'] as Map)['documents'], [
      {
        'id': 'd1',
        'url': 'https://files.example.test/a.pdf',
        'width': null,
        'height': null,
        'fileName': 'a.pdf',
        'contentType': 'application/pdf',
      }
    ]);
  });

  test('a listed expense names who has left, and keeps its moment', () async {
    final (client, _) = _client({
      'expenses': [
        _expenseJson({
          'recurringSeriesId': 's1',
          'recurringSeriesStatus': 'CANCELLED',
          'conversionSource': 'EXACT',
        })
      ],
      'hasMore': false,
      'nextCursor': 1,
    });
    final expense = (await client.fetchExpenses('g1')).single;
    expect(expense.formerParticipants.map((p) => (p.id, p.name)),
        [('p9', 'Zoe')]);
    expect(expense.instant, DateTime.utc(2026, 11, 3, 18, 45));
    expect(expense.timeZone, 'Europe/Paris');
    expect(expense.conversionSource, ConversionSource.exact);
    expect(expense.recurringSeriesId, 's1');
    expect(expense.isRecurringActive, isFalse);
  });

  test('deleting a series expense says how far and whether it stops',
      () async {
    final (client, sent) = _client(null);
    await client.deleteExpense(groupId: 'g1', expenseId: 'e1');
    expect(sent(), {'groupId': 'g1', 'expenseId': 'e1'});
    await client.deleteExpense(
        groupId: 'g1',
        expenseId: 'e1',
        scope: SeriesScope.thisAndFuture,
        stopRecurrence: true);
    expect(sent(), {
      'groupId': 'g1',
      'expenseId': 'e1',
      'scope': 'THIS_AND_FUTURE',
      'stopRecurrence': true,
    });
  });

  test('balances are each total by participant', () async {
    final (client, _) = _client({
      'balances': {
        'p1': {'paid': 300, 'paidFor': 100, 'total': 200},
        'p2': {'paid': 0, 'paidFor': 200, 'total': -200},
      },
    });
    expect(await client.fetchBalances('g1'), {'p1': 200, 'p2': -200});
  });

  test('a converted expense keeps payers and amount shares in the entered currency', () async {
    // The form works in the group's currency (EUR 100 at 1.1 is 110.00); Cloud
    // stores the payers' and BY_AMOUNT split's shares in the expense's own
    // currency (EUR 100). What is sent and what comes back must both say so.
    final (sender, sent) = _client({'expenseId': 'e1'});
    await sender.createExpense(
      groupId: 'g1',
      title: 'Hotel',
      amountCents: 11000,
      originalAmountCents: 10000,
      originalCurrency: 'EUR',
      conversionRate: 1.1,
      paidBy: 'p1',
      payers: const [
        ExpenseShare(participantId: 'p1', shares: 6600),
        ExpenseShare(participantId: 'p2', shares: 4400),
      ],
      paidFor: const [
        ExpenseShare(participantId: 'p1', shares: 5500),
        ExpenseShare(participantId: 'p2', shares: 5500),
      ],
      splitMode: SplitMode.byAmount,
      date: DateTime(2026, 11, 3),
    );
    final out = sent()['expense'] as Map<String, dynamic>;
    expect(out['amount'], 10000, reason: 'the entered amount, not the group one');
    expect(out['paidByList'], [
      {'participant': 'p1', 'shares': 6000},
      {'participant': 'p2', 'shares': 4000},
    ]);
    expect(out['paidFor'], [
      {'participant': 'p1', 'shares': 5000},
      {'participant': 'p2', 'shares': 5000},
    ]);

    // Read back: the same shares are kept and the balance is converted by the
    // ratio of the stored amounts, not by the group-currency shares.
    final (reader, _) = _client({
      'expense': {
        'id': 'e1',
        'title': 'Hotel',
        'amount': 11000,
        'originalAmount': 10000,
        'originalCurrency': 'EUR',
        'conversionRate': 1.1,
        'expenseDate': '2026-11-03T12:00:00.000Z',
        'splitMode': 'BY_AMOUNT',
        'paidBySplitMode': 'BY_AMOUNT',
        'paidByList': [
          {
            'ledgerParticipantId': 'p1',
            'shares': 6000,
            'ledgerParticipant': {'id': 'p1', 'name': 'Ana', 'removed': false},
          },
          {
            'ledgerParticipantId': 'p2',
            'shares': 4000,
            'ledgerParticipant': {'id': 'p2', 'name': 'Bea', 'removed': false},
          },
        ],
        'paidFor': [
          {
            'ledgerParticipantId': 'p1',
            'shares': 5000,
            'ledgerParticipant': {'id': 'p1', 'name': 'Ana', 'removed': false},
          },
          {
            'ledgerParticipantId': 'p2',
            'shares': 5000,
            'ledgerParticipant': {'id': 'p2', 'name': 'Bea', 'removed': false},
          },
        ],
      },
    });
    final expense = await reader.fetchExpense(groupId: 'g1', expenseId: 'e1');
    expect(expense.amountCents, 11000);
    expect(expense.originalAmountCents, 10000);
    expect(expense.paidByList.map((p) => (p.participantId, p.shares)),
        [('p1', 6000), ('p2', 4000)]);
    expect(expense.paidFor.map((p) => (p.participantId, p.shares)),
        [('p1', 5000), ('p2', 5000)]);
    // p1 paid 60% of EUR 100 = EUR 60 = 66.00, owes 55.00 → +11.00.
    expect(balanceTotals([expense]), {'p1': 1100, 'p2': -1100});
  });

  test('a friend ledger is called by its display name', () async {
    final (client, _) = _client({
      'group': {
        'id': 'f1',
        'name': 'kx82jd',
        'currency': '€',
        'groupType': 'FRIEND',
        'scheduledDeletionAt': '2026-11-10T08:00:00.000Z',
        'participants': [],
      },
      'displayName': 'Zoe',
    });
    final group = (await client.fetchGroup('f1'));
    expect(group.name, 'Zoe');
    expect(group.scheduledDeletionAt, DateTime.utc(2026, 11, 10, 8));
  });
}
