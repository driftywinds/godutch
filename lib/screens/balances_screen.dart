import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api/spliit_client.dart';
import '../db/app_database.dart';
import '../l10n/context_l10n.dart';
import '../models/balance.dart';
import '../models/expense.dart';
import '../models/group.dart';
import '../services/balance_calculator.dart';
import '../services/friend_ledger_adjustments.dart';
import '../services/participant_names.dart';
import '../sync/outbox.dart';
import '../utils/money.dart';
import '../widgets/money.dart';
import '../widgets/group_monogram.dart';
import '../widgets/grouped_section.dart';
import '../widgets/hero_card.dart';
import '../widgets/label_and_value.dart';
import 'expense_screen.dart';
import '../services/error_reporting.dart';
import '../widgets/empty_state.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../theme.dart';
import '../widgets/bottom_inset.dart';
import '../widgets/participant_colors.dart';
import '../widgets/text_scaled.dart';

/// Who-owes-whom for the group, plus one-tap "mark as paid" for the
/// suggested payments -- mirrors the web app's Balances tab.
///
/// Balances are computed entirely from the local cache, via a live
/// [AppDatabase.watchExpensesForGroup] stream (issue #47) rather than an
/// imperative reload, so this works offline, already reflects any
/// not-yet-synced pending expenses, and picks up any change -- a
/// settlement recorded here, an expense added/edited/synced elsewhere in
/// the app -- the moment it's written, with no reload wiring of its own
/// needed. "Mark as paid" opens ExpenseScreen pre-filled with the
/// suggested settlement (amount, "this is a settlement" checked,
/// payer/payee, a "<payer> paid <payee>" title) rather than recording it
/// directly (issue #22) -- matching the web/iOS apps' own settle-up
/// flow, and letting the amount be edited down for a partial payment.
/// From there it's a completely normal add: a pending expense written
/// locally first, queued for the outbox if there's no connectivity right
/// now.
class BalancesScreen extends StatefulWidget {
  final SpliitClient client;
  final AppDatabase db;
  final Outbox outbox;
  final Group group;

  /// When true, renders just the balances content with no [Scaffold]/
  /// [AppBar] of its own -- for embedding as a tab body inside
  /// GroupScreen's own bottom-navigation Scaffold (issue #38), which
  /// supplies the persistent title bar all four tabs now share. `false`
  /// (the default) keeps this screen's original standalone
  /// pushed-full-screen behavior, still used by anything that hasn't
  /// been converted to a tab.
  final bool embedded;

  /// Who "you" are in this group, or null for Nobody / not picked yet --
  /// resolved by GroupScreen (see resolveActiveParticipant).
  final String? activeUserId;

  /// Opens the "Who are you?" picker from the You section (issue #99).
  /// Null hides the row's tap target (e.g. a standalone screen).
  final VoidCallback? onPickActiveUser;

  const BalancesScreen({
    super.key,
    required this.client,
    required this.db,
    required this.outbox,
    required this.group,
    this.embedded = false,
    this.activeUserId,
    this.onPickActiveUser,
  });

  @override
  State<BalancesScreen> createState() => _BalancesScreenState();
}

class _BalancesScreenState extends State<BalancesScreen> {
  late final Stream<List<ExpenseRow>> _expensesStream;
  String? _settlingKey;

  /// Everyone who appears on the group's expenses, including people who have
  /// left (their names come from the expenses' `formerParticipants`).
  Map<String, String> _names = {};

  /// Ids of people on the expenses who are no longer in the group.
  Set<String> _left = const {};

  @override
  void initState() {
    super.initState();
    _expensesStream = widget.db.watchExpensesForGroup(widget.group.id);
  }

  void _indexNames(List<Expense> expenses) {
    _names = participantNames(widget.group, expenses);
    final present = {for (final p in widget.group.participants) p.id};
    _left = {
      for (final e in expenses)
        for (final p in e.paidByList.isEmpty
            ? [ExpenseShare(participantId: e.paidBy, shares: 0)]
            : e.paidByList)
          p.participantId,
      for (final e in expenses)
        for (final p in e.paidFor) p.participantId,
      for (final e in expenses)
        for (final p in e.formerParticipants) p.id,
    }.difference(present);
  }

