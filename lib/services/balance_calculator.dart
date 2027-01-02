import '../models/balance.dart';
import '../models/expense.dart';
import '../models/group.dart';

/// Computes each participant's net balance from a group's expenses the way
/// Cloud does (its `getBalances`): every expense's exact paid and owed shares
/// are summed as fractions over the whole group, and the cents are only
/// distributed once, at the end. Rounding every expense on its own drifts:
/// thirty €10.00 expenses split three ways come to a cent each too much or too
/// little for someone, where Cloud gives everyone exactly €100.
///
/// Shared with the stats screen's per-participant paid and owed figures, so no
/// two screens disagree by a cent.
///
/// Positive [Balance.netCents] means the group owes that participant money
/// overall; negative means they owe the group.
List<Balance> computeBalances(List<Participant> participants, List<Expense> expenses) {
  final net = balanceTotals(expenses);
  final ids = <String>{for (final p in participants) p.id, ...net.keys};
  return [for (final id in ids) Balance(participantId: id, netCents: net[id] ?? 0)];
}

/// Each participant's net balance, keyed by id: everyone who is a participant
/// or appears on any expense, including someone who has since left the group.
/// A participant with nothing on any expense has no entry.
Map<String, int> balanceTotals(Iterable<Expense> expenses) {
  var totalAmount = 0;
  for (final e in expenses) {
    totalAmount += e.amountCents;
  }
  return _balancesOf(_ledgerShares(expenses), totalAmount).total;
}

/// One participant's figures within a set of expenses: what they paid, what
/// their shares come to, and the difference. All the cents are distributed
/// together, as [balanceTotals] does.
///
/// Cloud pools the expenses of each currency separately (an expense with no
/// entered currency of its own belongs to [groupCurrencyCode], or the group's
/// own). A null [groupCurrencyCode] pools every expense together.
({int paid, int paidFor, int total})? balanceOf(
    Iterable<Expense> expenses, String participantId,
    {String? groupCurrencyCode}) {
  final pools = <String, _LedgerShares>{};
  final totals = <String, int>{};
  var onAny = false;
  for (final e in expenses) {
    final currency = isConvertedExpense(e)
        ? e.originalCurrency!
        : (groupCurrencyCode ?? '');
    final one = _ledgerSharesOf(e);
    final pool = pools.putIfAbsent(currency, _LedgerShares.new);
    for (final MapEntry(:key, :value) in one.paid.entries) {
      pool.paid[key] = (pool.paid[key] ?? _Fraction.zero) + value;
      if (key == participantId) onAny = true;
    }
    for (final MapEntry(:key, :value) in one.paidFor.entries) {
      pool.paidFor[key] = (pool.paidFor[key] ?? _Fraction.zero) + value;
      if (key == participantId) onAny = true;
    }
    totals[currency] = (totals[currency] ?? 0) + e.amountCents;
  }
  if (!onAny) return null;
  var paid = 0;
  var paidFor = 0;
  for (final MapEntry(key: currency, value: amount) in totals.entries) {
    final result = _balancesOf(pools[currency]!, amount);
    paid += result.paid[participantId] ?? 0;
    paidFor += result.paidFor[participantId] ?? 0;
  }
  return (paid: paid, paidFor: paidFor, total: paid - paidFor);
}

/// What [participantId] lent on [e] (positive) or owes on it (negative), as
/// Cloud's per-row "Your balance" shows it (`getBalances([expense]).total`):
/// what they paid, less what their split comes to. Zero when they're not on
/// it.
int expenseBalanceCents(Expense e, String participantId, {String? groupCurrencyCode}) =>
    balanceOf([e], participantId, groupCurrencyCode: groupCurrencyCode)?.total ?? 0;

/// Net totals from a set of expenses, plus the adjustments Cloud's own
/// balances have over them (see [Group.balanceAdjustments]). Zero-total
/// participants are included, as an adjustment is how a friend ledger's
/// "split with friends" balance reaches someone with no listed expense.
Map<String, int> groupBalanceTotals(Group group, List<Expense> expenses) {
  final totals = balanceTotals(expenses);
  for (final MapEntry(:key, :value) in group.balanceAdjustments.entries) {
    if (value != 0) totals[key] = (totals[key] ?? 0) + value;
  }
  return totals;
}

