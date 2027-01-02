import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';

const _group = Group(
    id: 'g1',
    name: 'Banff Trip',
    currency: '\$',
    participants: [Participant(id: 'p1', name: 'Ana')]);

Expense _expense(String id, {DateTime? instant, DateTime? createdAt}) =>
    Expense(
      id: id,
      groupId: 'g1',
      title: id,
      amountCents: 1000,
      paidBy: 'p1',
      paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
      date: DateTime(2026, 11, 3),
      instant: instant,
      createdAt: createdAt,
    );

Future<List<Expense>> _expenses(AppDatabase db) async => [
      for (final row in await db.expensesForGroup('g1'))
        db.rowToExpense(row),
    ];

// Schema 26 keeps what an edit must send back, who has left, and a group's
// pending deletion.
void main() {
  test('a schema 25 database gains the columns, empty', () async {
    final dir = await Directory.systemTemp.createTemp('web_parity');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/db.sqlite');

    final current = AppDatabase(NativeDatabase(file));
    await current.cacheGroup(_group);
    await current.replaceServerExpenses('g1', [_expense('e1')]);
    const added = {
      'expenses': [
        'recurring_series_status',
        'recurrence_json',
        'paid_at',
        'time_zone',
        'conversion_source',
        'former_participants_json',
      ],
      'expense_documents': ['file_name', 'content_type'],
      'groups': [
        'scheduled_deletion_at',
        'default_entry_currency_code',
        'balance_adjustments_json',
      ],
    };
    for (final MapEntry(key: table, value: columns) in added.entries) {
      for (final column in columns) {
        await current
            .customStatement('ALTER TABLE "$table" DROP COLUMN $column');
      }
    }
    await current.customStatement('PRAGMA user_version = 25');
    await current.close();

    final migrated = AppDatabase(NativeDatabase(file));
    addTearDown(migrated.close);
    final group = (await migrated.cachedGroup('g1'))!;
    expect(group.scheduledDeletionAt, isNull);
    expect(group.balanceAdjustments, isEmpty);
    final expense = (await _expenses(migrated)).single;
    expect(expense.title, 'e1');
    expect(expense.instant, isNull);
    expect(expense.recurrence, isNull);
    expect(expense.formerParticipants, isEmpty);
  });

  group('round trips', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('an expense keeps its moment, schedule, rate source and who left',
        () async {
      await db.cacheGroup(_group);
      final instant = DateTime.utc(2026, 11, 3, 18, 45);
      await db.replaceServerExpenses('g1', [
        _expense('e1', instant: instant).copyWith(
          timeZone: 'Europe/Paris',
          conversionSource: ConversionSource.exact,
          recurringSeriesId: 's1',
          recurringSeriesStatus: 'ACTIVE',
          recurrence: RecurrenceConfig(
              frequency: RecurrenceRule.yearly,
              interval: 2,
              end: RecurrenceEnd.date,
              endDate: DateTime(2030, 1, 31)),
          formerParticipants: const [Participant(id: 'p9', name: 'Zoe')],
        ),
      ]);
      final read = (await _expenses(db)).single;
      expect(read.instant, instant);
      expect(read.instant!.isUtc, isTrue);
      expect(read.timeZone, 'Europe/Paris');
      expect(read.conversionSource, ConversionSource.exact);
      expect(read.isRecurringActive, isTrue);
      expect(read.recurrence!.toJson(), {
        'frequency': 'YEARLY',
        'interval': 2,
        'end': {'type': 'DATE', 'endDate': '2030-01-31T00:00:00.000Z'},
      });
      expect(read.formerParticipants.single.name, 'Zoe');
    });

    test('a day is ordered by the moment paid, then by creation', () async {
      await db.cacheGroup(_group);
      final noon = DateTime.utc(2026, 11, 3, 12);
      await db.replaceServerExpenses('g1', [
        _expense('noon-older',
            instant: noon, createdAt: DateTime(2026, 11, 3, 9)),
        _expense('evening',
            instant: DateTime.utc(2026, 11, 3, 19),
            createdAt: DateTime(2026, 11, 3, 8)),
        _expense('noon-newer',
            instant: noon, createdAt: DateTime(2026, 11, 3, 10)),
      ]);
      expect((await _expenses(db)).map((e) => e.id),
          ['evening', 'noon-newer', 'noon-older']);
    });

    test('a group keeps its deletion date and balance adjustments', () async {
      final when = DateTime.utc(2026, 11, 10, 8);
      await db.cacheGroup(Group(
          id: 'g1',
          name: 'Trip',
          currency: '€',
          participants: const [],
          role: 'ADMIN',
          scheduledDeletionAt: when));
      await db.setBalanceAdjustments('g1', {'p2': -500, 'p1': 500, 'p3': 0});
      final read = (await db.cachedGroup('g1'))!;
      expect(read.scheduledDeletionAt!.isAtSameMomentAs(when), isTrue);
      expect(read.isReadOnly, isTrue);
      expect(read.canManage, isFalse);
      expect(read.balanceAdjustments, {'p1': 500, 'p2': -500});
      // Caching the group again leaves them.
      await db.cacheGroup(read);
      expect((await db.cachedGroup('g1'))!.balanceAdjustments,
          {'p1': 500, 'p2': -500});
    });
  });
}
