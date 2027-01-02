import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/activity.dart';
import 'package:godutch/services/activity_summary.dart';

void main() {
  late AppLocalizations en;
  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });

  Activity activity(
    String wire, {
    Map<String, dynamic>? payload,
    String? data,
    String? actorName = 'Ana',
    String? participantId = 'ana',
    String? expenseId = 'e1',
    bool expenseExists = true,
    String? expenseCategoryId,
  }) =>
      Activity(
        id: 'a1',
        time: DateTime.utc(2026, 11, 3),
        activityType: ActivityType.fromWire(wire),
        wireType: wire,
        participantId: participantId,
        actorName: actorName,
        expenseId: expenseId,
        data: data,
        payload: payload,
        expenseCategoryId: expenseCategoryId,
        expenseExists: expenseExists,
      );

  String resolve(String? id) => id == 'gone' ? 'Zoe' : (id == null ? 'Someone' : 'Ken');

  ActivitySummary describe(Activity a) => describeActivity(a, en, resolve);

  group('every server type has its own sentence', () {
    test('expense and payment kinds', () {
      final created = describe(activity('EXPENSE_CREATED', payload: {'kind': 'expense', 'title': 'Lunch'}));
      expect(created.sentence, 'Ana added “Lunch”.');
      expect(created.isPayment, isFalse);

      final payment = describe(activity('EXPENSE_CREATED',
          payload: {'kind': 'expense', 'title': 'Settlement'}, expenseCategoryId: 'settlement'));
      expect(payment.sentence, 'Ana recorded a payment for “Settlement”.');
      expect(payment.isPayment, isTrue);

      expect(describe(activity('EXPENSE_UPDATED', payload: {'kind': 'expense', 'title': 'Lunch'})).sentence,
          'Ana updated “Lunch”.');
      expect(describe(activity('EXPENSE_UPDATED',
          payload: {'kind': 'expense', 'title': 'Settlement'}, expenseCategoryId: 'settlement')).sentence,
          'Ana changed the payment “Settlement”.');
      expect(describe(activity('EXPENSE_DELETED', payload: {'kind': 'expense', 'title': 'Lunch'})).sentence,
          'Ana deleted “Lunch”.');
      expect(describe(activity('RECURRING_EXPENSE_CREATED', payload: {'kind': 'expense', 'title': 'Rent'})).sentence,
          'Ana created recurring expense “Rent”.');
      expect(describe(activity('RECURRING_EXPENSE_STOPPED', payload: {'kind': 'recurring_expense_stopped', 'title': 'Rent'})).sentence,
          'Ana stopped the recurring expense “Rent”.');
    });

    test('a deleted payment is recognised from the payload category', () {
      final deleted = describe(activity('EXPENSE_DELETED',
          payload: {'kind': 'expense', 'title': 'Settlement', 'categoryId': 'settlement'},
          expenseExists: false));
      expect(deleted.isPayment, isTrue);
      expect(deleted.sentence, 'Ana deleted the payment “Settlement”.');
    });

    test('comments', () {
      final comment = describe(activity('EXPENSE_COMMENTED',
          payload: {'kind': 'expense_comment', 'expenseTitle': 'Lunch', 'authorName': 'Bea', 'excerpt': 'Thanks!'},
          actorName: null));
      expect(comment.sentence, 'Bea commented on “Lunch”: “Thanks!”');
      final noExcerpt = describe(activity('EXPENSE_COMMENTED',
          payload: {'kind': 'expense_comment', 'expenseTitle': 'Lunch', 'authorName': 'Bea', 'excerpt': '  '},
          actorName: null));
      expect(noExcerpt.sentence, 'Bea commented on “Lunch”.');
      // The server's actor name wins over the payload's author name, as the
      // web app's `actorName ?? data.authorName` does.
      final actorWins = describe(activity('EXPENSE_COMMENTED',
          payload: {'kind': 'expense_comment', 'expenseTitle': 'Lunch', 'authorName': 'Bea', 'excerpt': 'Hi'}));
      expect(actorWins.sentence, 'Ana commented on “Lunch”: “Hi”');
    });

    test('group, invitation and member kinds', () {
      expect(describe(activity('GROUP_UPDATED', payload: {'kind': 'group'})).sentence, 'Ana changed the group settings.');
      expect(describe(activity('GROUP_ARCHIVED', payload: {'kind': 'group'})).sentence, 'Ana archived the group.');
      expect(describe(activity('GROUP_UNARCHIVED', payload: {'kind': 'group'})).sentence, 'Ana unarchived the group.');
      expect(describe(activity('INVITATION_CREATED', payload: {'kind': 'invitation', 'displayLabel': 'bea@x.test'})).sentence,
          'Ana invited bea@x.test.');
      expect(describe(activity('INVITATION_UPDATED', payload: {'kind': 'invitation', 'displayLabel': 'bea@x.test'})).sentence,
          'Ana updated the invitation to bea@x.test.');
      expect(describe(activity('INVITATION_REVOKED', payload: {'kind': 'invitation', 'displayLabel': 'bea@x.test'})).sentence,
          'Ana revoked the invitation to bea@x.test.');
      expect(describe(activity('INVITATION_ACCEPTED', payload: {'kind': 'invitation', 'displayLabel': 'Bea'})).sentence,
          'Bea accepted the invitation.');
      expect(describe(activity('INVITATION_DECLINED', payload: {'kind': 'invitation', 'displayLabel': 'Bea'})).sentence,
          'Bea declined the invitation.');
      expect(describe(activity('MEMBER_LEFT', payload: {'kind': 'member'})).sentence, 'Ana left the group.');
      expect(describe(activity('MEMBER_REMOVED', payload: {'kind': 'member', 'targetDisplayName': 'Bea'})).sentence,
          'Ana removed Bea from the group.');
      expect(describe(activity('MEMBER_ROLE_CHANGED',
          payload: {'kind': 'member', 'targetDisplayName': 'Bea', 'previousRole': 'MEMBER', 'nextRole': 'ADMIN'})).sentence,
          'Ana changed Bea’s role from a member to an admin.');
      expect(describe(activity('PARTICIPANT_ADDED', payload: {'kind': 'group', 'summary': 'Zoe'})).sentence,
          'Ana added Zoe to the group.');
      expect(describe(activity('PARTICIPANT_REMOVED', payload: {'kind': 'group', 'summary': 'Participant Zoe was removed'})).sentence,
          'Ana removed Zoe from the group.');
    });

    test('imports and bulk category updates say how many', () {
      expect(describe(activity('EXPENSES_IMPORTED', payload: {'kind': 'import_summary', 'count': 1})).sentence,
          'Ana imported 1 expense.');
      expect(describe(activity('EXPENSES_IMPORTED', payload: {'kind': 'import_summary', 'count': 25})).sentence,
          'Ana imported 25 expenses.');
      expect(describe(activity('EXPENSE_CATEGORIES_BULK_UPDATED',
          payload: {'kind': 'expense_categories_bulk_updated', 'count': 12})).sentence,
          'Ana updated the categories of 12 expenses.');
    });

    test('a payload without a title never shows its JSON as the expense name', () {
      // The client keeps the payload's JSON in `data` when the payload has no
      // human summary; that JSON must not reach a sentence.
      final s = describe(activity('EXPENSE_CREATED',
          payload: {'kind': 'expense', 'amount': 1200}, data: '{"kind":"expense","amount":1200}'));
      expect(s.sentence, 'Ana added “an expense”.');
      expect(s.sentence, isNot(contains('{')));
      // With no payload at all (an older server) the free text is the title.
      final legacy = describe(activity('EXPENSE_CREATED', data: 'Taxi'));
      expect(legacy.sentence, 'Ana added “Taxi”.');
    });

    test('an unknown type gets a neutral sentence, never "settings"', () {
      final s = describe(activity('SOMETHING_NEW_IN_THE_FUTURE'));
      expect(s.sentence, 'Something changed in the group.');
      expect(s.sentence, isNot(contains('settings')));
      expect(ActivityType.fromWire('SOMETHING_NEW_IN_THE_FUTURE'), ActivityType.other);
    });

    test('older names still map to the same kinds', () {
      expect(ActivityType.fromWire('CREATE_EXPENSE'), ActivityType.createExpense);
      expect(ActivityType.fromWire('UPDATE_GROUP'), ActivityType.updateGroup);
      expect(ActivityType.fromWire('EXPENSE_COMMENT_CREATED'), ActivityType.comment);
      expect(ActivityType.fromWire('DELETE_EXPENSE'), ActivityType.deleteExpense);
    });
  });

  group('changes', () {
    test('an edited expense lists what changed, at most three, then "and N more"', () {
      final s = describe(activity('EXPENSE_UPDATED', payload: {
        'kind': 'expense',
        'title': 'Lunch',
        'changes': [
          {'field': 'amount', 'before': '12.00', 'after': '15.00'},
          {'field': 'title', 'before': 'Dinner', 'after': 'Lunch'},
          {'field': 'notes', 'before': null, 'after': 'With Bea'},
          {'field': 'payers', 'before': 'Ana', 'after': 'Ana, Bea'},
          {'field': 'settlement', 'before': 'No', 'after': 'Yes'},
        ],
      }));
      expect(s.changes.map((c) => c.field), ['Amount', 'Title', 'Notes']);
      expect(s.changes.first.before, '12.00');
      expect(s.changes.first.after, '15.00');
      expect(s.changes[2].before, isNull);
      expect(s.moreChanges, 2);
      expect(moreChangesText(s, en), 'and 2 more');
    });

    test('group updates list their changes too', () {
      final s = describe(activity('GROUP_UPDATED', payload: {
        'kind': 'group',
        'changes': [
          {'field': 'name', 'before': 'Trip', 'after': 'Banff Trip'},
          {'field': 'unknownField', 'before': 'a', 'after': 'b'},
        ],
      }));
      expect(s.changes.map((c) => c.field), ['Name', 'unknownField']);
      expect(moreChangesText(s, en), isNull);
    });

    test('fewer than three changes shows no "and more"', () {
      final s = describe(activity('EXPENSE_UPDATED', payload: {
        'kind': 'expense',
        'changes': [
          {'field': 'amount', 'before': '1.00', 'after': '2.00'},
        ],
      }));
      expect(s.changes, hasLength(1));
      expect(s.moreChanges, 0);
      expect(moreChangesText(s, en), isNull);
    });
  });

  group('unexpected payloads degrade to the plain sentence', () {
    // For every server type: null payload, wrong-typed payload, wrong-typed
    // fields inside the payload, and missing fields. None may throw, and none
    // may show raw JSON.
    const types = [
      'EXPENSE_CREATED',
      'RECURRING_EXPENSE_CREATED',
      'EXPENSE_UPDATED',
      'EXPENSE_DELETED',
      'EXPENSE_COMMENTED',
      'RECURRING_EXPENSE_STOPPED',
      'EXPENSES_IMPORTED',
      'EXPENSE_CATEGORIES_BULK_UPDATED',
      'GROUP_UPDATED',
      'GROUP_ARCHIVED',
      'GROUP_UNARCHIVED',
      'INVITATION_CREATED',
      'INVITATION_UPDATED',
      'INVITATION_REVOKED',
      'INVITATION_ACCEPTED',
      'INVITATION_DECLINED',
      'MEMBER_LEFT',
      'MEMBER_REMOVED',
      'MEMBER_ROLE_CHANGED',
      'PARTICIPANT_ADDED',
      'PARTICIPANT_REMOVED',
      'FUTURE_TYPE',
    ];
    final payloads = <Map<String, dynamic>?>[
      null,
      {'kind': 42, 'title': ['x'], 'changes': 'nope', 'count': 'many', 'displayLabel': 7, 'targetDisplayName': {}, 'summary': 3},
      {'kind': 'expense', 'changes': [1, 'x', {'field': null}, {'field': 'amount', 'before': {'a': 1}, 'after': [2]}]},
      {'kind': 'expense_comment', 'expenseTitle': 12, 'excerpt': false, 'authorName': []},
      {'kind': 'member', 'previousRole': 9, 'nextRole': {}, 'targetDisplayName': null},
      {'kind': 'import_summary', 'count': -3},
      {'kind': 'group', 'changes': [{'field': 'name', 'before': 5, 'after': 6}]},
    ];
    for (final type in types) {
      test(type, () {
        for (final payload in payloads) {
          final a = activity(type, payload: payload);
          final s = describe(a);
          expect(s.sentence, isNotEmpty, reason: '$type $payload');
          expect(s.sentence, isNot(contains('{')), reason: '$type $payload');
          expect(s.sentence, isNot(contains('}')), reason: '$type $payload');
          expect(s.sentence, isNot(contains('[')), reason: '$type $payload');
          for (final c in s.changes) {
            expect(c.field, isNotEmpty);
            expect(c.before == null || c.before is String, isTrue);
            expect(c.after == null || c.after is String, isTrue);
          }
        }
      });
    }
  });
}