/// Whether [group]'s balances can't be fully worked out from its listed
/// expenses alone (a friend ledger with "split with friends" expenses).
bool hasBalanceAdjustments(Group group) =>
    group.balanceAdjustments.values.any((value) => value != 0);

/// The adjustment a friend ledger's balances need so they match Cloud's own:
/// for each participant, what the server says they are owed minus what the
/// synced expenses on this phone come to. "Split with friends" expenses count
/// in a friend ledger's balance without being listed among its expenses, so
/// this difference is exactly those. Zero differences are left out.
///
/// [server] is Cloud's `groups.balances.list` (participant id → net), [ours]
/// the totals from the synced (not pending) expenses.
Map<String, int> friendLedgerAdjustment(Map<String, int> server, Map<String, int> ours) => {
      for (final id in {...server.keys, ...ours.keys})
        if ((server[id] ?? 0) - (ours[id] ?? 0) != 0) id: (server[id] ?? 0) - (ours[id] ?? 0),
    };

/// Cloud's suggested reimbursements (`getSuggestedSettlements`): the same
/// transfers, in the same order, so the app suggests what the web app does.
///
/// Positive balances come before negative ones, then by participant id. Each
/// step pays the first (a creditor) from the last (a debtor) by the smaller of
/// the two, dropping whoever reaches zero.
List<Settlement> suggestSettlements(List<Balance> balances) {
  final open = [
    for (final b in balances)
      if (b.netCents != 0) (id: b.participantId, total: b.netCents),
  ]..sort((a, b) {
      // Positive balances first, negative last; the same sign by id.
      final aPositive = a.total > 0;
      final bPositive = b.total > 0;
      if (aPositive && !bPositive) return -1;
      if (!aPositive && bPositive) return 1;
      return a.id.compareTo(b.id);
    });

  final totals = [for (final e in open) e.total];
  final ids = [for (final e in open) e.id];
  final settlements = <Settlement>[];
  while (totals.length > 1) {
    final amount = totals.first + totals.last;
    if (totals.first > -totals.last) {
      settlements.add(Settlement(fromId: ids.last, toId: ids.first, amountCents: -totals.last));
      // The debtor is paid off; the creditor keeps the rest.
      totals[0] = amount;
      totals.removeLast();
      ids.removeLast();
    } else {
      settlements.add(Settlement(fromId: ids.last, toId: ids.first, amountCents: totals.first));
      // The creditor is paid off; the debtor is left owing the rest.
      totals[totals.length - 1] = amount;
      totals.removeAt(0);
      ids.removeAt(0);
    }
  }
  return [
    for (final s in settlements)
      if (s.amountCents != 0) s,
  ];
}

// ---------------------------------------------------------------------------
// The arithmetic, a port of Cloud's packages/domain/src/balances.ts
// ---------------------------------------------------------------------------

/// An exact rational number, kept reduced and with a positive denominator,
/// like Cloud's ExactAmount. Balances are minor units (cents), and nothing
/// here goes through doubles.
class _Fraction {
  final BigInt numerator;
  final BigInt denominator;

  const _Fraction._(this.numerator, this.denominator);

  static final zero = _Fraction._(BigInt.zero, BigInt.one);

  factory _Fraction.integer(BigInt value) => _Fraction._(value, BigInt.one);

  factory _Fraction.fraction(BigInt numerator, BigInt denominator) {
    if (denominator == BigInt.zero) return zero;
    if (denominator.isNegative) {
      numerator = -numerator;
      denominator = -denominator;
    }
    final divisor = _gcd(numerator, denominator);
    return _Fraction._(numerator ~/ divisor, denominator ~/ divisor);
  }

  static BigInt _gcd(BigInt a, BigInt b) {
    a = a.abs();
    b = b.abs();
    while (b != BigInt.zero) {
      final next = a % b;
      a = b;
      b = next;
    }
    return a == BigInt.zero ? BigInt.one : a;
  }

  bool get isZero => numerator == BigInt.zero;
  bool get isPositive => numerator > BigInt.zero;

