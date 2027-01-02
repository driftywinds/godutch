import '../models/expense.dart';
import 'balance_calculator.dart' show balanceOf;

/// Splits one expense's amount among its [Expense.paidFor] participants,
/// in cents. Factored out of [computeBalances] (see balance_calculator.dart)
/// so the exact same per-expense apportionment backs both balances and
/// the stats tab's per-participant "share" figures (issue #27) -- these
/// two views need to agree, the same way they do in the web app's own
/// lib/totals.ts (`getExpenseShares`) and lib/shares.ts.
///
/// [SplitMode.evenly] is deliberately NOT weighted by [ExpenseShare.shares]
/// even though it's stored in the same field -- see the note in
/// balance_calculator.dart's doc comment (verified against issue #20:
/// the web app's own "Evenly" expenses can carry non-uniform shares
/// values left over from switching split modes, and its balance math
/// visibly ignores them).
///
/// Uses largest-remainder rounding so the returned amounts always sum to
/// exactly [Expense.amountCents] -- see balance_calculator.dart's doc
/// comment for the same caveat about tie-break order on an exactly-tied
/// remainder.
///
/// Returns an empty map for an expense with no [Expense.paidFor] entries.
///
/// An itemized expense ([Expense.isItemized]) stores exact amounts, like
/// [SplitMode.byAmount], so its shares are read as amounts rather than
/// divided evenly.
Map<String, int> expenseShareCents(Expense e) {
  final input = e.isItemized
      ? {for (final s in e.paidFor) s.participantId: s.shares}
      : shareCentsFor(
          amountCents: e.amountCents,
          splitMode: e.splitMode,
          paidFor: e.paidFor,
        );
  return _inGroupCurrency(e, input, e.isItemized ? SplitMode.byAmount : e.splitMode);
}

/// What each participant paid on [e]. Cloud can record several payers;
/// their shares use [Expense.paidBySplitMode] with the same units as the
/// paid-for side (basis points, minor units, or share weights). A single
/// payer (and every locally-created or pre-port row) pays the full amount.
Map<String, int> expensePaidCents(Expense e) {
  if (e.paidByList.isEmpty) {
    return e.paidBy.isEmpty ? const {} : {e.paidBy: e.amountCents};
  }
  final mode = e.paidBySplitModeTag == 'ITEMIZED' ? SplitMode.byAmount : e.paidBySplitMode;
  final input = shareCentsFor(
    amountCents: e.amountCents,
    splitMode: mode,
    paidFor: e.paidByList,
  );
  return _inGroupCurrency(e, input, mode);
}

/// [shares] as Cloud stores them for a converted expense, in the group's
/// currency.
///
/// Cloud keeps a converted expense's amount and its amount-based shares in
/// the currency it was entered in, and scales both by the stored amounts
/// when working out balances (a `BY_AMOUNT` split's shares are input-currency
/// cents; a percentage or shares split needs no scaling). This mirrors that,
/// with the same largest-remainder distribution the rest of this file uses,
/// so the app's balances agree with the server's for a web-created expense.
Map<String, int> _inGroupCurrency(Expense e, Map<String, int> shares, SplitMode mode) {
  if (mode != SplitMode.byAmount || shares.isEmpty) return shares;
  final original = e.originalAmountCents;
  if (original == null || original <= 0 || original == e.amountCents) return shares;
  return shareCentsFor(
    amountCents: e.amountCents,
    splitMode: SplitMode.byShares,
    paidFor: [
      for (final MapEntry(:key, :value) in shares.entries)
        ExpenseShare(participantId: key, shares: value),
    ],
  );
}

/// What [participantId] lent on [e] (paid, less their own share) or owes
/// (their share of what someone else paid), for the list row's arrow
/// amount and the details sheet's "You lent" (#226). Null when they're
/// not in it, paid only for themselves, or there's no one ([participantId]
/// null).
///
/// The figures come from [balanceOf] over this one expense, which is what the
/// web app's "Your balance" on a row shows (`getBalances([expense])`), so a
/// row's arrow agrees with the Balances tab's own split of the expense.
({int cents, bool lent})? lentOrOwed(Expense e, String? participantId, {String? groupCurrencyCode}) {
  if (participantId == null) return null;
  final one = balanceOf([e], participantId, groupCurrencyCode: groupCurrencyCode);
  if (one == null) return null;
  final cents = one.total;
  return cents > 0 ? (cents: cents, lent: true) : (cents: -cents, lent: false);
}

/// The lower-level apportionment [expenseShareCents] delegates to --
/// exposed on its own so a form still being typed into (issue #29's live
/// per-participant \$ preview) can compute the same split from draft
/// values without first having to assemble a full [Expense].
Map<String, int> shareCentsFor({
  required int amountCents,
  required SplitMode splitMode,
  required List<ExpenseShare> paidFor,
}) {
  if (paidFor.isEmpty) return const {};

  if (splitMode == SplitMode.byAmount) {
    return {for (final s in paidFor) s.participantId: s.shares};
  }

  final weights = splitMode == SplitMode.evenly
      ? List<int>.filled(paidFor.length, 1)
      : paidFor.map((s) => s.shares).toList();
  final totalShares = weights.fold<int>(0, (sum, w) => sum + w);
  if (totalShares <= 0) return const {};

  final raw = List<double>.generate(
      paidFor.length, (i) => amountCents * weights[i] / totalShares);
  final floors = raw.map((r) => r.floor()).toList();
  final distributed = floors.fold<int>(0, (a, b) => a + b);
  final remainder = amountCents - distributed;

  final byRemainder = List<int>.generate(raw.length, (i) => i)
    ..sort((a, b) => (raw[b] - floors[b]).compareTo(raw[a] - floors[a]));

  final owed = List<int>.from(floors);
  for (var i = 0; i < remainder; i++) {
    owed[byRemainder[i % byRemainder.length]] += 1;
  }

  return {
    for (var i = 0; i < paidFor.length; i++) paidFor[i].participantId: owed[i],
  };
}