  String _name(String participantId) =>
      participantName(_names, participantId, context.l10n.balancesFormerMember);

  /// Opens ExpenseScreen pre-filled with [s], rather than recording it
  /// directly, so the user can see/edit the amount (a partial payment)
  /// and everything else before it's actually saved -- see the class doc
  /// comment and issue #22.
  Future<void> _openSettleUp(Settlement s) async {
    final key = '${s.fromId}->${s.toId}';
    final draft = Expense(
      // Discarded -- ExpenseScreen's _saveNew always mints its own fresh
      // id on save, this is never read.
      id: '',
      groupId: widget.group.id,
      title: context.l10n.balancesPaidTitle(_name(s.fromId), _name(s.toId)),
      amountCents: s.amountCents,
      paidBy: s.fromId,
      paidFor: [ExpenseShare(participantId: s.toId, shares: 1)],
      splitMode: SplitMode.evenly,
      date: DateTime.now(),
      isSettlement: true,
      // The form knows only the group's own people; the payment names one
      // who has left too.
      formerParticipants: [
        for (final id in [s.fromId, s.toId])
          if (_left.contains(id)) Participant(id: id, name: _names[id] ?? ''),
      ],
    );

    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ExpenseScreen(
          client: widget.client,
          db: widget.db,
          outbox: widget.outbox,
          group: widget.group,
          initialDraft: draft,
          activeUserId: widget.activeUserId,
        ),
      ),
    );
    if (saved != true || !mounted) return;

    setState(() => _settlingKey = key);
    // Best-effort immediate sync, same pattern as adding a regular
    // expense -- if we're offline this just leaves it pending, which is
    // fine since the live balance recompute (via [_expensesStream])
    // still counts pending rows. But note what Outbox.flush() does on
    // *success*: it deletes the local pending row outright and relies on
    // the caller doing a live re-fetch afterward to bring it back as a
    // normal synced row (see outbox.dart) -- without the follow-up
    // fetchExpenses/replaceServerExpenses below, a successfully-synced
    // settlement would briefly vanish from the balance math (the pending
    // row gone, the synced one not yet cached) instead of just clearing
    // the debt it was meant to clear.
    final synced = await widget.outbox.flush();
    if (synced > 0) {
      try {
        final generation = widget.db.expensesGeneration(widget.group.id);
        final fresh = await widget.client.fetchExpenses(widget.group.id);
        final applied = await widget.db.replaceServerExpenses(widget.group.id, fresh,
            fetchedAtGeneration: generation);
        // A friend ledger's balance also counts expenses split across several
        // friends, which it doesn't list: refresh Cloud's adjustment from
        // this list, as a group refresh does.
        if (applied && widget.group.isFriendLedger) {
          await refreshFriendLedgerAdjustment(
              client: widget.client, db: widget.db, group: widget.group, fresh: fresh);
        }
      } catch (e, st) {
        // Synced but the follow-up refresh failed -- rare (would need
        // the server to accept the write yet the very next request to
        // fail), and nothing to do about it here; the next visit to
        // GroupScreen's own refresh will reconcile it. Logged if it's
        // anything but a connection problem (#119 review).
        ErrorReporter.instance
            .report(e, st, operation: 'Refreshing after settling up in ${widget.group.id}');
      }
    }
    if (!mounted) return;
    setState(() => _settlingKey = null);
    // No explicit reload and no onExpenseChanged callback to
    // GroupScreen needed (issue #47) -- every write above went through
    // AppDatabase, so [_expensesStream] here (and GroupScreen's own
    // watchExpensesForGroup subscription) already reflect it.
  }

  /// The active user's own position, above everyone's (issue #99), like
  /// spliit-ios's BalancesView "You" section: which way the money goes
  /// and how much, then a row saying who "you" are that opens the
  /// picker. Unpicked, only that row shows, with a line on why to pick.
  Widget _youSection(BuildContext context, List<Balance> balances) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final you = widget.group.participants
        .where((p) => p.id == widget.activeUserId)
        .firstOrNull;
    final net = balances
            .where((b) => b.participantId == you?.id)
            .firstOrNull
            ?.netCents ??
        0;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (you != null)
        HeroCard(
          label: net > 0
              ? l10n.balancesYouAreOwed
              : net < 0
                  ? l10n.balancesYouOwe
                  : l10n.balancesYouSettled,
          // Unsigned: the line above already says which way.
          amount: formatMoney(net.abs(), widget.group.currency,
              decimalDigits: widget.group.decimalDigits, locale: context.appLocale),
          margin: const EdgeInsets.fromLTRB(
              GroupedSection.inset, 0, GroupedSection.inset, 12),
        ),
      GroupedSection(
      footer: you == null ? l10n.balancesYouHint : null,
      children: [
        // One row in the title, not a trailing widget: a trailing
        // Text is unconstrained, and a long name at large text took
        // the whole tile (#101 review). Here the name gets what's
        // left beside the label and wraps.
        ListTile(
          title: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.balancesYouLabel,
                  style: TextStyle(color: theme.colorScheme.primary)),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  you?.name ?? l10n.balancesYouNobody,
                  textAlign: TextAlign.end,
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
          trailing: widget.onPickActiveUser == null
              ? null
              : Icon(Icons.unfold_more, size: 20, color: GroupedRow.chevronColor(context)),
          onTap: widget.onPickActiveUser,
        ),
      ],
    ),
    ]);
  }

  /// Whether [s] is the active user's: they pay or receive it.
  bool _isMine(Settlement s) =>
      widget.activeUserId != null && (s.fromId == widget.activeUserId || s.toId == widget.activeUserId);

  /// Who pays whom, and the button that records it (unless the group is
  /// read-only: archived, or to be deleted). The web's wording: "You pay
  /// Bea $12.00" and "Ana pays you $8.00" for the active user's, "Ana
  /// pays Bea $5.00" for the others, the amount in the middle.
  Widget _settlement(BuildContext context, Settlement s, {required bool mine}) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = participantColors(widget.group.participants, widget.activeUserId);
    Widget person(String id) => Monogram(
        name: _name(id), color: colors[id] ?? monogramPalette.first, radius: 16);
    final settling = _settlingKey == '${s.fromId}->${s.toId}';
    final amount = formatMoney(s.amountCents, widget.group.currency,
        decimalDigits: widget.group.decimalDigits, locale: context.appLocale);
    final me = widget.activeUserId;
    final String sentence;
    if (me == null) {
      sentence = l10n.balancesPays(_name(s.fromId), _name(s.toId), amount);
    } else if (s.fromId == me) {
      sentence = l10n.balancesYouPay(_name(s.toId), amount);
    } else if (s.toId == me) {
      sentence = l10n.balancesPaysYou(_name(s.fromId), amount);
    } else {
      sentence = l10n.balancesPays(_name(s.fromId), _name(s.toId), amount);
    }
    final canPay = !widget.group.isReadOnly;
    final style = mine
        ? theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600)
        : theme.textTheme.bodyMedium?.copyWith(color: SpliitColors.of(context).secondaryContent);
    // The button says just "Mark as paid" as the web's does; a screen reader
    // hears the payment it records.
    final spokenLabel = l10n.balancesMarkAsPaidLabel(
        l10n.balancesPays(_name(s.fromId), _name(s.toId), amount));
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          person(s.fromId),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Icon(Icons.arrow_forward,
                size: 16, color: SpliitColors.of(context).secondaryContent),
          ),
          person(s.toId),
          const SizedBox(width: 12),
          Expanded(child: Text(sentence, style: style)),
        ]),
        if (canPay) ...[
          const SizedBox(height: 12),
          Semantics(
            label: spokenLabel,
            excludeSemantics: true,
            button: true,
            onTap: settling ? null : () => _openSettleUp(s),
            child: FilledButton.tonal(
              style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
              onPressed: settling ? null : () => _openSettleUp(s),
              child: settling
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(l10n.balancesMarkAsPaid,
                      textAlign: TextAlign.center),
            ),
          ),
        ],
      ]),
    );
  }

  /// A line at the top of the Suggested payments card: "You're all settled
  /// up." when the active user has nothing to pay or receive, "Everyone is
  /// settled up." when nobody owes anything.
  Widget _settledUpRow(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        child: Text(text,
            style: Theme.of(context)
                .textTheme
                .bodyLarge
                ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );

  /// A balance in words, as the web's Balances list reads it: "gets back
  /// $12.00", "owes $5.00" or "settled up", under the person's name; the
  /// share bar stays underneath.
  Widget? _balanceWords(BuildContext context, Balance b, int largest, SpliitColors money) {
    final l10n = context.l10n;
    final left = _left.contains(b.participantId);
    final amount = formatMoney(b.netCents.abs(), widget.group.currency,
        decimalDigits: widget.group.decimalDigits, locale: context.appLocale);
    final theme = Theme.of(context);
    final bar = largest == 0
        ? null
        : ShareBar(
            value: b.netCents.abs() / largest,
            color: b.netCents < 0 ? money.moneyNegative : money.moneyPositive,
          );
    final words = b.netCents > 0
        ? l10n.balancesGetsBack(amount)
        : b.netCents < 0
            ? l10n.balancesOwesAmount(amount)
            : l10n.balancesSettledUp;
    return Padding(
      padding: EdgeInsetsDirectional.only(start: context.textScaled(24) + 16, top: 2, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(words,
                  style: theme.textTheme.bodySmall?.copyWith(
                      color: b.netCents > 0
                          ? money.moneyPositive
                          : b.netCents < 0
                              ? money.moneyNegative
                              : theme.colorScheme.onSurfaceVariant)),
              if (left)
                Text(l10n.balancesLeftTheGroup, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
          if (bar != null) ...[const SizedBox(height: 6), bar],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ExpenseRow>>(
      stream: _expensesStream,
      builder: (context, snapshot) {
        final rows = snapshot.data;
        final Widget body;
        if (rows == null) {
          body = const Center(child: CircularProgressIndicator());
        } else {
          final expenses = rows.map(widget.db.rowToExpense).toList();
          _indexNames(expenses);
          // Everyone the group knows plus anyone who still appears on its
          // expenses (Cloud leaves people who left out of `participants`), and
          // for a friend ledger Cloud's adjustment for expenses it doesn't
          // list. This is the same total every other screen shows.
          final totals = groupBalanceTotals(widget.group, expenses);
          final ids = <String>[
            for (final p in widget.group.participants) p.id,
            ...totals.keys.where((id) => !_left.contains(id)),
          ];
          final balances = [
            for (final id in {...ids, ...totals.keys})
              if (!_left.contains(id) || (totals[id] ?? 0) != 0)
                Balance(participantId: id, netCents: totals[id] ?? 0),
          ];
          final settlements = suggestSettlements(balances);
          // The web's order: the suggested payments first, the active
          // user's own first among them, then everyone's balance.
          final mine = [for (final s in settlements) if (_isMine(s)) s];
          final others = [for (final s in settlements) if (!_isMine(s)) s];
          final activeInGroup = widget.group.participants.any((p) => p.id == widget.activeUserId);
          final hasExpenses = expenses.isNotEmpty;
          // Nobody owes anything, once the group's expenses are counted.
          final settledUp = settlements.isEmpty && hasExpenses;
          body = RefreshIndicator(
            // The list is already always current (it's fed by a live db
            // stream) -- there's nothing to actually re-fetch here, but
            // the pull-to-refresh gesture is kept as a harmless no-op
            // rather than removing an affordance users expect on a
            // scrollable list (issue #47).
            onRefresh: () async {},
            child: GroupedScrollClip(
        child: ListView(
              padding: withBottomInset(context, const EdgeInsets.only(top: 16)),
              children: [
                _youSection(context, balances),
                if (settledUp || settlements.isNotEmpty)
                  GroupedSection(
                    caption: context.l10n.balancesSuggestedSettlements,
                    footer: settlements.isNotEmpty && !widget.group.isReadOnly
                        ? context.l10n.balancesMarkAsPaidExplainer
                        : null,
                    children: [
                      if (settledUp) _settledUpRow(context, context.l10n.balancesEveryoneSettled),
                      if (settlements.isNotEmpty) ...[
                        // The active user's own payments first; when none of
                        // theirs is among them, say they're all settled up in
                        // the same place.
                        // The card draws the dividers between its children.
                        if (mine.isNotEmpty)
                          for (final s in mine) _settlement(context, s, mine: true)
                        else if (activeInGroup)
                          _settledUpRow(context, context.l10n.balancesYouAllSettled),
                        for (final (i, s) in others.indexed)
                          if (i == 0 && activeInGroup)
                            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                                child: Semantics(
                                  header: true,
                                  child: Text(context.l10n.balancesOtherPayments,
                                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                          fontWeight: FontWeight.w700,
                                          color: SpliitColors.of(context).secondaryContent)),
                                ),
                              ),
                              _settlement(context, s, mine: false),
                            ])
                          else
                            _settlement(context, s, mine: false),
                      ],
                    ],
                  ),
                if (balances.isNotEmpty)
                  LayoutBuilder(builder: (context, constraints) {
                    String amount(int cents) => formatMoney(cents, widget.group.currency,
                        decimalDigits: widget.group.decimalDigits, locale: context.appLocale);
                    final colors = participantColors(
                        [
                          ...widget.group.participants,
                          for (final id in _left) Participant(id: id, name: _names[id] ?? ''),
                        ],
                        widget.activeUserId);
                    final money = SpliitColors.of(context);
                    final largest = [for (final b in balances) b.netCents.abs()].fold(0, math.max);
                    // Every balance under its name, at the end, or none, as
                    // Paid for's (#296): a trailing squeezed the name. Measured
                    // once for the whole list.
                    final under = valuesGoUnder(
                        row: constraints.maxWidth - 4 * GroupedSection.inset,
                        label: context.textScaled(24) + 16,
                        widest: 16 +
                            [for (final x in balances) measuredTextWidth(context, amount(x.netCents), Money.styleOf(context))]
                                .fold(0.0, math.max));
                    return GroupedSection(
                      caption: context.l10n.balancesTitle,
                      footer: context.l10n.balancesExplainer,
                      // Past the monogram, under the name, as Paid for's (#306).
                      dividerIndent: 56,
                      children: [
                        for (final b in balances)
                          GroupedRow(
                            title: MonogramLabel(
                                monogram: Monogram(
                                    name: _name(b.participantId),
                                    color: colors[b.participantId] ?? monogramPalette.first,
                                    radius: 12),
                                name: Text(b.participantId == widget.activeUserId
                                    ? context.l10n.expenseDetailsYou(_name(b.participantId))
                                    : _name(b.participantId))),
                            value: Money(amount(b.netCents), sign: MoneySign.ofBalance(b.netCents)),
                            valueUnder: under,
                            subtitle: _balanceWords(context, b, largest, money),
                          ),
                      ],
                    );
                  }),
                if (hasBalanceAdjustments(widget.group))
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                        GroupedSection.inset, 0, GroupedSection.inset, 12),
                    child: Text(
                      context.l10n.balancesFriendSharedNote,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ),
                if (balances.isEmpty)
                  EmptyState(icon: LucideIcons.scale, title: context.l10n.commonNoExpensesYet),
              ],
            )),
          );
        }
        if (widget.embedded) return body;
        return Scaffold(appBar: AppBar(title: Text(context.l10n.balancesTitle)), body: body);
      },
    );
  }
}