  _Fraction operator +(_Fraction other) {
    if (isZero) return other;
    if (other.isZero) return this;
    if (denominator == other.denominator) {
      return _Fraction.fraction(numerator + other.numerator, denominator);
    }
    return _Fraction.fraction(
      numerator * other.denominator + other.numerator * denominator,
      denominator * other.denominator,
    );
  }

  _Fraction operator -() => _Fraction._(-numerator, denominator);

  _Fraction operator *(_Fraction other) => _Fraction.fraction(
      numerator * other.numerator, denominator * other.denominator);

  /// The integer part toward zero (`truncExactAmount`).
  BigInt truncate() => numerator ~/ denominator;

  /// The absolute remainder above [truncated], over [denominator]
  /// (`fractionNumeratorAbs`).
  BigInt remainderAbs(BigInt truncated) {
    final remainder = numerator - truncated * denominator;
    return remainder.isNegative ? -remainder : remainder;
  }
}

BigInt _big(int value) => BigInt.from(value);

/// Cloud's `calculateExactShares`: every split mode's exact share for each
/// participant, keyed by id (a repeated id accumulates). `BY_PERCENTAGE`
/// weights are basis points; `BY_AMOUNT` and `ITEMIZED` weights are exact
/// amounts; `EVENLY` ignores the weights. `BY_SHARES` weights are fixed-point
/// hundredths, and only their ratios matter.
Map<String, _Fraction> _exactShares({
  required int amount,
  required String splitMode,
  required List<ExpenseShare> participants,
}) {
  final result = <String, _Fraction>{};
  if (participants.isEmpty) return result;
  void add(String id, _Fraction share) {
    result[id] = (result[id] ?? _Fraction.zero) + share;
  }

  if (amount == 0) {
    for (final p in participants) {
      result[p.participantId] = _Fraction.zero;
    }
    return result;
  }

  switch (splitMode) {
    case 'EVENLY':
      final share = _Fraction.fraction(_big(amount), _big(participants.length));
      for (final p in participants) {
        add(p.participantId, share);
      }
    case 'BY_SHARES':
      var totalShares = 0;
      for (final p in participants) {
        totalShares += p.shares;
      }
      if (totalShares == 0) {
        for (final p in participants) {
          result.putIfAbsent(p.participantId, () => _Fraction.zero);
        }
        break;
      }
      for (final p in participants) {
        add(
          p.participantId,
          _Fraction.fraction(_big(amount) * _big(p.shares), _big(totalShares)),
        );
      }
    case 'BY_PERCENTAGE':
      for (final p in participants) {
        add(
          p.participantId,
          _Fraction.fraction(_big(amount) * _big(p.shares), _big(10000)),
        );
      }
    case 'BY_AMOUNT':
    case 'ITEMIZED':
      for (final p in participants) {
        add(p.participantId, _Fraction.integer(_big(p.shares)));
      }
    default:
      // An unknown mode is treated as an even split, as the web's own
      // `fromWire` treats it.
      final share = _Fraction.fraction(_big(amount), _big(participants.length));
      for (final p in participants) {
        add(p.participantId, share);
      }
  }
  return result;
}

/// For the literal modes, give the amount's difference from the shares'
/// sum to the primary payer (`applyLiteralResidual`).
Map<String, _Fraction> _applyLiteralResidual(
    Map<String, _Fraction> exact, int amount, String? payerId) {
  if (payerId == null) return exact;
  var sum = _Fraction.zero;
  for (final value in exact.values) {
    sum = sum + value;
  }
  final diff = _big(amount) - _roundHalfUp(sum);
  if (diff == BigInt.zero) return exact;
  final next = {...exact};
  next[payerId] = (next[payerId] ?? _Fraction.zero) + _Fraction.integer(diff);
  return next;
}

/// `Math.round` for a possibly negative number: the nearest whole one, and a
/// half rounds toward positive infinity.
BigInt _roundHalfUp(_Fraction value) {
  // floor(x + 1/2) = floor((2 * numerator + denominator) / (2 * denominator)).
  // BigInt's ~/ truncates toward zero, so a negative one needs a step down.
  final numerator = value.numerator * BigInt.two + value.denominator;
  final denominator = value.denominator * BigInt.two;
  final quotient = numerator ~/ denominator;
  return numerator.isNegative && numerator.remainder(denominator) != BigInt.zero
      ? quotient - BigInt.one
      : quotient;
}

