import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/models/balance.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/services/balance_calculator.dart';

ExpenseShare s(String id, int shares) => ExpenseShare(participantId: id, shares: shares);

List<ExpenseShare> evenly(List<String> ids) => [for (final id in ids) s(id, 1)];

/// An expense as Cloud stores it, as the web suite's `makeExpense` builds it:
/// one payer paying the whole amount (`BY_AMOUNT`, shares = amount).
Expense makeExpense({
  String id = 'e1',
  int amount = 0,
  SplitMode splitMode = SplitMode.evenly,
  String splitModeTag = '',
  SplitMode paidBySplitMode = SplitMode.evenly,
  String paidBySplitModeTag = '',
  List<ExpenseShare>? paidByList,
  List<ExpenseShare> paidFor = const [],
  int? originalAmount,
  String? originalCurrency,
  double? conversionRate,
  bool settlement = false,
  List<ExpenseItem> items = const [],
  ExpenseItemizedRemainder? itemizedRemainder,
}) {
  // Cloud's `makeExpense`: `paidBySplitMode: 'EVENLY'` unless a test says
  // otherwise, with one payer sharing 1. One payer's share is the whole.
  final payers = paidByList ?? [s('p0', 1)];
  return Expense(
    id: id,
    groupId: 'g1',
    title: 'Dinner',
    amountCents: amount,
    paidBy: payers.first.participantId,
    paidFor: paidFor,
    splitMode: splitMode,
    splitModeTag: splitModeTag,
    paidByList: payers,
    paidBySplitMode: paidBySplitMode,
    paidBySplitModeTag: paidBySplitModeTag,
    isMultiPayer: payers.map((p) => p.participantId).toSet().length > 1,
    categoryId: settlement ? 'settlement' : 'general',
    isSettlement: settlement,
    date: DateTime.utc(2025, 1, 1),
    originalAmountCents: originalAmount,
    originalCurrency: originalCurrency,
    conversionRate: conversionRate,
    items: items,
    itemizedRemainder: itemizedRemainder,
  );
}

/// An expense this app created and cached: one payer, mode EVENLY, share 1.
Expense appExpense({
  String id = 'e1',
  required int amount,
  required List<ExpenseShare> paidFor,
  String payer = 'p0',
  SplitMode splitMode = SplitMode.evenly,
  String splitModeTag = '',
  bool settlement = false,
}) =>
    makeExpense(
      id: id,
      amount: amount,
      splitMode: splitMode,
      splitModeTag: splitModeTag,
      paidBySplitMode: SplitMode.evenly,
      paidByList: [s(payer, 1)],
      paidFor: paidFor,
      settlement: settlement,
    );

Map<String, int> nets(List<Expense> expenses) => balanceTotals(expenses);

