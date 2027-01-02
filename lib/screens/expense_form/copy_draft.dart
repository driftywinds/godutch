import '../../models/expense.dart';
import '../../models/group.dart';

/// A draft for "Make a copy": a new expense started from [source], the way
/// the web's copy opens its form prefilled from the one it copies.
///
/// Copied: the title, the amount (in the currency it was paid in, with its
/// conversion), the category, the split (by the mode it was saved in, with
/// the lines of an itemized expense and how their leftover is shared), the
/// payers, and the notes (when the cache knows them). Not copied: the
/// attachments, the repeat (the schedule), the id, the comments. The new
/// expense is dated [today] (the form's own default for a new expense).
///
/// People who have left the group can't be on a new expense (the service
/// refuses them), so the copy is made from the people who remain, keeping
/// what fits the mode:
/// - Evenly stays evenly among those who were on it and are still in the
///   group; nothing to tell the user.
/// - Shares keep each person's own weight as it was.
/// - Percentages are spread over the ones who remain, pro rata, to the
///   same total.
/// - Exact amounts, and the lines of an itemized expense (when they named
///   someone who left), can't be carried over: it becomes an even split
///   among those on the original who remain (or the whole group if none of
///   them is left), and [splitReset] says so, for the form to tell the
///   user.
/// - [payerChanged] says one person now pays it all because a payer left,
///   so the form can say who.
///
/// A settlement with someone who has left isn't copied ([copyable] false):
/// it would have to pay someone else or the same person twice.
({Expense draft, bool splitReset, bool payerChanged, bool copyable}) copyExpenseDraft(
  Expense source,
  Group group, {
  required DateTime today,
  String? localNotes,
  String? activeUserId,
}) {
  final present = {for (final p in group.participants) p.id};
  bool stays(String id) => present.contains(id);
  final keptPayers = [for (final p in source.payers) if (stays(p.participantId)) p];

  // A settlement: people on either side must all still be in the group.
  if (source.isSettlement) {
    final sides = {...source.payers.map((p) => p.participantId), ...source.paidFor.map((s) => s.participantId)};
    final copyable = sides.every(stays) && sides.isNotEmpty;
    return (
      copyable: copyable,
      splitReset: false,
      payerChanged: false,
      draft: _fresh(source, group, notes: localNotes ?? source.notes, date: today),
    );
  }

  // ---------------------------------------------------------------------
  // Payers.
  var paidByList = source.paidByList;
  var paidBySplitMode = source.paidBySplitMode;
  var paidBySplitModeTag = source.paidBySplitModeTag;
  var isMultiPayer = source.isMultiPayer;
  var paidBy = source.paidBy;
  var payerChanged = false;
  final enteredTotal = source.originalAmountCents ?? source.amountCents;
  if (keptPayers.length == source.payers.length) {
    // Nobody left: everything about who paid goes as it was.
  } else if (keptPayers.isEmpty) {
    // Everyone who paid has left: the active user, if in the group, else
    // the first participant.
    final who = activeUserId != null && stays(activeUserId)
        ? activeUserId
        : (group.participants.isNotEmpty ? group.participants.first.id : source.paidBy);
    payerChanged = who != source.paidBy || source.isMultiPayer;
    paidBy = who;
    paidByList = const [];
    isMultiPayer = false;
    paidBySplitMode = SplitMode.byAmount;
    paidBySplitModeTag = '';
  } else if (keptPayers.length == 1) {
    // One remains: they pay it all.
    paidBy = keptPayers.single.participantId;
    paidByList = const [];
    isMultiPayer = false;
    paidBySplitMode = SplitMode.byAmount;
    paidBySplitModeTag = '';
    payerChanged = true;
  } else {
    // Several remain: depend on how the payers' amounts were split.
    final mode = source.paidBySplitModeTag == 'ITEMIZED' ? SplitMode.byAmount : source.paidBySplitMode;
    if (mode == SplitMode.evenly || mode == SplitMode.byShares) {
      // Weights: kept as they were.
      paidByList = keptPayers;
    } else {
      // Amounts or percentages: spread over those who remain, pro rata, to
      // the same total (the entered total for a converted expense).
      final total = mode == SplitMode.byPercentage
          ? source.payers.fold<int>(0, (sum, p) => sum + p.shares)
          : enteredTotal;
      final spread = spreadProRata(amount: total.abs(), weights: {for (final p in keptPayers) p.participantId: p.shares});
      final sign = total < 0 ? -1 : 1;
      paidByList = [for (final p in keptPayers) ExpenseShare(participantId: p.participantId, shares: sign * (spread[p.participantId] ?? 0))];
    }
    paidBy = keptPayers.first.participantId;
    isMultiPayer = true;
    paidBySplitMode = mode;
    paidBySplitModeTag = source.paidBySplitModeTag;
  }

  // ---------------------------------------------------------------------
  // The split.
  final splitKept = [for (final s in source.paidFor) if (stays(s.participantId)) s];
  final splitChanged = splitKept.length != source.paidFor.length;
  var splitMode = source.splitMode;
  var splitModeTag = source.splitModeTag;
  var paidFor = source.paidFor;
  var splitReset = false;
  // An itemized expense whose lines the cache doesn't know (not read in
  // full) or whose lines named someone who left: the lines can't be carried.
  final itemLinesDropped = source.isItemized &&
      (source.items.isEmpty ||
          source.items.any((i) => i.paidFor.any((s) => !stays(s.participantId))));
  if (splitChanged || itemLinesDropped) {
    final people = splitKept.isNotEmpty
        ? [for (final s in splitKept) s.participantId]
        : [for (final p in group.participants) p.id];
    final even = [for (final id in people) ExpenseShare(participantId: id, shares: 100)];
    if (!itemLinesDropped && !source.isItemized && splitKept.isNotEmpty && source.splitMode == SplitMode.evenly) {
      // Evenly carries over: the same people who remain, still evenly.
      paidFor = even;
    } else if (!itemLinesDropped && !source.isItemized && splitKept.isNotEmpty && source.splitMode == SplitMode.byShares) {
      // Shares are weights: each person keeps their own.
      paidFor = splitKept;
    } else if (!itemLinesDropped && !source.isItemized && splitKept.isNotEmpty && source.splitMode == SplitMode.byPercentage) {
      // Percentages add up to the same total (10000 basis points).
      final total = source.paidFor.fold<int>(0, (sum, s) => sum + s.shares);
      final spread = spreadProRata(amount: total, weights: {for (final s in splitKept) s.participantId: s.shares});
      paidFor = [for (final s in splitKept) ExpenseShare(participantId: s.participantId, shares: spread[s.participantId] ?? 0)];
    } else {
      // Exact amounts, or lines with someone who left: everyone on the
      // original who is still here gets an equal share; the whole group if
      // none of them is.
      splitReset = true;
      splitMode = SplitMode.evenly;
      splitModeTag = '';
      paidFor = even;
    }
  }

  // If the payer isn't among those who remain on the split and the copy's
  // paidBy came out empty, fall back as above.
  if (paidBy.isEmpty) {
    paidBy = splitKept.isNotEmpty ? splitKept.first.participantId : (group.participants.isNotEmpty ? group.participants.first.id : source.paidBy);
    payerChanged = true;
  }

  final notes = localNotes ?? source.notes;
  return (
    copyable: true,
    splitReset: splitReset,
    payerChanged: payerChanged,
    draft: _fresh(
      source,
      group,
      notes: notes,
      date: today,
      paidBy: paidBy,
      paidByList: paidByList,
      paidBySplitMode: paidBySplitMode,
      paidBySplitModeTag: paidBySplitModeTag,
      isMultiPayer: isMultiPayer,
      paidFor: paidFor,
      splitMode: splitMode,
      splitModeTag: splitModeTag,
      // An even split has no lines.
      keepItems: !splitReset,
    ),
  );
}