/// Scales a converted expense's entered-currency shares into the group's
/// currency: each share times the ratio of the two amounts, rounded per
/// participant. Cloud works the ratio out in doubles from the amounts (or the
/// major-unit rate when there is no original amount); over whole amounts that
/// divide exactly, the exact ratio gives the same value, so it's kept exact
/// there.
Map<String, _Fraction> _convertedShares(
    Map<String, _Fraction> entered, Expense e) {
  final amount = e.amountCents;
  final originalAmount = e.originalAmountCents ?? amount;
  final _Fraction scale;
  if (originalAmount == 0) {
    // No usable amounts to divide: fall back to Cloud's stored rate.
    final rate = e.conversionRate ?? 0;
    final millionths = (rate * 1000000).round();
    scale = _Fraction.fraction(_big(millionths), _big(1000000));
  } else if (amount % originalAmount == 0) {
    // A whole-number ratio, exact: no rounding difference from Cloud's
    // float computation over the same two whole amounts.
    scale = _Fraction.integer(_big(amount ~/ originalAmount));
  } else {
    scale = _Fraction.fraction(_big(amount), _big(originalAmount));
  }
  return {
    for (final MapEntry(:key, :value) in entered.entries)
      key: _Fraction.integer(_roundHalfUp(value * scale)),
  };
}

/// Whether [e] was entered in another currency than its group's. Cloud tests
/// for an original currency and a rate; a cached expense may have only the
/// original amount, which says the same.
bool isConvertedExpense(Expense e) =>
    (e.originalCurrency?.isNotEmpty ?? false) &&
    (e.conversionRate != null || e.originalAmountCents != null);

/// Cloud's `computeExactSharesFromItems`: the exact shares of an itemized
/// expense worked out from its lines and how their leftover is shared, rather
/// than from the whole-exact amounts it stores per participant.
Map<String, _Fraction> _exactItemShares(Expense expense) {
  final amount = expense.amountCents;
  final items = expense.items;
  final remainder = expense.itemizedRemainder;
  // The people Cloud would spread leftover "Other" amounts across: everyone
  // named anywhere on the expense.
  final memberIds = <String>{
    for (final p in expense.paidFor) p.participantId,
    for (final p in expense.payers) p.participantId,
    for (final item in items)
      for (final p in item.paidFor) p.participantId,
    if (remainder != null)
      for (final p in remainder.paidFor) p.participantId,
  }.toList();

  final exact = <String, _Fraction>{};
  void accumulate(int lineAmount, String splitMode, List<ExpenseShare> paidFor) {
    if (paidFor.isEmpty || lineAmount == 0) return;
    final shares = _exactShares(amount: lineAmount, splitMode: splitMode, participants: paidFor);
    for (final MapEntry(:key, :value) in shares.entries) {
      exact[key] = (exact[key] ?? _Fraction.zero) + value;
    }
  }

  var distributed = 0;
  for (final item in items) {
    if (item.paidFor.isEmpty) continue;
    distributed += item.amountCents;
    accumulate(item.amountCents, item.splitModeWireValue, item.paidFor);
  }
  final filler = amount - distributed;
  if (filler != 0) {
    if (remainder?.allocationMode == 'PROPORTIONAL') {
      // Pro-rata over each participant's subtotal so far. Cloud refuses a
      // proportional leftover whose basis is invalid; a stored expense can't
      // have one, and dividing by zero here would not say anything useful.
      if (distributed != 0) {
        final subtotals = {...exact};
        for (final MapEntry(key: id, value: subtotal) in subtotals.entries) {
          if (subtotal.isZero) continue;
          final share = _Fraction.fraction(
            _big(filler) * subtotal.numerator,
            subtotal.denominator * _big(distributed),
          );
          if (share.isZero) continue;
          exact[id] = (exact[id] ?? _Fraction.zero) + share;
        }
      }
    } else {
      final paidFor = remainder != null && remainder.paidFor.isNotEmpty
          ? remainder.paidFor
          : [
              for (final id in memberIds) ExpenseShare(participantId: id, shares: 1),
            ];
      accumulate(filler, remainder?.splitMode.wireValue ?? 'EVENLY', paidFor);
    }
  }
  return exact;
}