void main() {
  const noOne = <Participant>[];

  group('computeBalances', () {
    // The exact scenario driven live on spliit.app during UI research:
    // $90 groceries, paid by Alex, split evenly three ways -> Alex +60,
    // Bea -30, Cid -30.
    test('evenly split: payer is net-positive, others net-negative', () {
      final balances = computeBalances(noOne, [
        appExpense(amount: 9000, payer: 'alex', paidFor: evenly(['alex', 'bea', 'cid'])),
      ]);
      final byId = {for (final b in balances) b.participantId: b.netCents};
      expect(byId['alex'], 6000);
      expect(byId['bea'], -3000);
      expect(byId['cid'], -3000);
    });

    test('evenly split with a remainder distributes the odd cent, summing exactly', () {
      final balances = computeBalances(noOne, [
        appExpense(amount: 100, payer: 'alex', paidFor: evenly(['alex', 'bea', 'cid'])),
      ]);
      final byId = {for (final b in balances) b.participantId: b.netCents};
      // The odd cent goes to the first id in the tie (seed 0, id ascending).
      expect(byId, {'alex': 66, 'bea': -33, 'cid': -33});
      expect(byId.values.fold<int>(0, (a, b) => a + b), 0);
    });

    // Regression test for github.com/sharneng/spliit2go/issues/20: a real group
    // had SplitMode.evenly expenses whose ExpenseShare.shares were non-uniform
    // (e.g. 100/100/200, apparently left over from switching split modes in the
    // web app's UI). Evenly must split equally per included participant.
    test('evenly split ignores non-uniform shares values (issue #20)', () {
      final balances = computeBalances(noOne, [
        appExpense(amount: 33400, payer: 'alex', paidFor: [s('bea', 100), s('alex', 100), s('cid', 200)]),
      ]);
      final byId = {for (final b in balances) b.participantId: b.netCents};
      expect(byId['bea'], inInclusiveRange(-11134, -11133));
      expect(byId['cid'], inInclusiveRange(-11134, -11133));
      expect((byId['bea']! - byId['cid']!).abs(), lessThanOrEqualTo(1));
      expect(byId['alex'], greaterThan(0));
      expect(byId.values.fold<int>(0, (a, b) => a + b), 0);
    });

    test('byAmount split uses each share as exact cents, not a proportion', () {
      final balances = computeBalances(noOne, [
        appExpense(amount: 5000, payer: 'alex', splitMode: SplitMode.byAmount, paidFor: [s('bea', 3000), s('cid', 2000)]),
      ]);
      final byId = {for (final b in balances) b.participantId: b.netCents};
      expect(byId['alex'], 5000);
      expect(byId['bea'], -3000);
      expect(byId['cid'], -2000);
    });

    test('byShares split is proportional to each participant\'s weight', () {
      final balances = computeBalances(noOne, [
        appExpense(amount: 9000, payer: 'alex', splitMode: SplitMode.byShares, paidFor: [s('alex', 2), s('bea', 1)]),
      ]);
      final byId = {for (final b in balances) b.participantId: b.netCents};
      expect(byId['alex'], 3000);
      expect(byId['bea'], -3000);
    });

    test('a settlement expense needs no special-casing to net out correctly', () {
      final balances = computeBalances(noOne, [
        appExpense(amount: 9000, payer: 'alex', paidFor: evenly(['alex', 'bea', 'cid'])),
        appExpense(id: 'settle-1', amount: 3000, payer: 'bea', paidFor: evenly(['alex']), settlement: true),
      ]);
      final byId = {for (final b in balances) b.participantId: b.netCents};
      expect(byId['bea'], 0);
      expect(byId['alex'], 3000);
      expect(byId['cid'], -3000);
    });

    test('a pending (not-yet-synced) expense counts toward balances too', () {
      final pending = appExpense(amount: 3000, payer: 'alex', paidFor: evenly(['alex', 'bea', 'cid']))
          .copyWith(pending: true, paidByList: const [], paidBy: 'alex');
      final byId = nets([pending]);
      expect(byId['alex'], 2000);
    });

    test('30 × €10.00 split evenly by 3 is exactly -10000 each for the two others', () {
      final expenses = [
        for (var i = 0; i < 30; i++)
          appExpense(id: 'e$i', amount: 1000, payer: 'p0', paidFor: evenly(['p0', 'p1', 'p2'])),
      ];
      final byId = nets(expenses);
      // Rounding each expense to 334/333/333 stacks a cent per expense onto p1
      // and p2; distributing once over all thirty gives everyone exactly €100.
      expect(byId['p0'], 20000);
      expect(byId['p1'], -10000);
      expect(byId['p2'], -10000);
    });
  });

  // Ported from Cloud's packages/domain/src/balances.test.ts, with its
  // numbers. Cloud's own rows pay a single payer with BY_AMOUNT and the whole
  // amount; the app's own rows pay with EVENLY and a share of 1. Both mean
  // the same thing here.
  group('getBalances (port of the web suite)', () {
    test('handles empty expense list', () {
      expect(nets(const []), isEmpty);
    });

    test('single expense, single participant', () {
      final byId = nets([makeExpense(amount: 1000, paidFor: evenly(['p0']))]);
      expect(byId, {'p0': 0});
    });

    test('single EVENLY-mode payer with a share of 1 pays the whole amount', () {
      final byId = nets([appExpense(amount: 1000, paidFor: evenly(['p0', 'p1']))]);
      expect(byId, {'p0': 500, 'p1': -500});
    });

    test('splits BY_SHARES proportionally', () {
      final byId = nets([
        makeExpense(amount: 600, splitMode: SplitMode.byShares, paidFor: [s('p0', 1), s('p1', 2), s('p2', 3)]),
      ]);
      expect(byId, {'p0': 500, 'p1': -200, 'p2': -300});
    });

    test('splits BY_PERCENTAGE using basis points', () {
      final byId = nets([
        makeExpense(amount: 250, splitMode: SplitMode.byPercentage, paidFor: [s('p0', 2000), s('p1', 3000), s('p2', 5000)]),
      ]);
      expect(byId, {'p0': 200, 'p1': -75, 'p2': -125});
    });

    test('splits BY_AMOUNT literally and assigns residual to payer', () {
      final byId = nets([
        makeExpense(amount: 101, splitMode: SplitMode.byAmount, paidFor: [s('p0', 10), s('p1', 10), s('p2', 10)]),
      ]);
      expect(byId, {'p0': 20, 'p1': -10, 'p2': -10});
    });

    test('handles multiple participants with mixed expenses', () {
      final byId = nets([
        makeExpense(id: 'e1', amount: 120, paidFor: evenly(['p0', 'p1', 'p2'])),
        makeExpense(id: 'e2', amount: 600, splitMode: SplitMode.byShares, paidByList: [s('p1', 600)], paidFor: [s('p0', 1), s('p1', 2), s('p2', 3)]),
        makeExpense(id: 'e3', amount: 200, splitMode: SplitMode.byPercentage, paidByList: [s('p2', 200)], paidFor: [s('p0', 5000), s('p1', 3000), s('p2', 2000)]),
      ]);
      expect(byId, {'p0': -120, 'p1': 300, 'p2': -180});
    });

    test('handles BY_AMOUNT with one participant having 0 shares', () {
      final byId = nets([
        makeExpense(amount: 100, splitMode: SplitMode.byAmount, paidFor: [s('p0', 0), s('p1', 10), s('p2', 10)]),
      ]);
      expect(byId, {'p0': 20, 'p1': -10, 'p2': -10});
    });

    test('handles BY_PERCENTAGE where percentages do not sum to 10000', () {
      final byId = nets([
        makeExpense(amount: 10000, splitMode: SplitMode.byPercentage, paidFor: [s('p0', 2000), s('p1', 3000), s('p2', 3000)]),
      ]);
      // Residual 2000 handed out by id order: p0, p1, p2 repeatedly.
      expect(byId, {'p0': 7333, 'p1': -3667, 'p2': -3666});
    });

    test('handles expense where payer is not in paidFor', () {
      final byId = nets([
        makeExpense(amount: 150, paidFor: evenly(['p1', 'p2'])),
      ]);
      expect(byId, {'p0': 150, 'p1': -75, 'p2': -75});
    });

    test('handles repeated participant IDs in paidFor array', () {
      final byId = nets([
        makeExpense(amount: 100, paidFor: evenly(['p0', 'p1', 'p0'])),
      ]);
      expect(byId['p0'], 33);
      expect(byId['p1'], -33);
    });

    test('multi-payer EVENLY splits a 2-payer expense between both payers', () {
      final byId = nets([
        makeExpense(
          amount: 200,
          paidBySplitMode: SplitMode.evenly,
          paidByList: [s('p0', 1), s('p1', 1)],
          paidFor: evenly(['p0', 'p1', 'p2']),
        ),
      ]);
      expect(byId, {'p0': 33, 'p1': 33, 'p2': -66});
    });

    test('multi-payer 3-payer EVENLY assigns equal portions and full group nets to zero', () {
      final byId = nets([
        makeExpense(
          amount: 300,
          paidBySplitMode: SplitMode.evenly,
          paidByList: [s('p0', 1), s('p1', 1), s('p2', 1)],
          paidFor: evenly(['p0', 'p1', 'p2']),
        ),
      ]);
      expect(byId, {'p0': 0, 'p1': 0, 'p2': 0});
    });

    test('multi-payer BY_SHARES weights payer distribution by shares', () {
      final byId = nets([
        makeExpense(
          amount: 600,
          paidBySplitMode: SplitMode.byShares,
          paidByList: [s('p0', 100), s('p1', 200)],
          paidFor: evenly(['p0', 'p1', 'p2']),
        ),
      ]);
      expect(byId, {'p0': 0, 'p1': 200, 'p2': -200});
    });

    test('multi-payer BY_PERCENTAGE honors basis points', () {
      final byId = nets([
        makeExpense(
          amount: 25000,
          splitMode: SplitMode.byPercentage,
          paidBySplitMode: SplitMode.byPercentage,
          paidByList: [s('p0', 4000), s('p1', 6000)],
          paidFor: [s('p0', 5000), s('p1', 3000), s('p2', 2000)],
        ),
      ]);
      expect(byId, {'p0': -2500, 'p1': 7500, 'p2': -5000});
    });

    test('multi-payer BY_AMOUNT distributes the literal amount and assigns residual to primary payer', () {
      final byId = nets([
        makeExpense(
          amount: 101,
          splitMode: SplitMode.byAmount,
          paidBySplitMode: SplitMode.byAmount,
          paidByList: [s('p0', 10), s('p1', 10), s('p2', 10)],
          paidFor: [s('p0', 10), s('p1', 10), s('p2', 10)],
        ),
      ]);
      expect(byId, {'p0': 0, 'p1': 0, 'p2': 0});
    });

    test('single-payer migration: legacy BY_AMOUNT with shares=amount', () {
      final byId = nets([
        makeExpense(amount: 150, paidByList: [s('p0', 150)], paidFor: evenly(['p0', 'p1'])),
      ]);
      expect(byId, {'p0': 75, 'p1': -75});
    });

    test('multi-payer 2-payer + settlement leaves the group with a zero public balance', () {
      final byId = nets([
        makeExpense(
          id: 'e1',
          amount: 200,
          paidBySplitMode: SplitMode.evenly,
          paidByList: [s('p0', 1), s('p1', 1)],
          paidFor: evenly(['p0', 'p1', 'p2']),
        ),
        makeExpense(id: 'e2', amount: 67, paidByList: [s('p2', 67)], paidFor: evenly(['p0', 'p1', 'p2'])),
      ]);
      // Paid 100/100/67; owed 89/89/89.
      expect(byId, {'p0': 11, 'p1': 11, 'p2': -22});
    });

    test('cross-currency BY_AMOUNT: 100 USD split 70/30 on a EUR group converts via 0.92', () {
      final byId = nets([
        makeExpense(
          amount: 9200,
          originalAmount: 10000,
          originalCurrency: 'USD',
          conversionRate: 0.92,
          paidBySplitMode: SplitMode.byAmount,
          paidByList: [s('p1', 7000), s('p2', 3000)],
          paidFor: [s('p1', 4600), s('p2', 4600)],
        ),
      ]);
      expect(byId, {'p1': 1840, 'p2': -1840});
    });

    test('cross-currency BY_PERCENTAGE: 50/50 of 100 USD on a EUR group converts via 0.92', () {
      final byId = nets([
        makeExpense(
          amount: 9200,
          originalAmount: 10000,
          originalCurrency: 'USD',
          conversionRate: 0.92,
          paidBySplitMode: SplitMode.byPercentage,
          paidByList: [s('p1', 5000), s('p2', 5000)],
          paidFor: [s('p1', 4600), s('p2', 4600)],
        ),
      ]);
      expect(byId, {'p1': 0, 'p2': 0});
    });

    test('ITEMIZED expense produces correct per-participant balances', () {
      final byId = nets([
        makeExpense(
          amount: 1000,
          splitMode: SplitMode.byAmount,
          splitModeTag: 'ITEMIZED',
          paidFor: [s('p0', 300), s('p1', 200), s('p2', 500)],
        ),
      ]);
      expect(byId, {'p0': 700, 'p1': -200, 'p2': -500});
    });

    test('mixed EVENLY and ITEMIZED expenses sum correctly', () {
      final byId = nets([
        makeExpense(id: 'e1', amount: 600, paidFor: evenly(['p0', 'p1', 'p2'])),
        makeExpense(
          id: 'e2',
          amount: 1000,
          splitMode: SplitMode.byAmount,
          splitModeTag: 'ITEMIZED',
          paidFor: [s('p0', 300), s('p1', 200), s('p2', 500)],
        ),
      ]);
      expect(byId, {'p0': 1100, 'p1': -400, 'p2': -700});
    });

    test('cross-currency leaves single-currency (no originalCurrency) behavior untouched', () {
      final expenses = [
        makeExpense(
          amount: 100,
          paidBySplitMode: SplitMode.byAmount,
          paidByList: [s('p0', 40), s('p1', 60)],
          paidFor: evenly(['p0']),
        ),
      ];
      expect(balanceOf(expenses, 'p0')!.paid, 40);
      expect(balanceOf(expenses, 'p1')!.paid, 60);
    });

    test('cross-currency single-payer BY_AMOUNT: MKD group, EUR 10 converts payer amount to MKD', () {
      const rate = 61;
      const mkd = 1000 * rate;
      final byId = nets([
        makeExpense(
          amount: mkd,
          originalAmount: 1000,
          originalCurrency: 'EUR',
          conversionRate: rate.toDouble(),
          paidBySplitMode: SplitMode.byAmount,
          paidByList: [s('p0', 1000)],
          paidFor: evenly(['p0']),
        ),
      ]);
      expect(byId['p0'], 0);
    });

    test('cross-currency 2-payer BY_AMOUNT: MKD group, EUR 10, 50/50 split', () {
      const rate = 61;
      const mkd = 1000 * rate;
      final byId = nets([
        makeExpense(
          amount: mkd,
          originalAmount: 1000,
          originalCurrency: 'EUR',
          conversionRate: rate.toDouble(),
          paidBySplitMode: SplitMode.byAmount,
          paidByList: [s('p0', 500), s('p1', 500)],
          paidFor: evenly(['p0', 'p1', 'p2']),
        ),
      ]);
      // Each paid 500 EUR at 61 = 30500 MKD. The 61000 is owed three ways;
      // truncated at 20333 each, the leftover cent goes to the first id.
      expect(byId['p0'], 10166);
      expect(byId['p1'], 10167);
      expect(byId['p2'], -20333);
    });

    test('multi-payer cross-currency BY_PERCENTAGE: 50/50 of EUR 10 on MKD group', () {
      const rate = 61;
      const mkd = 1000 * rate;
      final byId = nets([
        makeExpense(
          amount: mkd,
          originalAmount: 1000,
          originalCurrency: 'EUR',
          conversionRate: rate.toDouble(),
          paidBySplitMode: SplitMode.byPercentage,
          paidByList: [s('p0', 5000), s('p1', 5000)],
          paidFor: evenly(['p0', 'p1']),
        ),
      ]);
      expect(byId, {'p0': 0, 'p1': 0});
    });

    test('3 × 1 dollar EVENLY/3 → cumulative 100/100/100', () {
      final expenses = [
        for (var i = 1; i <= 3; i++)
          makeExpense(id: 'e$i', amount: 100, paidFor: evenly(['p0', 'p1', 'p2'])),
      ];
      expect([for (final id in ['p0', 'p1', 'p2']) balanceOf(expenses, id)!.paidFor], [100, 100, 100]);
      final byId = nets(expenses);
      expect(byId['p0']! + byId['p1']! + byId['p2']!, 0);
    });

    test('100 + 20 EVENLY/3 → cumulative 4000/4000/4000 owed', () {
      final expenses = [
        makeExpense(id: 'e1', amount: 10000, paidFor: evenly(['p0', 'p1', 'p2'])),
        makeExpense(id: 'e2', amount: 2000, paidFor: evenly(['p0', 'p1', 'p2'])),
      ];
      expect([for (final id in ['p0', 'p1', 'p2']) balanceOf(expenses, id)!.paidFor], [4000, 4000, 4000]);
      expect(nets(expenses), {'p0': 8000, 'p1': -4000, 'p2': -4000});
    });

    test('10 × 1 dollar EVENLY/3 → single global distribution, not 10× per-expense', () {
      final expenses = [
        for (var i = 0; i < 10; i++)
          makeExpense(id: 'e$i', amount: 100, paidFor: evenly(['p0', 'p1', 'p2'])),
      ];
      final paidFor = [
        for (final id in ['p0', 'p1', 'p2']) balanceOf(expenses, id)!.paidFor,
      ]..sort();
      expect(paidFor, [333, 333, 334]);
      expect(paidFor.fold<int>(0, (a, b) => a + b), 1000);
      expect(nets(expenses).values.fold<int>(0, (a, b) => a + b), 0);
    });

    test('cross-currency multi-expense → Σ paid === Σ amount exactly', () {
      final expenses = [
        makeExpense(
          id: 'e1',
          amount: 9200,
          originalAmount: 10000,
          originalCurrency: 'USD',
          conversionRate: 0.92,
          paidBySplitMode: SplitMode.byAmount,
          paidByList: [s('p0', 7000), s('p1', 3000)],
          paidFor: [s('p0', 4600), s('p1', 4600)],
        ),
        makeExpense(
          id: 'e2',
          amount: 4600,
          originalAmount: 5000,
          originalCurrency: 'USD',
          conversionRate: 0.92,
          paidBySplitMode: SplitMode.byAmount,
          paidByList: [s('p0', 2500), s('p1', 2500)],
          paidFor: [s('p0', 2300), s('p1', 2300)],
        ),
      ];
      final paid = [for (final id in ['p0', 'p1']) balanceOf(expenses, id)!.paid];
      final paidFor = [for (final id in ['p0', 'p1']) balanceOf(expenses, id)!.paidFor];
      expect(paid.fold<int>(0, (a, b) => a + b), 13800);
      expect(paidFor.fold<int>(0, (a, b) => a + b), 13800);
      expect(nets(expenses).values.fold<int>(0, (a, b) => a + b), 0);
    });

    test('balance sum invariant', () {
      final expenses = [
        makeExpense(id: 'e1', amount: 100, paidFor: evenly(['p0', 'p1', 'p2'])),
        makeExpense(id: 'e2', amount: 77, splitMode: SplitMode.byShares, paidByList: [s('p1', 77)], paidFor: [s('p0', 2), s('p1', 3)]),
        makeExpense(id: 'e3', amount: 50, splitMode: SplitMode.byAmount, paidByList: [s('p2', 50)], paidFor: [s('p0', 20), s('p1', 30)]),
      ];
      final byId = nets(expenses);
      expect(byId.values.fold<int>(0, (a, b) => a + b), 0);
      final paid = [for (final id in ['p0', 'p1', 'p2']) balanceOf(expenses, id)!.paid];
      expect(paid.fold<int>(0, (a, b) => a + b), 227);
    });

    test('ITEMIZED with items ignores stored per-expense tie-breaks', () {
      final item = ExpenseItem(
        id: 'i1',
        title: 'Food',
        amountCents: 5000,
        splitMode: SplitMode.evenly,
        splitModeTag: 'EVENLY',
        paidFor: evenly(['p0', 'p1', 'p2']),
      );
      final expenses = [
        for (final id in ['e1', 'e2'])
          makeExpense(
            id: id,
            amount: 5000,
            splitMode: SplitMode.byAmount,
            splitModeTag: 'ITEMIZED',
            paidFor: [s('p0', 1668), s('p1', 1666), s('p2', 1666)],
            items: [item],
          ),
      ];
      final paidFor = [
        for (final id in ['p0', 'p1', 'p2']) balanceOf(expenses, id)!.paidFor,
      ]..sort();
      expect(paidFor, [3333, 3333, 3334]);
      expect(nets(expenses).values.fold<int>(0, (a, b) => a + b), 0);
    });

    test('ITEMIZED without items falls back to stored paidFor amounts', () {
      final expenses = [
        for (final id in ['e1', 'e2'])
          makeExpense(
            id: id,
            amount: 5000,
            splitMode: SplitMode.byAmount,
            splitModeTag: 'ITEMIZED',
            paidFor: [s('p0', 1668), s('p1', 1666), s('p2', 1666)],
          ),
      ];
      // p0 paid 10000 and is stored as owed 3336.
      expect(nets(expenses), {'p0': 6664, 'p1': -3332, 'p2': -3332});
    });

    test('a cached itemized expense without line splits uses its stored paidFor', () {
      // This app's expense list gives each item only its id, title and amount:
      // the itemized fallback, as when Cloud's items are absent.
      final expenses = [
        makeExpense(
          id: 'e1',
          amount: 1000,
          splitMode: SplitMode.byAmount,
          splitModeTag: 'ITEMIZED',
          paidFor: [s('p0', 600), s('p1', 400)],
          items: const [ExpenseItem(id: 'i1', title: 'Food', amountCents: 1000)],
        ),
      ];
      expect(nets(expenses), {'p0': 400, 'p1': -400});
    });

    test('settlement does not affect split math from ledger amounts', () {
      final byId = nets([
        makeExpense(
          amount: 5000,
          settlement: true,
          paidBySplitMode: SplitMode.evenly,
          paidByList: [s('lp-alice', 1)],
          paidFor: evenly(['lp-alice', 'lp-bob']),
        ),
      ]);
      expect(byId, {'lp-alice': 2500, 'lp-bob': -2500});
    });

    test('supports UUID-style ledger participant IDs', () {
      const aliceId = 'lp-a1b2c3d4-e5f6-7890-abcd-ef1234567890';
      const bobId = 'lp-b2c3d4e5-f6a7-8901-bcde-f12345678901';
      final result = balanceOf([
        makeExpense(amount: 2000, paidBySplitMode: SplitMode.evenly, paidByList: [s(aliceId, 1)], paidFor: evenly([aliceId, bobId])),
      ], aliceId)!;
      expect(result.paidFor, 1000);
    });

    test('a converted expense keeps its payers\' shares in the entered currency', () {
      // As the app reads a converted expense from the server: the group's
      // amount in `amount`, the entered amount and its shares in the original
      // currency, and the payers stored as this app writes them -- mode
      // BY_AMOUNT, shares in the original currency summing to the entered
      // amount.
      final e = makeExpense(
        amount: 11000,
        originalAmount: 10000,
        originalCurrency: 'EUR',
        conversionRate: 1.1,
        paidBySplitMode: SplitMode.byAmount,
        paidByList: [s('p1', 6000), s('p2', 4000)],
        paidFor: [s('p1', 5000), s('p2', 5000)],
      );
      final byId = nets([e]);
      // p1 paid 6600 of 11000, p2 4400; each owes 5500.
      expect(byId, {'p1': 1100, 'p2': -1100});
    });

    test('a converted expense without its rate is still read as converted', () {
      final e = makeExpense(
        amount: 11000,
        originalAmount: 10000,
        originalCurrency: 'EUR',
        paidBySplitMode: SplitMode.byAmount,
        paidByList: [s('p1', 6000), s('p2', 4000)],
        paidFor: evenly(['p1', 'p2']),
      );
      expect(nets([e]), {'p1': 1100, 'p2': -1100});
    });

    test('converted income rounds a negative share to the nearest cent', () {
      // A third of each: -30, -33.33 and -36.67.
      final e = makeExpense(
        amount: -100,
        originalAmount: -300,
        originalCurrency: 'EUR',
        conversionRate: 0.3333,
        paidBySplitMode: SplitMode.byAmount,
        paidByList: [s('p1', -90), s('p2', -100), s('p3', -110)],
        paidFor: evenly(['p4']),
      );
      expect(nets([e]), {'p1': -30, 'p2': -33, 'p3': -37, 'p4': 100});
    });

    test('a three-person converted expense splits the group amount three ways', () {
      final e = makeExpense(
        amount: 9000,
        originalAmount: 10000,
        originalCurrency: 'EUR',
        conversionRate: 0.9,
        paidBySplitMode: SplitMode.byAmount,
        paidByList: [s('p0', 10000)],
        paidFor: evenly(['p0', 'p1', 'p2']),
      );
      expect(nets([e]), {'p0': 6000, 'p1': -3000, 'p2': -3000});
    });
  });

  group('balanceOf and expenseBalanceCents', () {
    test('a single expense row shows what Cloud shows: paid, owed and net', () {
      final e = appExpense(amount: 100, paidFor: evenly(['p0', 'p1', 'p2']));
      expect(balanceOf([e], 'p0'), (paid: 100, paidFor: 34, total: 66));
      expect(expenseBalanceCents(e, 'p1'), -33);
      expect(balanceOf([e], 'p9'), isNull);
    });

    test('a settlement row nets out the payee positively like Cloud', () {
      final e = appExpense(amount: 3000, payer: 'bea', paidFor: evenly(['alex']), settlement: true);
      expect(expenseBalanceCents(e, 'bea'), 3000);
      expect(expenseBalanceCents(e, 'alex'), -3000);
    });
  });

  group('suggestSettlements', () {
    test('suggests minimal transfers from each debtor to the single creditor', () {
      final balances = computeBalances(noOne, [
        appExpense(amount: 9000, payer: 'alex', paidFor: evenly(['alex', 'bea', 'cid'])),
      ]);
      final settlements = suggestSettlements(balances);
      expect(settlements, hasLength(2));
      expect(
        settlements.map((t) => (t.fromId, t.toId, t.amountCents)),
        containsAll([('bea', 'alex', 3000), ('cid', 'alex', 3000)]),
      );
    });

    test('nets to nothing when everyone is already even', () {
      final balances = [for (final id in ['alex', 'bea', 'cid']) Balance(participantId: id, netCents: 0)];
      expect(suggestSettlements(balances), isEmpty);
    });

    // Ported from the web suite's getSuggestedSettlements cases.
    List<(String, String, int)> tuples(List<Settlement> settlements) =>
        [for (final t in settlements) (t.fromId, t.toId, t.amountCents)];

    test('clears multiple debtor legs with one payer settlement expense', () {
      final expenses = [
        makeExpense(id: 'e1', amount: 100, paidByList: [s('p1', 100)], paidFor: evenly(['p0'])),
        makeExpense(id: 'e2', amount: 50, paidByList: [s('p2', 50)], paidFor: evenly(['p0'])),
      ];
      final balances = [
        for (final MapEntry(:key, :value) in nets(expenses).entries)
          Balance(participantId: key, netCents: value),
      ];
      expect(tuples(suggestSettlements(balances)), [
        ('p0', 'p1', 100),
        ('p0', 'p2', 50),
      ]);
      final combined = makeExpense(
        id: 'settlement',
        amount: 150,
        settlement: true,
        splitMode: SplitMode.byAmount,
        paidByList: [s('p0', 150)],
        paidFor: [s('p1', 100), s('p2', 50)],
      );
      final settled = nets([...expenses, combined]);
      expect(settled.values, everyElement(0));
      expect(
          suggestSettlements([
            for (final MapEntry(:key, :value) in settled.entries)
              Balance(participantId: key, netCents: value),
          ]),
          isEmpty);
    });

    test('clears multiple payer legs with one recipient settlement expense', () {
      final expenses = [
        makeExpense(id: 'e1', amount: 100, paidByList: [s('p1', 100)], paidFor: evenly(['p0', 'p2'])),
      ];
      final balances = [
        for (final MapEntry(:key, :value) in nets(expenses).entries)
          Balance(participantId: key, netCents: value),
      ];
      final suggested = suggestSettlements(balances);
      expect(tuples(suggested), containsAll([('p0', 'p1', 50), ('p2', 'p1', 50)]));
      expect(suggested, hasLength(2));
      final combined = makeExpense(
        id: 'settlement',
        amount: 100,
        settlement: true,
        splitMode: SplitMode.byAmount,
        paidByList: [s('p0', 50), s('p2', 50)],
        paidFor: [s('p1', 100)],
      );
      final settled = nets([...expenses, combined]);
      expect(settled.values, everyElement(0));
    });

    test('sorts balances correctly (positive before negative)', () {
      final suggested = suggestSettlements(const [
        Balance(participantId: 'p0', netCents: 50),
        Balance(participantId: 'p1', netCents: -30),
        Balance(participantId: 'p2', netCents: -20),
      ]);
      expect(suggested, isNotEmpty);
      expect(suggested.first.toId, 'p0');
    });

    test('handles complex 5+ person scenario', () {
      final suggested = suggestSettlements(const [
        Balance(participantId: 'alice', netCents: 200),
        Balance(participantId: 'bob', netCents: -50),
        Balance(participantId: 'carol', netCents: 50),
        Balance(participantId: 'dave', netCents: -100),
        Balance(participantId: 'eve', netCents: -100),
      ]);
      expect(suggested.fold<int>(0, (sum, t) => sum + t.amountCents), 250);
      final debtors = {for (final t in suggested) t.fromId};
      expect(debtors, containsAll(['bob', 'dave', 'eve']));
      expect(suggested.length, lessThanOrEqualTo(4));
    });

    test('handles all participants with negative balances', () {
      final suggested = suggestSettlements(const [
        Balance(participantId: 'p0', netCents: -100),
        Balance(participantId: 'p1', netCents: -50),
        Balance(participantId: 'p2', netCents: -50),
      ]);
      expect(suggested.length, greaterThanOrEqualTo(0));
    });

    test('applying the suggested settlements brings everyone to 0', () {
      final expenses = [
        appExpense(id: 'e1', amount: 1000, paidFor: evenly(['p0', 'p1', 'p2'])),
        appExpense(id: 'e2', amount: 777, payer: 'p1', splitMode: SplitMode.byShares, paidFor: [s('p0', 2), s('p1', 3)]),
        appExpense(id: 'e3', amount: 501, payer: 'p2', splitMode: SplitMode.byAmount, paidFor: [s('p0', 200), s('p1', 300)]),
      ];
      final byId = nets(expenses);
      final settlements = suggestSettlements([
        for (final MapEntry(:key, :value) in byId.entries) Balance(participantId: key, netCents: value),
      ]);
      for (final t in settlements) {
        byId[t.fromId] = byId[t.fromId]! + t.amountCents;
        byId[t.toId] = byId[t.toId]! - t.amountCents;
      }
      expect(byId.values, everyElement(0));
    });
  });

  group('random property test', () {
    test('a few hundred random groups: nets sum to 0 and suggested settlements clear them', () {
      final random = Random(20260102);
      for (var round = 0; round < 300; round++) {
        final people = ['p0', 'p1', 'p2', 'p3', 'p4'].sublist(0, 2 + random.nextInt(4));
        final expenses = <Expense>[];
        final count = 1 + random.nextInt(8);
        for (var i = 0; i < count; i++) {
          final amount = (random.nextBool() ? 1 : -1) * (1 + random.nextInt(5000));
          final splitMode = SplitMode.values[random.nextInt(SplitMode.values.length)];
          final converted = random.nextInt(4) == 0 && amount > 0;
          final original = converted ? 1 + random.nextInt(amount) : null;
          final payers = [...people]..shuffle(random);
          final payerCount = 1 + random.nextInt(people.length);
          final payerMode = [SplitMode.evenly, SplitMode.byShares, SplitMode.byPercentage, SplitMode.byAmount][random.nextInt(4)];
          final payees = [...people]..shuffle(random);
          final payeeCount = 1 + random.nextInt(people.length);
          List<ExpenseShare> paidFor;
          switch (splitMode) {
            case SplitMode.evenly:
              paidFor = [for (final id in payees.take(payeeCount)) s(id, 1 + random.nextInt(5))];
            case SplitMode.byShares:
              paidFor = [for (final id in payees.take(payeeCount)) s(id, 1 + random.nextInt(9))];
            case SplitMode.byPercentage:
              paidFor = [for (final id in payees.take(payeeCount)) s(id, 1 + random.nextInt(9000))];
            case SplitMode.byAmount:
              final base = (original ?? amount).abs();
              paidFor = [for (final id in payees.take(payeeCount)) s(id, random.nextInt(base + 1))];
          }
          List<ExpenseShare> payersList;
          if (converted) {
            final base = original!;
            if (payerCount == 1) {
              payersList = [s(payers.first, base)];
            } else if (payerMode == SplitMode.byAmount) {
              payersList = [for (final id in payers.take(payerCount)) s(id, base ~/ payerCount)];
            } else if (payerMode == SplitMode.byPercentage) {
              payersList = [for (final id in payers.take(payerCount)) s(id, 10000 ~/ payerCount)];
            } else {
              payersList = [for (final id in payers.take(payerCount)) s(id, 1 + random.nextInt(3))];
            }
          } else {
            if (payerCount == 1) {
              payersList = [s(payers.first, 1)];
            } else if (payerMode == SplitMode.byAmount) {
              payersList = [for (final id in payers.take(payerCount)) s(id, amount.abs() ~/ payerCount)];
            } else if (payerMode == SplitMode.byPercentage) {
              payersList = [for (final id in payers.take(payerCount)) s(id, 10000 ~/ payerCount)];
            } else {
              payersList = [for (final id in payers.take(payerCount)) s(id, 1 + random.nextInt(3))];
            }
          }
          expenses.add(makeExpense(
            id: 'e$i',
            amount: amount,
            splitMode: splitMode,
            paidBySplitMode: payerCount == 1 ? SplitMode.evenly : payerMode,
            paidByList: payersList,
            paidFor: paidFor,
            originalAmount: original,
            originalCurrency: converted ? 'USD' : null,
            conversionRate: converted ? amount / original! : null,
          ));
        }
        final byId = nets(expenses);
        expect(byId.values.fold<int>(0, (a, b) => a + b), 0, reason: 'round $round');
        final settlements = suggestSettlements([
          for (final MapEntry(:key, :value) in byId.entries) Balance(participantId: key, netCents: value),
        ]);
        for (final t in settlements) {
          expect(t.amountCents, greaterThan(0));
          byId[t.fromId] = byId[t.fromId]! + t.amountCents;
          byId[t.toId] = byId[t.toId]! - t.amountCents;
        }
        expect(byId.values, everyElement(0), reason: 'round $round');
      }
    });
  });

  group('group totals with adjustments', () {
    test('computeBalances includes participants who have left the group', () {
      const group = Group(
        id: 'g1',
        name: 'Trip',
        currency: '\$',
        participants: [Participant(id: 'alex', name: 'Alex'), Participant(id: 'bea', name: 'Bea')],
      );
      final balances = computeBalances(group.participants, [
        appExpense(amount: 3000, payer: 'alex', paidFor: evenly(['alex', 'bea', 'gone'])),
      ]);
      final byId = {for (final b in balances) b.participantId: b.netCents};
      expect(byId, {'alex': 2000, 'bea': -1000, 'gone': -1000});
    });

    test('groupBalanceTotals adds the server\'s adjustment by participant', () {
      const group = Group(
        id: 'g1',
        name: 'Zoe',
        currency: '\$',
        participants: [Participant(id: 'me', name: 'Me'), Participant(id: 'zoe', name: 'Zoe')],
        balanceAdjustments: {'me': 5000, 'zoe': -5000},
      );
      final totals = groupBalanceTotals(group, [
        appExpense(amount: 1000, payer: 'me', paidFor: evenly(['me', 'zoe'])),
      ]);
      expect(totals, {'me': 5500, 'zoe': -5500});
      expect(hasBalanceAdjustments(group), isTrue);
      expect(hasBalanceAdjustments(const Group(id: 'g', name: 'g', currency: '\$', participants: [])), isFalse);
    });

    test('friendLedgerAdjustment is the server total minus the listed expenses\' total', () {
      expect(
        friendLedgerAdjustment(
          {'me': -1500, 'zoe': 500, 'other': 30},
          {'me': -500, 'zoe': 500},
        ),
        {'me': -1000, 'other': 30},
      );
      expect(friendLedgerAdjustment({'me': 0}, {'me': 0}), isEmpty);
    });
  });
}
