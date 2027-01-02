/// The account's group tabs, as Spliit Cloud's preferences name them: the
/// order it keeps is the default below, and the group screen shows its first
/// four in the bottom bar, the rest in "More".
enum GroupTab {
  expenses,
  balances,
  activity,
  members,
  stats,
  budgets,
  tools,
  edit;

  static GroupTab? fromId(String id) {
    for (final tab in values) {
      if (tab.name == id) return tab;
    }
    return null;
  }
}

/// The order when the account has none of its own.
const defaultGroupTabOrder = <GroupTab>[
  GroupTab.expenses,
  GroupTab.balances,
  GroupTab.activity,
  GroupTab.members,
  GroupTab.stats,
  GroupTab.budgets,
  GroupTab.tools,
  GroupTab.edit,
];

/// What the account may hide: Expenses is the landing tab and Settings is the
/// member-accessible way to export, so those two stay.
const hideableGroupTabs = <GroupTab>{
  GroupTab.balances,
  GroupTab.activity,
  GroupTab.members,
  GroupTab.stats,
  GroupTab.budgets,
  GroupTab.tools,
};

/// The tabs that can sit in the bottom bar: Settings is always pushed from
/// "More" and Tools has no screen here, so both stay out of it.
const barGroupTabs = <GroupTab>{
  GroupTab.expenses,
  GroupTab.balances,
  GroupTab.activity,
  GroupTab.members,
  GroupTab.stats,
};

/// Merges the stored [order] with the default one: unknown ids are dropped,
/// duplicates keep their first place, and tabs missing from [order] are
/// appended in default order. Null or empty is the default order.
List<GroupTab> resolveGroupTabOrder(Iterable<String>? order) {
  final seen = <GroupTab>{};
  final resolved = <GroupTab>[];
  for (final id in order ?? const <String>[]) {
    final tab = GroupTab.fromId(id);
    if (tab != null && seen.add(tab)) resolved.add(tab);
  }
  for (final tab in defaultGroupTabOrder) {
    if (seen.add(tab)) resolved.add(tab);
  }
  return resolved;
}

/// The tabs the account sees in a group: [order] as stored, those it
/// [hidden] left out (Expenses and Settings can't be hidden), and Members left
/// out of a friend ledger, which is always just the two of you.
List<GroupTab> visibleGroupTabs(
  Iterable<String>? order, {
  Iterable<String>? hidden,
  bool isFriendLedger = false,
}) {
  final hiddenTabs = {
    for (final id in hidden ?? const <String>[])
      if (GroupTab.fromId(id) case final tab? when hideableGroupTabs.contains(tab)) tab,
  };
  return [
    for (final tab in resolveGroupTabOrder(order))
      if (!hiddenTabs.contains(tab) && !(tab == GroupTab.members && isFriendLedger)) tab,
  ];
}

/// The bar's four places: the first four of [visibleGroupTabs] that belong in
/// the bar, so a hidden tab doesn't leave a gap, followed by the tabs that
/// didn't fit, for "More".
({List<GroupTab> bar, List<GroupTab> more}) groupTabBar(
  Iterable<String>? order, {
  Iterable<String>? hidden,
  bool isFriendLedger = false,
}) {
  final bar = <GroupTab>[];
  final more = <GroupTab>[];
  for (final tab in visibleGroupTabs(order, hidden: hidden, isFriendLedger: isFriendLedger)) {
    if (!barGroupTabs.contains(tab)) continue;
    if (bar.length < 4) {
      bar.add(tab);
    } else {
      more.add(tab);
    }
  }
  return (bar: bar, more: more);
}