class _LedgerShares {
  final Map<String, _Fraction> paid = {};
  final Map<String, _Fraction> paidFor = {};
}

/// Whether a line of an itemized expense carries everything Cloud needs to
/// work out its share: a split mode and the people it's split between. The
/// expense list sends only an item's id, title and amount.
bool _itemHasSplit(ExpenseItem item) =>
    item.paidFor.isNotEmpty && item.splitModeTag.isNotEmpty;

/// One expense's exact paid and owed shares in the group's currency, as
/// Cloud's `getExactExpenseShares(expense, 'LEDGER')` works them out.
///
/// A converted expense is the subtle part. Cloud stores its `amount` in the
/// group's currency and `originalAmount` in the entered one, and the payers'
/// and amount-split shares in the entered currency. Payers are converted to
/// the group's currency the way Cloud does it: through the ratio of the two
/// amounts (what the server actually stored) on the entered-currency shares,
/// rounded to whole cents participant by participant. An amount-split
/// `paidFor` is likewise taken from the entered-currency shares and scaled by
/// the same ratio, rounded per participant; an itemized one's stored cents are
/// weights, which are how Cloud splits the group amount. A percentage or
/// shares split needs no scaling, and is taken from the group's amount.
///
/// With items on a same-currency itemized expense, Cloud works the shares out
/// from the lines and the leftover instead of trusting the stored `paidFor`.
/// The expense list sends only each line's id, title and amount -- no split
/// and no people -- so a cached itemized expense can't be worked out that way
/// and uses its stored `paidFor` amounts on both sides. That is what Cloud
/// gets for an expense whose items are absent, i.e. its stored cents summed
/// participant by participant. The difference: with the lines present Cloud
/// rounds the shares once for the whole expense and ignores any per-expense
/// tie-break sealed into `paidFor`, while the cached expense sums those
/// stored amounts, which can differ by a cent when a split doesn't divide
/// evenly.
///
/// One payer always pays the whole expense, however the mode is named: Cloud
/// stores a single payer as an exact amount, and this app stores one as EVENLY
/// with a share of 1 (or its amount, on rows from before multi-payer
/// support). Reading a lone payer as the whole keeps both at the expense's
/// amount.
_LedgerShares _ledgerSharesOf(Expense e) {
  final crossCurrency = isConvertedExpense(e);
  final amount = e.amountCents;
  final originalAmount = e.originalAmountCents ?? amount;
  final primaryPayerId = e.payers.firstOrNull?.participantId;
  final payerMode = e.paidBySplitModeTag == 'ITEMIZED'
      ? 'BY_AMOUNT'
      : e.paidBySplitModeWireValue;
  final onePayer = e.payers.length <= 1;
  final enteredPayers = _exactShares(
    amount: crossCurrency ? originalAmount : amount,
    splitMode: onePayer ? 'BY_AMOUNT' : payerMode,
    participants: onePayer
        ? [
            ExpenseShare(
                participantId: e.payers.first.participantId,
                shares: crossCurrency ? originalAmount : amount),
          ]
        : e.payers,
  );

  var paid = crossCurrency
      ? _convertedShares(enteredPayers, e)
      : enteredPayers;
  if (!crossCurrency && !onePayer &&
      (e.paidBySplitMode == SplitMode.byAmount || e.paidBySplitModeTag == 'ITEMIZED')) {
    paid = _applyLiteralResidual(paid, amount, primaryPayerId);
  }

  Map<String, _Fraction> paidFor;
  // The expense list sends only each item's id, title and amount: no split
  // mode, participants or leftover. Those can't be worked out from the
  // lines, so only a complete set of lines is used, as Cloud does when it
  // has the items at all; a cached expense then uses the stored `paidFor`
  // amounts, which is what Cloud gets for an expense whose items are absent.
  final hasItems = e.isItemized && e.items.isNotEmpty && e.items.every(_itemHasSplit);
  if (hasItems && !crossCurrency) {
    paidFor = _exactItemShares(e);
  } else {
    // An itemized converted expense's stored amounts are entered-currency
    // weights, split across the group's amount in proportion. An
    // amount-split converted one's are entered-currency cents, scaled.
    final splitMode =
        e.isItemized && crossCurrency ? 'BY_SHARES' : e.splitModeWireValue;
    final byAmountConverted = crossCurrency && splitMode == 'BY_AMOUNT';
    paidFor = _exactShares(
      amount: byAmountConverted ? originalAmount : amount,
      splitMode: splitMode,
      participants: e.paidFor,
    );
    if (byAmountConverted) {
      paidFor = _convertedShares(paidFor, e);
    } else if (!crossCurrency && (splitMode == 'BY_AMOUNT' || e.isItemized)) {
      // Literal amounts (an itemized expense's stored cents included): any
      // difference from the expense's amount goes to the primary payer.
      paidFor = _applyLiteralResidual(paidFor, amount, primaryPayerId);
    }
  }

  return _LedgerShares()
    ..paid.addAll(paid)
    ..paidFor.addAll(paidFor);
}

