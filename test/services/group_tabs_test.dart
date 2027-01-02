import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/services/group_tabs.dart';
import 'package:godutch/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('the default order is the web\'s: expenses, balances, activity, members, stats, budgets, tools, edit', () {
    expect(defaultGroupTabOrder.map((t) => t.name), [
      'expenses',
      'balances',
      'activity',
      'members',
      'stats',
      'budgets',
      'tools',
      'edit',
    ]);
    expect(resolveGroupTabOrder(null), defaultGroupTabOrder);
    expect(resolveGroupTabOrder(const []), defaultGroupTabOrder);
  });

  test('unknown ids are dropped, duplicates keep their first place, missing ones append in default order', () {
    expect(resolveGroupTabOrder(['wat', 'stats', 'expenses', 'stats', 'members']).map((t) => t.name), [
      'stats',
      'expenses',
      'members',
      'balances',
      'activity',
      'budgets',
      'tools',
      'edit',
    ]);
  });

  test('hidden ones are left out, but expenses and edit can never be hidden', () {
    expect(
      visibleGroupTabs(['stats', 'expenses', 'balances', 'edit'], hidden: ['stats', 'expenses', 'edit', 'bogus'])
          .map((t) => t.name),
      ['expenses', 'balances', 'edit', 'activity', 'members', 'budgets', 'tools'],
    );
  });

  test('members is left out on a friend ledger', () {
    expect(visibleGroupTabs(null, isFriendLedger: true).contains(GroupTab.members), isFalse);
    expect(visibleGroupTabs(null, isFriendLedger: true).first, GroupTab.expenses);
  });

  test('the bar takes the first four of the visible tabs that belong in it; the rest go to More', () {
    // Web default: the bar is expenses, balances, activity, members; stats,
    // budgets, tools, edit are the rest, and tools has no screen here.
    final normal = groupTabBar(null);
    expect(normal.bar, [GroupTab.expenses, GroupTab.balances, GroupTab.activity, GroupTab.members]);
    expect(normal.more, [GroupTab.stats]);
  });

  test('a friend ledger\'s bar has one fewer tab and stats takes the place', () {
    final friend = groupTabBar(null, isFriendLedger: true);
    expect(friend.bar, [GroupTab.expenses, GroupTab.balances, GroupTab.activity, GroupTab.stats]);
    expect(friend.more, isEmpty);
  });

  test('edit and budgets never take a bar place, even when the order puts them first', () {
    final reordered = groupTabBar(['edit', 'budgets', 'tools', 'stats', 'balances', 'activity', 'members', 'expenses']);
    expect(reordered.bar, [GroupTab.stats, GroupTab.balances, GroupTab.activity, GroupTab.members]);
    // Edit and budgets are reached from More, tools has nothing here; the
    // only other bar-eligible tab left is expenses, pushed to More's list.
    expect(reordered.more, [GroupTab.expenses]);
    expect(reordered.bar, isNot(contains(GroupTab.edit)));
    expect(reordered.bar, isNot(contains(GroupTab.budgets)));
  });

  test('a hidden tab doesn\'t leave a gap: the next visible tab moves up', () {
    final hiddenBalances = groupTabBar(null, hidden: ['balances']);
    expect(hiddenBalances.bar, [GroupTab.expenses, GroupTab.activity, GroupTab.members, GroupTab.stats]);
    expect(hiddenBalances.more, isEmpty);
  });

  test('the last known order survives on the phone for offline use, and is cleared on sign-out', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService();
    expect(await settings.groupTabs(), isNull);
    await settings.setGroupTabs(order: ['stats', 'expenses'], hidden: ['budgets']);
    final stored = await settings.groupTabs();
    expect(stored?.order, ['stats', 'expenses']);
    expect(stored?.hidden, ['budgets']);
    await settings.clearGroupTabs();
    expect(await settings.groupTabs(), isNull);
  });
}