/// [source] as a new expense: everything a copy keeps, with [date] (today).
Expense _fresh(
  Expense source,
  Group group, {
  required String notes,
  required DateTime date,
  String? paidBy,
  List<ExpenseShare>? paidByList,
  SplitMode? paidBySplitMode,
  String? paidBySplitModeTag,
  bool? isMultiPayer,
  List<ExpenseShare>? paidFor,
  SplitMode? splitMode,
  String? splitModeTag,
  bool keepItems = true,
}) =>
    Expense(
      id: '',
      groupId: group.id,
      title: source.title,
      amountCents: source.amountCents,
      paidBy: paidBy ?? source.paidBy,
      paidFor: paidFor ?? source.paidFor,
      splitMode: splitMode ?? source.splitMode,
      splitModeTag: splitModeTag ?? source.splitModeTag,
      paidByList: paidByList ?? source.paidByList,
      paidBySplitMode: paidBySplitMode ?? source.paidBySplitMode,
      paidBySplitModeTag: paidBySplitModeTag ?? source.paidBySplitModeTag,
      isMultiPayer: isMultiPayer ?? source.isMultiPayer,
      category: source.category,
      categoryId: source.categoryId,
      notes: notes,
      isSettlement: source.isSettlement,
      items: keepItems ? source.items : const [],
      itemizedRemainder: keepItems ? source.itemizedRemainder : null,
      date: date,
      originalAmountCents: source.originalAmountCents,
      originalCurrency: source.originalCurrency,
      conversionRate: source.conversionRate,
      conversionSource: source.conversionSource,
      instant: null,
      timeZone: null,
      recurrence: null,
      recurrenceRule: RecurrenceRule.none,
    );

/// [amount] spread over [weights] in proportion to them, adding up to it
/// exactly (largest remainder). Zero weights get nothing. The sign of
/// [amount] is kept on each share.
Map<String, int> spreadProRata({required int amount, required Map<String, int> weights}) {
  final result = <String, int>{for (final id in weights.keys) id: 0};
  // Income has negative amounts: spread the absolute values and put the
  // sign back at the end.
  final total = weights.values.fold<int>(0, (a, b) => a + b.abs());
  if (total <= 0) return result;
  final sign = amount < 0 ? -1 : 1;
  final magnitude = amount.abs();
  final raw = {for (final e in weights.entries) e.key: magnitude * e.value.abs() / total};
  final floored = {for (final e in raw.entries) e.key: e.value.floor()};
  var remaining = magnitude - floored.values.fold<int>(0, (a, b) => a + b);
  final order = raw.keys.toList()
    ..sort((a, b) {
      final byRemainder = (raw[b]! - floored[b]!).compareTo(raw[a]! - floored[a]!);
      return byRemainder != 0 ? byRemainder : a.compareTo(b);
    });
  final owed = Map<String, int>.from(floored);
  var i = 0;
  while (remaining > 0) {
    final id = order[i % order.length];
    owed[id] = owed[id]! + 1;
    remaining--;
    i++;
  }
  for (final id in owed.keys) {
    result[id] = sign * owed[id]!;
  }
  return result;
}
