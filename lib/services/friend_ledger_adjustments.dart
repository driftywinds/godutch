import '../api/spliit_client.dart';
import '../db/app_database.dart';
import '../models/expense.dart';
import '../models/group.dart';
import 'balance_calculator.dart';
import 'error_reporting.dart';

/// Brings a friend ledger's stored [Group.balanceAdjustments] up to date with
/// Cloud's own balances, from the expenses just read from the server.
///
/// A friend ledger's balance counts "split with friends" expenses that it
/// doesn't list among its expenses, so Cloud's figure (`fetchBalances`) can be
/// further from zero than the listed expenses alone. Storing that difference
/// per participant (see [friendLedgerAdjustment]) lets every screen add it to
/// what this phone computes from the expenses it has, so pending and offline
/// expenses keep counting.
///
/// Only for a friend ledger, and only from the list just refreshed: [fresh] is
/// what the server returned, not what the cache holds, so a stale list can't
/// make a wrong adjustment. A failure is reported but never thrown, and leaves
/// the previous adjustment in place: the refresh that called this must go on.
Future<void> refreshFriendLedgerAdjustment({
  required SpliitClient client,
  required AppDatabase db,
  required Group group,
  required List<Expense> fresh,
}) async {
  if (!group.isFriendLedger) return;
  try {
    final server = await client.fetchBalances(group.id);
    final ours = balanceTotals(fresh);
    await db.setBalanceAdjustments(group.id, friendLedgerAdjustment(server, ours));
  } catch (e, st) {
    ErrorReporter.instance
        .report(e, st, operation: 'Reading a friend ledger\'s balance');
  }
}