/// Cloud's `getBalances`, up to distributing the cents: sums the exact shares
/// of every expense.
_LedgerShares _ledgerShares(Iterable<Expense> expenses) {
  final shares = _LedgerShares();
  for (final e in expenses) {
    final one = _ledgerSharesOf(e);
    for (final MapEntry(:key, :value) in one.paid.entries) {
      shares.paid[key] = (shares.paid[key] ?? _Fraction.zero) + value;
    }
    for (final MapEntry(:key, :value) in one.paidFor.entries) {
      shares.paidFor[key] = (shares.paidFor[key] ?? _Fraction.zero) + value;
    }
  }
  return shares;
}

class _Balances {
  final Map<String, int> paid;
  final Map<String, int> paidFor;
  final Map<String, int> total;

  const _Balances(this.paid, this.paidFor, this.total);
}

/// Cloud's `getBalances`: truncates both sides toward zero and distributes the
/// leftover cents once, over all expenses together, by the largest fractional
/// part with ties broken by participant id (`distributeRemainder`, seed 0).
_Balances _balancesOf(_LedgerShares shares, int totalAmount) {
  final paid = _distributeRemainder(shares.paid, totalAmount);
  final paidFor = _distributeRemainder(shares.paidFor, totalAmount);
  final ids = <String>{...shares.paid.keys, ...shares.paidFor.keys};
  final totals = <String, int>{
    for (final id in ids) id: (paid[id] ?? 0) - (paidFor[id] ?? 0),
  };
  return _Balances(paid, paidFor, totals);
}

/// Cloud's `distributeRemainder` with seed 0: the integer part toward zero,
/// then the difference from [amount] handed out a cent at a time, by
/// descending fractional part, ties by ascending participant id.
///
/// As in Cloud's, [amount] only says how big the difference is: when the
/// shares don't add up to the amount, the remainder order hands out (or takes
/// back) that difference too.
Map<String, int> _distributeRemainder(Map<String, _Fraction> exact, int amount) {
  final result = <String, int>{};
  if (exact.isEmpty) return result;
  final fracNumerator = <String, BigInt>{};
  final fracDenominator = <String, BigInt>{};
  var sumTruncated = 0;
  for (final MapEntry(:key, :value) in exact.entries) {
    final truncated = value.truncate();
    result[key] = truncated.toInt();
    sumTruncated += result[key]!;
    fracNumerator[key] = value.remainderAbs(truncated);
    fracDenominator[key] = value.denominator;
  }
  var remaining = amount - sumTruncated;
  if (remaining == 0) return result;

  // Largest fractional part first, ties by ascending id (Cloud's comparator:
  // `left = b.frac * a.den`, `right = a.frac * b.den`, and a negative result
  // puts `a` first).
  final order = exact.keys.toList()
    ..sort((a, b) {
      final left = fracNumerator[b]! * fracDenominator[a]!;
      final right = fracNumerator[a]! * fracDenominator[b]!;
      if (left != right) return left > right ? 1 : -1;
      return a.compareTo(b);
    });
  final step = remaining > 0 ? 1 : -1;
  remaining = remaining.abs();
  var i = 0;
  while (remaining > 0) {
    final id = order[i % order.length];
    result[id] = result[id]! + step;
    remaining -= 1;
    i += 1;
  }
  return result;
}
