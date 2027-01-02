import 'dart:async';

import 'package:flutter/material.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:share_plus/share_plus.dart';

import '../api/spliit_client.dart';
import '../db/app_database.dart';
import '../l10n/context_l10n.dart';
import '../models/activity.dart';
import '../models/category.dart';
import '../models/expense.dart';
import '../models/group.dart';
import '../models/group_organization.dart';
import '../services/active_user.dart';
import '../services/category_store.dart';
import '../services/group_invites.dart';
import '../services/group_tabs.dart';
import '../services/exchange_rates.dart';
import '../services/settings_service.dart';
import '../services/balance_calculator.dart';
import '../services/friend_ledger_adjustments.dart';
import '../services/stats_calculator.dart';
import '../sync/outbox.dart';
import '../utils/date_format.dart';
import '../utils/money.dart';
import '../widgets/hero_card.dart';
import '../widgets/expense_list.dart';
import '../widgets/bottom_inset.dart';
import 'expense_details_sheet.dart';
import 'expense_search_screen.dart';
import 'expense_screen.dart';
import 'activity_screen.dart';
import 'balances_screen.dart';
import 'budgets_screen.dart';
import 'group_settings_screen.dart';
import 'members_screen.dart';
import 'stats_screen.dart';
import '../services/notifications/background.dart';
import '../widgets/api_error_text.dart';
import '../widgets/error_message.dart';
import '../services/error_reporting.dart';
import '../services/receipt_cache.dart';
import '../services/receipt_downloader.dart';
import '../widgets/receipt_download_indicator.dart';
import '../widgets/empty_state.dart';
import '../widgets/group_monogram.dart';
import '../widgets/grouped_section.dart';
import '../widgets/scrolling_title.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../app_name.dart';
import '../widgets/top_bar_buttons.dart';
import '../widgets/active_user_sheet.dart';
import '../widgets/invite_link_sheet.dart';
import '../widgets/notice_banner.dart';

/// A single group's expenses, offline-first -- reached by pushing on top
/// of GroupListScreen (the app's actual root; see main.dart and
/// decisions/multi-group-design.md), which is what gives this screen a
/// normal, always-valid back arrow back to the list.
///
/// On load, shows whatever's cached locally immediately, then tries a live
/// fetch in the background and replaces the cache on success. Pending
/// (offline-added, not yet synced) expenses always show regardless of
/// connectivity, badged as unsynced, since they're never touched by the
/// server-fetch overwrite -- see AppDatabase.replaceServerExpenses.
class GroupScreen extends StatefulWidget {
  final SpliitClient client;
  final AppDatabase db;
  final Outbox outbox;
  final String groupId;

  /// The expense to show once the group is here: what a tapped
  /// notification was about.
  final String? initialExpenseId;

  /// Has the group's screen open [expenseId], when it's the one in front.
  /// False when it isn't: covered by a form, say, which mustn't be closed.
  static bool openIn(String groupId, String? expenseId) {
    for (final state in _GroupScreenState._open) {
      if (state.widget.groupId == groupId &&
          (ModalRoute.of(state.context)?.isCurrent ?? false)) {
        state._showFromNotification(expenseId);
        return true;
      }
    }
    return false;
  }

  /// Opens the system share sheet for a group's link (issue #3); tests
  /// inject a recorder instead of the platform plugin.
  final Future<void> Function(Uri link, String? subject) shareLink;

  /// The platform's connectivity changes; tests inject their own.
  final Stream<List<ConnectivityResult>>? connectivityChanges;

  const GroupScreen({
    super.key,
    required this.client,
    required this.db,
    required this.outbox,
    required this.groupId,
    this.initialExpenseId,
    this.shareLink = shareWithSystemSheet,
    @visibleForTesting this.connectivityChanges,
  });

  @override
  State<GroupScreen> createState() => _GroupScreenState();
}

class _GroupScreenState extends State<GroupScreen> with WidgetsBindingObserver {
  /// The group screens there are, for [GroupScreen.openIn].
  static final _open = <_GroupScreenState>{};

  /// An expense to show as soon as there's a group to show it in.
  late String? _pendingExpenseId = widget.initialExpenseId;

  void _showFromNotification(String? expenseId) {
    // It's news: what's cached may not have it yet.
    unawaited(_syncThenRefresh());
    if (expenseId == null) return;
    _pendingExpenseId = expenseId;
    _showPendingExpense();
  }

  void _showPendingExpense() {
    final id = _pendingExpenseId;
    if (id == null || _group == null) return;
    _pendingExpenseId = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_showExpense(id, fetchIfMissing: true));
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  final _settings = SettingsService();

  Group? _group;
  List<Expense> _expenses = [];
  bool _loading = true;
  String? _error;
  String? _errorDiagnostics;
  String? _activeUserId;

  // Live db subscriptions (issue #47) -- replace the old imperative
  // "write, then explicitly re-query" pattern: once subscribed here,
  // every local write anywhere (a live refresh's replaceServerExpenses/
  // cacheGroup, an offline insertPending, a sync-failure retry/delete,
  // GroupSettingsScreen's own save...) shows up automatically, without
  // this screen needing to know which specific write just happened or
  // remembering to reload after each one.
  StreamSubscription<Group?>? _groupSub;
  StreamSubscription<List<ExpenseRow>>? _expensesSub;

  /// Cancelled with the screen: left running, reconnecting after the
  /// group was closed synced and refreshed a screen that was gone.
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  // Which tab is showing: one of the account's visible tabs. Expenses is
  // where the screen opens and where Back returns before it leaves the group.
  GroupTab _tab = GroupTab.expenses;

  // The account's stored tab order and hidden tabs, as last read from Cloud
  // (this device keeps the last answer, so the bar doesn't change offline or
  // when a group opens).
  List<String>? _tabOrder;
  List<String>? _hiddenTabs;

  // The server's list as last read, or Spliit's seeded one until this
  // device has read it (#132), so the list shows real category icons
  // (issue #28) offline too. An id in neither still gets the fallback
  // banknote glyph (see categoryIconData's own default).
  List<Category> _categories = cloudCategories;
  StreamSubscription<List<Category>>? _categoriesSub;

  /// The next auto refresh (#301), while the app is in the foreground.
  Timer? _autoRefreshTimer;
  bool _inForeground = true;

  /// The sync running: what's waiting sent, then the group refreshed if
  /// asked or due. One at a time (PR #308 review): every trigger joins it,
  /// so overlapping ones don't each read the whole list, nor write their
  /// answers to the cache out of order.
  Future<void>? _syncRun;

  /// Any trigger while a sync ran: one more pass once that one's done,
  /// as its own `always` asked (true wins). Null when none came. A
  /// reconnect too: what the running one tried to send may have gone out
  /// before the network was back, and failed.
  bool? _syncAgain;

  @override
  void initState() {
    super.initState();
    _open.add(this);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadTabPreferences());
    _groupSub = widget.db.watchCachedGroup(widget.groupId).listen((group) {
      if (!mounted) return;
      setState(() => _group = group);
      _showPendingExpense();
      // Participants (or which one's remembered as "you") may have
      // changed along with the group -- re-resolve on every emission,
      // same as the old code did after both the initial cache load and
      // every live refresh.
      _resolveActiveUser();
    });
    _expensesSub = widget.db.watchExpensesForGroup(widget.groupId).listen((rows) {
      if (!mounted) return;
      setState(() => _expenses = rows.map(widget.db.rowToExpense).toList());
    });
    _categoriesSub = CategoryStore.of(widget.db).watch(widget.client).listen((cats) {
      if (mounted) setState(() => _categories = cats);
    });
    // Only when it's due (#301): opening a group refreshed a moment ago,
    // after a look at another or at the settings, doesn't again. Opened for
    // something new, always.
    _sync(always: widget.initialExpenseId != null);
    // Guarded: connectivity_plus's platform channel isn't set up in every
    // environment (widget tests being the immediate reason this got
    // added, but a misconfigured platform is a real possibility too).
    // Losing this listener only means sync falls back to pull-to-refresh
    // and the right-after-adding trigger, rather than crashing the screen.
    try {
      _connectivitySub =
          (widget.connectivityChanges ?? Connectivity().onConnectivityChanged).listen(
        (results) {
          if (!results.contains(ConnectivityResult.none)) {
            // What's waiting goes out at once, and the group refreshes
            // after it as after an edit; else only if it's due (#301).
            _sync(always: false);
          }
        },
        onError: (Object e, StackTrace st) =>
            ErrorReporter.instance.report(e, st, operation: 'Watching connectivity'),
      );
    } catch (e, st) {
      // No plugin here (widget tests) is expected; anything else isn't.
      if (!isMissingPlugin(e)) {
        ErrorReporter.instance.report(e, st, operation: 'Watching connectivity');
      }
    }
  }

  Future<void> _loadTabPreferences() async {
    try {
      final stored = await _settings.groupTabs();
      if (!mounted || stored == null) return;
      setState(() {
        _tabOrder = stored.order;
        _hiddenTabs = stored.hidden;
      });
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Reading the group tab order');
    }
  }

  /// The bottom bar's four tabs, "More" after them, and the tabs that didn't
  /// fit the bar for the More sheet: the account's own order and hidden tabs
  /// for this group (Members never on a friend ledger).
  ({List<GroupTab> bar, List<GroupTab> more}) _tabsFor(List<String>? order, List<String>? hidden) =>
      groupTabBar(order, hidden: hidden, isFriendLedger: _group?.isFriendLedger == true);

  ({List<GroupTab> bar, List<GroupTab> more}) get _tabs => _tabsFor(_tabOrder, _hiddenTabs);

  /// Whether the tab is one the account can open in this group.
  bool _canOpen(GroupTab tab) {
    final tabs = _tabs;
    return tabs.bar.contains(tab) || tabs.more.contains(tab);
  }

  void _selectTab(GroupTab tab) {
    if (!_canOpen(tab) || tab == _tab) return;
    setState(() => _tab = tab);
  }

  void _backToExpenses() {
    setState(() => _tab = GroupTab.expenses);
  }

  @override
  void dispose() {
    _open.remove(this);
    WidgetsBinding.instance.removeObserver(this);
    _autoRefreshTimer?.cancel();
    _groupSub?.cancel();
    _expensesSub?.cancel();
    _categoriesSub?.cancel();
    _connectivitySub?.cancel();
    super.dispose();
  }

  /// The [Category] behind an expense's [Expense.category] id, or a
  /// synthesized placeholder if this device hasn't fetched a name for
  /// it yet -- same on-demand-placeholder approach as expense_screen.dart's
  /// own [_selectedCategory] getter, so an unresolved id still renders a
  /// (generic) icon instead of crashing the list.
  Category _categoryFor(int id) => _categories.firstWhere(
        (c) => c.id == id,
        orElse: () => Category(id: id, name: 'Category $id', grouping: 'Other'),
      );

  /// A favorite's, or a group converting lately's, exchange rates, ahead
  /// for offline use (#252).
  Future<void> _downloadRatesAhead(Group group, List<Expense> expenses) async {
    try {
      final row = await widget.db.groupRow(group.id);
      await ExchangeRates.of(widget.db).downloadAheadFor(
        groupCurrencyCode: group.currencyCode,
        favorite: row?.organization == GroupOrganization.favorite,
        expenses: [for (final e in expenses) (originalCurrency: e.originalCurrency, date: e.date)],
      );
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Downloading exchange rates ahead');
    }
  }

  /// Fetches the group + its expenses live and writes them to the local
  /// db. Deliberately doesn't touch [_group]/[_expenses] itself anymore
  /// (issue #47) -- [_groupSub]/[_expensesSub] pick up [cacheGroup]'s and
  /// [replaceServerExpenses]'s writes on their own and update those
  /// fields via setState.
  Future<void> _refresh() async {
    // Called after awaits elsewhere (a sync first): the screen may have
    // closed meanwhile.
    if (!mounted) return;
    setState(() => _loading = true);
    // Once per run; again on the next refresh if it didn't get through.
    unawaited(CategoryStore.of(widget.db).refresh(widget.client));
    try {
      final generation = widget.db.expensesGeneration(widget.groupId);
      // Before the expenses, so what's marked seen is never newer than
      // what's on screen.
      final newest = await _newestActivity();
      final group = await widget.client.fetchGroup(widget.groupId);
      final fresh = await widget.client.fetchExpenses(widget.groupId);
      if (widget.client.connection.isSignedOut) return;
      await widget.db.cacheGroup(group);
      // Skipped if an edit or delete landed while this was fetching (#90).
      final applied = await widget.db.replaceServerExpenses(widget.groupId, fresh,
          fetchedAtGeneration: generation);
      // A friend ledger's balance also counts "split with friends" expenses,
      // which it doesn't list: Cloud's own figure says how far off the listed
      // expenses leave it. Only from the list just refreshed: a stale one
      // would make a wrong adjustment. A failure keeps the old adjustment.
      if (group.isFriendLedger && applied) {
        await refreshFriendLedgerAdjustment(client: widget.client, db: widget.db, group: group, fresh: fresh);
      }
      await widget.db.setGroupRefreshed(widget.groupId);
      // Everything on the screen is news the user is looking at: don't have
      // the background poll notify about it later.
      if (newest != null) unawaited(_markSeen(newest));
      // Receipt files the refresh stopped referring to (#123).
      unawaited(ReceiptCache.of(widget.db).sweep());
      // A favorite's receipts, ahead for offline (#127); in the
      // background, so the refresh doesn't wait.
      unawaited(ReceiptDownloader.of(widget.db).run(widget.groupId, widget.client));
      // Exchange rates ahead for offline (#252), likewise.
      unawaited(_downloadRatesAhead(group, fresh));
      if (!mounted) return;
      setState(() => _error = null);
    } catch (e, st) {
      // Offline or the server's unreachable -- fine, we already loaded
      // whatever's cached. Only surface an error if we have nothing at
      // all to show.
      //
      // The on-screen message is deliberately just e.toString() (no
      // stack trace -- too noisy for a phone screen), but the full
      // trace goes to debugPrint so it shows up in `flutter run`'s
      // terminal / `flutter logs`, since a bare exception message
      // alone isn't enough to tell a real "we're offline" from a real
      // parsing bug apart -- see github.com/sharneng/spliit2go/issues/14.
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Refreshing group ${widget.groupId}');
      if (_expenses.isEmpty && mounted) {
        setState(() {
          _error = errorMessageFor(context, error,
              unexpected: context.l10n.groupScreenServerError,
              userMessage: (e) =>
                  e is GroupNotFoundException ? context.l10n.groupScreenGroupGone : null);
          _errorDiagnostics = error.diagnostics;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        unawaited(_afterRefresh());
      }
    }
  }

  /// The newest entry of the group's activity log, or null when it's not
  /// needed (notifications are off) or couldn't be read.
  Future<Activity?> _newestActivity() async {
    try {
      if (!await _settings.notificationsEnabled()) return null;
      final page = await widget.client
          .fetchActivities(groupId: widget.groupId, limit: 1);
      return page.activities.firstOrNull;
    } catch (e, st) {
      ErrorReporter.instance
          .report(e, st, operation: 'Reading the newest activity');
      return null;
    }
  }

  Future<void> _markSeen(Activity newest) async {
    // A check under way is still to notify about what happened while the
    // app was closed.
    await appNotificationCheck;
    try {
      await widget.db.markGroupSeen(widget.groupId,
          activityId: newest.id, at: newest.time);
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Marking a group seen');
    }
  }

  /// Sends what's waiting, then refreshes the group: [always], or when
  /// something was sent, or when it's due by the auto refresh rule
  /// (#301). Joins the sync already running, which then runs once more (#309):
  /// sending again, and refreshing if this asked to, something went out,
  /// or it's due.
  ///
  /// Auto refresh, one rule: while the group is open and the app in the
  /// foreground, it refreshes once its last refresh is older than the
  /// setting's interval. Checked on opening, on coming back from the
  /// background and on reconnecting; refreshing now when it's due, or
  /// waiting for the rest of the interval. Any refresh, pulled or after
  /// an edit too, starts the interval again. Never with the setting off,
  /// nor in an archived group: those refresh only by hand.
  Future<void> _sync({required bool always}) {
    if (_syncRun case final running?) {
      _syncAgain = always || (_syncAgain ?? false);
      return running;
    }
    _autoRefreshTimer?.cancel();
    return _syncRun = _syncLoop(always);
  }

  Future<void> _syncLoop(bool always) async {
    try {
      var refresh = always;
      while (true) {
        _syncAgain = null;
        // No need to reload from the local cache first anymore (issue
        // #47) -- the outbox's own db writes (markSynced, etc.) already
        // reach [_expensesSub] on their own, synchronously with the
        // write, so there's no gap for _refresh's live fetch to race.
        final sent = await widget.outbox.flush();
        if (!mounted) return;
        final wait = await _untilDue();
        if (!mounted) return;
        if (refresh || sent > 0 || wait == Duration.zero) {
          await _refresh();
        } else {
          // Not refreshing: what's cached is all there is for now.
          if (_loading) setState(() => _loading = false);
          if (wait != null) _scheduleAutoRefresh(wait);
        }
        final again = _syncAgain;
        if (again == null || !mounted) break;
        refresh = again;
      }
    } finally {
      _syncRun = null;
    }
  }

  /// How long until an auto refresh is due: zero when it is (or the group
  /// never refreshed), null when it doesn't refresh on its own or the app
  /// is in the background.
  Future<Duration?> _untilDue() async {
    final interval = await _autoRefreshInterval();
    if (interval == null || !_inForeground) return null;
    final at = (await widget.db.groupRow(widget.groupId))?.refreshedAt;
    if (at == null) return Duration.zero;
    final left = interval - DateTime.now().difference(at);
    return left > Duration.zero ? left : Duration.zero;
  }

  /// The setting's interval, or null when this group doesn't refresh on
  /// its own: the setting off, or the group archived.
  Future<Duration?> _autoRefreshInterval() async {
    try {
      final row = await widget.db.groupRow(widget.groupId);
      if (row?.organization == GroupOrganization.archived) return null;
      return (await SettingsService().autoRefresh()).interval;
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Reading the auto refresh setting');
      return null;
    }
  }

  /// The next auto refresh, [after] from now. When the timer fires it's
  /// due, so it refreshes without checking again.
  void _scheduleAutoRefresh(Duration after) {
    _autoRefreshTimer?.cancel();
    if (!mounted || !_inForeground) return;
    _autoRefreshTimer = Timer(after, () {
      if (mounted && _inForeground) _sync(always: true);
    });
  }

  /// After any refresh, done or failed: the next one a whole interval
  /// later. A failed one (offline) tries again then, or on reconnecting.
  Future<void> _afterRefresh() async {
    final interval = await _autoRefreshInterval();
    if (interval != null) _scheduleAutoRefresh(interval);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _inForeground = true;
        _sync(always: false);
      case AppLifecycleState.hidden || AppLifecycleState.paused || AppLifecycleState.detached:
        _inForeground = false;
        _autoRefreshTimer?.cancel();
      case AppLifecycleState.inactive:
        // A passing interruption (Control Center, a call's banner).
        break;
    }
  }

  Future<void> _syncThenRefresh() => _sync(always: true);

  @override
  Widget build(BuildContext context) {
    final group = _group;
    final tabs = _tabs;
    final onMoreTab = tabs.more.contains(_tab);
    return PopScope<Object?>(
      // Back on any tab but Expenses goes to Expenses first, as Android
      // apps with tabs do; only from Expenses does it leave the group.
      canPop: _tab == GroupTab.expenses,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _tab != GroupTab.expenses) _backToExpenses();
      },
      child: Scaffold(
        appBar: AppBar(
          // A long name is worth reading in full: 20 rather than the bar's 22
          // fits a little more of it, and [ScrollingTitle] scrolls the rest
          // sideways on a loop instead of cutting it off with an ellipsis.
          title: Row(children: [
            // The group's tile, as the web app's header and the group list
            // show it; nothing until the group is known.
            if (group != null) ...[
              GroupMonogram(
                  id: group.id, name: group.name, emoji: group.emoji, color: group.color, size: 32),
              const SizedBox(width: 8),
            ],
            Expanded(
                child: ScrollingTitle(group?.name ?? appName, style: const TextStyle(fontSize: 20))),
          ]),
          actions: [
            ReceiptDownloadIndicator(
              status: ReceiptDownloader.of(widget.db).status(widget.groupId),
              onRetry: () => unawaited(
                  ReceiptDownloader.of(widget.db).run(widget.groupId, widget.client, retry: true)),
            ),
            TopBarButtons(children: [
              // Opens its own screen rather than being a tab (#84), and only
              // concerns the expense list: it stays in the top bar on every tab.
              IconButton(
                icon: const Icon(Icons.search),
                tooltip: context.l10n.groupScreenSearchTooltip,
                onPressed: group == null ? null : _openSearch,
              ),
            ]),
          ],
        ),
        body: _tabBody(),
        // Adding an expense is only meaningful from the Expenses tab --
        // matches spliit-ios's own toolbarContent, which shows its "Add
        // expense" button only `if tab == .expenses`.
        floatingActionButton: _tab == GroupTab.expenses ? _addButton() : null,
        // The first four of the account's tabs, then "More": the web app's own
        // mobile bar (mobile-shell.tsx), and the same floating rounded bar.
        bottomNavigationBar: _bottomBar(context, tabs.bar, onMoreTab),
      ),
    );
  }

  /// None while there's nothing to add to, or a read-only group (archived, or
  /// scheduled for deletion), which takes no more.
  Widget? _addButton() {
    if (_group == null || _group!.isReadOnly) return null;
    return FloatingActionButton.extended(
      onPressed: _openAddExpense,
      icon: const Icon(Icons.add),
      label: Text(context.l10n.groupScreenAddExpense),
    );
  }

  /// A group scheduled for deletion is read-only until its date; an admin can
  /// undo it from here. Cloud checks the role itself, so a non-admin simply
  /// doesn't see the button.
  Widget _deletingBanner(BuildContext context, Group group) {
    final l10n = context.l10n;
    String date(DateTime when) {
      final local = when.toLocal();
      return formatDate(DateTime(local.year, local.month, local.day),
          locale: context.regionalDateLocale);
    }
    final when = date(group.scheduledDeletionAt!);
    final friend = group.isFriendLedger;
    return NoticeBanner(
      icon: Icons.delete_outline,
      message: friend ? l10n.groupDeletionBannerFriend(when) : l10n.groupDeletionBanner(when),
      action: group.isAdmin ? (friend ? l10n.groupDeletionKeepFriend : l10n.groupDeletionKeep) : null,
      onAction: group.isAdmin ? () => _keepGroup(group) : null,
    );
  }

  bool _keeping = false;

  Future<void> _keepGroup(Group group) async {
    if (_keeping) return;
    setState(() => _keeping = true);
    try {
      await widget.client.cancelGroupDeletion(group.id);
      // Read the group back so the date and the banner go, and the group is
      // writable again.
      try {
        final fresh = await widget.client.fetchGroup(group.id);
        await widget.db.cacheGroup(fresh);
      } catch (e, st) {
        ErrorReporter.instance.report(e, st, operation: 'Reading the group after keeping it');
        await widget.db.cacheGroup(Group(
          id: group.id,
          name: group.name,
          createdAt: group.createdAt,
          information: group.information,
          currency: group.currency,
          currencyCode: group.currencyCode,
          participants: group.participants,
          archived: group.archived,
          emoji: group.emoji,
          color: group.color,
          ledgerId: group.ledgerId,
          groupType: group.groupType,
          role: group.role,
          currentParticipantId: group.currentParticipantId,
          members: group.members,
          memberCount: group.memberCount,
          defaultEntryCurrencyCode: group.defaultEntryCurrencyCode,
          balanceAdjustments: group.balanceAdjustments,
        ));
      }
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(context.l10n.groupDeletionKeepDone)));
    } catch (e, st) {
      final error = ErrorReporter.instance.report(e, st, operation: 'Keeping the group');
      if (!mounted) return;
      showErrorSnackBar(context,
          e is SpliitApiException ? apiErrorText(context, e) : context.l10n.groupDeletionKeepFailed,
          diagnostics: error.diagnostics);
    } finally {
      if (mounted) setState(() => _keeping = false);
    }
  }

  /// Where you stand, or what the group spent while nobody is picked, over
  /// the expenses; it opens Balances.
  Widget? _hero() {
    final group = _group;
    if (group == null || _expenses.isEmpty) return null;
    final l10n = context.l10n;
    String money(int cents) => formatMoney(cents, group.currency,
        decimalDigits: group.decimalDigits, locale: context.appLocale);
    final figures = _figures ??= _Figures.of(group, _expenses, _activeUserId);
    void open() => setState(() => _tab = GroupTab.balances);
    final net = figures.net;
    if (net == null) {
      return HeroCard(
          label: figures.total < 0 ? l10n.statsGroupTotalEarnings : l10n.statsGroupTotalSpending,
          amount: money(figures.total.abs()),
          onTap: open);
    }
    return HeroCard(
      label: net > 0
          ? l10n.balancesYouAreOwed
          : net < 0
              ? l10n.balancesYouOwe
              : l10n.balancesYouSettled,
      amount: money(net.abs()),
      figures: [
        (label: l10n.heroGroupTotal, value: money(figures.total)),
        (label: l10n.heroYourShare, value: money(figures.share)),
      ],
      onTap: open,
    );
  }

  /// [_hero]'s, worked out once for the expenses, group and person they
  /// are of: a group's whole history is summed.
  _Figures? _figures;

  /// Anything they depend on comes with a setState.
  @override
  void setState(VoidCallback fn) {
    _figures = null;
    super.setState(fn);
  }

  /// The bar's distance from the screen's sides, as the cards' (#197).
  static const _barInset = GroupedSection.inset;

  /// The icons of the bottom bar's tabs, outlined and filled when selected.
  static (IconData, IconData?) _barIcon(GroupTab tab) => switch (tab) {
        GroupTab.expenses => (Icons.receipt_long_outlined, Icons.receipt_long),
        GroupTab.balances => (Icons.account_balance_wallet_outlined, Icons.account_balance_wallet),
        GroupTab.activity => (Icons.history, null),
        GroupTab.members => (Icons.people_outline, Icons.people),
        GroupTab.stats => (Icons.bar_chart_outlined, Icons.bar_chart),
        _ => (Icons.more_horiz, null),
      };

  String _tabLabel(BuildContext context, GroupTab tab) {
    final l10n = context.l10n;
    return switch (tab) {
      GroupTab.expenses => l10n.groupScreenTabExpenses,
      GroupTab.balances => l10n.groupScreenTabBalance,
      GroupTab.activity => l10n.groupScreenTabActivities,
      GroupTab.members => l10n.groupSettingsMembersHeading,
      GroupTab.stats => l10n.groupScreenTabStats,
      GroupTab.budgets => l10n.budgetsTitle,
      GroupTab.tools => l10n.groupMoreTitle,
      GroupTab.edit => l10n.groupScreenMenuSettings,
    };
  }

  /// The tabs in a rounded bar floating off the screen's edges, like
  /// spliit-ios's (#197): the account's first four tabs, then "More", which
  /// opens the rest (and the group's actions). The list stops above the bar
  /// through the rounded clip's curve (#193), rather than scrolling behind it
  /// (#198 review).
  Widget _bottomBar(BuildContext context, List<GroupTab> tabs, bool moreSelected) {
    final moreLabel = context.l10n.groupMoreTitle;
    final labels = [for (final tab in tabs) _tabLabel(context, tab), moreLabel];
    final scheme = Theme.of(context).colorScheme;
    final insets = MediaQuery.paddingOf(context);
    return Padding(
      // 12 above it: the list's rounded end stands off the bar.
      padding: EdgeInsets.fromLTRB(insets.left + _barInset, 12, insets.right + _barInset,
          bottomBarGap(context)),
      child: Material(
        // The cards' color, so it reads as one of them (#215), lifted
        // off the page by a shadow, or by an edge in dark, where a shadow
        // doesn't show.
        color: GroupedSection.cardColor(context),
        elevation: 3,
        shadowColor: scheme.shadow.withValues(alpha: 0.5),
        surfaceTintColor: Colors.transparent,
        shape: StadiumBorder(
            side: scheme.brightness == Brightness.dark
                ? BorderSide(color: scheme.outlineVariant)
                : BorderSide.none),
        clipBehavior: Clip.antiAlias,
        // The bar is already placed clear of every inset, so NavigationBar
        // mustn't pad itself again (it would add the status bar's).
        child: MediaQuery.removePadding(
          context: context,
          removeTop: true,
          removeBottom: true,
          removeLeft: true,
          removeRight: true,
          // Off the rounded ends, so the end tabs sit well inside the curve.
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: LayoutBuilder(builder: (context, constraints) {
              final tabWidth = constraints.maxWidth / labels.length;
              final selected = moreSelected ? tabs.length : tabs.indexOf(_tab);
              final selectedIndex = selected < 0 ? 0 : selected;
              return NavigationBar(
                backgroundColor: Colors.transparent,
                elevation: 0,
                height: 68,
                selectedIndex: selectedIndex,
                onDestinationSelected: (i) {
                  if (i < tabs.length) {
                    _selectTab(tabs[i]);
                  } else {
                    _openMore();
                  }
                },
                // Hidden labels stay available as each tab's tooltip.
                labelBehavior: _labelsFit(context, labels, tabWidth)
                    ? NavigationDestinationLabelBehavior.alwaysShow
                    : NavigationDestinationLabelBehavior.alwaysHide,
                destinations: [
                  for (var i = 0; i < tabs.length; i++)
                    NavigationDestination(
                      icon: Icon(_barIcon(tabs[i]).$1),
                      selectedIcon: _barIcon(tabs[i]).$2 == null ? null : Icon(_barIcon(tabs[i]).$2),
                      label: labels[i],
                    ),
                  NavigationDestination(
                    icon: const Icon(Icons.more_horiz),
                    label: moreLabel,
                  ),
                ],
              );
            }),
          ),
        ),
      ),
    );
  }

  /// NavigationBar never ellipsizes a label: a label too wide for its tab
  /// wraps mid-word, so labels are measured up front and hidden together when
  /// any doesn't fit (the icons and the labels as tooltips stay). At the
  /// normal text size five labels fit a 360dp phone in English, French and
  /// Chinese; at double the size they don't and hide.
  bool _labelsFit(BuildContext context, List<String> labels, double tabWidth) {
    final navTheme = NavigationBarTheme.of(context);
    final themeStyle = Theme.of(context).textTheme.labelMedium;
    final selected = (navTheme.labelTextStyle?.resolve({WidgetState.selected}) ?? themeStyle)
        ?.copyWith(fontWeight: FontWeight.w700);
    final unselected = navTheme.labelTextStyle?.resolve(const <WidgetState>{}) ?? themeStyle;
    // NavigationBar caps its own labels at 1.3 (its private
    // _kMaxLabelTextScaleFactor); measure them the same.
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);
    for (var i = 0; i < labels.length; i++) {
      // Any label can be the selected (bold, widest) one.
      final bold = TextPainter(
          text: TextSpan(text: labels[i], style: selected),
          textDirection: Directionality.of(context),
          textScaler: scaler,
          maxLines: 1)
        ..layout();
      final thin = TextPainter(
          text: TextSpan(text: labels[i], style: unselected),
          textDirection: Directionality.of(context),
          textScaler: scaler,
          maxLines: 1)
        ..layout();
      final widest = bold.width > thin.width ? bold.width : thin.width;
      bold.dispose();
      thin.dispose();
      if (widest > tabWidth - 4) return false;
    }
    return true;
  }

  /// This tab's content, resolved fresh on every switch rather than kept
  /// alive offscreen (no IndexedStack) -- deliberately: it's what
  /// Balances/Stats/Activity already did as pushed screens (each one's
  /// own initState reloaded from the local cache on every visit), and
  /// keeping that "always current when you look at it" behavior across
  /// the push-to-tab conversion mattered more here than preserving
  /// scroll position across tab switches. Each embedded screen watches
  /// the same local db cache directly (issue #47), so no explicit
  /// reload wiring between tabs is needed any more either.
  Widget _tabBody() {
    final group = _group;
    if (group == null) {
      return _tab == GroupTab.expenses
          ? RefreshIndicator(onRefresh: _syncThenRefresh, child: _body())
          : const SizedBox.shrink();
    }
    switch (_tab) {
      case GroupTab.expenses:
        if (group.isReadOnly) {
          final deleting = group.scheduledDeletionAt != null;
          return Column(children: [
            if (deleting)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _deletingBanner(context, group),
              )
            else
              Container(
                width: double.infinity,
                color: Theme.of(context).colorScheme.secondaryContainer,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(children: [
                  const Icon(Icons.archive_outlined, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(context.l10n.groupScreenArchived,
                          style: Theme.of(context).textTheme.bodySmall)),
                ]),
              ),
            Expanded(
                child: RefreshIndicator(
                    onRefresh: _syncThenRefresh, child: _body())),
          ]);
        }
        return RefreshIndicator(onRefresh: _syncThenRefresh, child: _body());
      case GroupTab.balances:
        return BalancesScreen(
          key: ValueKey('balances-${group.id}'),
          client: widget.client,
          db: widget.db,
          outbox: widget.outbox,
          group: group,
          activeUserId: _activeUserId,
          onPickActiveUser: () => _pickActiveUser(firstAsk: false),
          embedded: true,
        );
      case GroupTab.stats:
        return StatsScreen(
          key: ValueKey('stats-${group.id}'),
          client: widget.client,
          db: widget.db,
          outbox: widget.outbox,
          group: group,
          activeUserId: _activeUserId,
          embedded: true,
        );
      case GroupTab.activity:
        return ActivityScreen(
          key: ValueKey('activity-${group.id}'),
          client: widget.client,
          db: widget.db,
          outbox: widget.outbox,
          group: group,
          categories: _categories,
          activeUserId: _activeUserId,
          onExpensesChanged: _syncThenRefresh,
          embedded: true,
        );
      case GroupTab.members:
        return MembersScreen(
          key: ValueKey('members-${group.id}'),
          client: widget.client,
          db: widget.db,
          group: group,
          activeUserId: _activeUserId,
          embedded: true,
          onInvite: _openInviteSheet,
        );
      case GroupTab.budgets || GroupTab.tools || GroupTab.edit:
        // Pushed screens from "More", never a tab body; until the sheet's
        // route has settled, nothing is left to show.
        return const SizedBox.shrink();
    }
  }

  /// Opens search (issue #39) over this group's cached expenses.
  Future<void> _openSearch() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ExpenseSearchScreen(
          group: _group!,
          db: widget.db,
          client: widget.client,
          outbox: widget.outbox,
          categories: _categories,
          activeUserId: _activeUserId,
          onExpensesChanged: _syncThenRefresh,
        ),
      ),
    );
  }

  Widget _body() {
    if (_expenses.isEmpty && _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_expenses.isEmpty && _error != null) {
      return ListView(
        children: [
          const SizedBox(height: 80),
          Icon(Icons.cloud_off, size: 48, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 12),
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: ErrorMessage(_error!,
                  diagnostics: _errorDiagnostics, textAlign: TextAlign.center),
            ),
          ),
        ],
      );
    }
    if (_expenses.isEmpty) {
      return EmptyState(
        icon: LucideIcons.receiptText,
        title: context.l10n.commonNoExpensesYet,
        // Nothing can be added to a read-only group.
        description: _group?.isReadOnly == true ? null : context.l10n.groupScreenEmptyExpensesHint,
      );
    }
    return ExpenseDateList(
      header: _hero(),
      expenses: _expenses,
      currency: _group?.currency ?? '\$',
      decimalDigits: _group?.decimalDigits ?? 2,
      categoryFor: _categoryFor,
      participants: _group?.participants ?? const [],
      activeUserId: _activeUserId,
      onTap: _openExpenseDetails,
      // Clear of the add button, as the group list is.
      bottomPadding: 96,
    );
  }

  /// Opens group settings (rename, currency, participants).
  /// [GroupSettingsScreen] writes any change straight to the local db
  /// via [AppDatabase.cacheGroup] before it pops (issue #47) -- so
  /// [_groupSub] already carries the update back to [_group] by the
  /// time this returns, and there's nothing left for this method to
  /// adopt from the popped result the way it used to.
  Future<void> _openBudgets() async {
    final group = _group;
    if (group == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => BudgetsScreen(client: widget.client, group: group),
      ),
    );
  }

  /// Starts [action] once the sheet that chose it has closed.
  void _afterSheet(VoidCallback action) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) action();
    });
  }

  /// The group's actions as a sheet, titled with its name: the tabs that
  /// didn't fit the bar, Budgets, inviting and sharing, who you are in the
  /// group, and its settings. One row each with a one-line description, in
  /// grouped cards.
  Future<void> _openMore() async {
    final group = _group;
    if (group == null) return;
    // Nothing is awaited before the sheet shows: the tabs are the ones the bar
    // was drawn from (the group list refreshes them at start and on return).
    final tabs = _tabs;
    final friend = group.isFriendLedger;
    final canInvite = !friend && !group.isReadOnly;
    final canChooseWhoYouAre = group.participants.isNotEmpty && group.members.isNotEmpty;
    final colors = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        void close(VoidCallback action) {
          Navigator.of(sheetContext).pop();
          _afterSheet(action);
        }

        Widget section(String? title, List<Widget> children) => GroupedSection(
              caption: title,
              margin: const EdgeInsets.fromLTRB(GroupedSection.inset, 0, GroupedSection.inset, 20),
              dividerIndent: 56,
              children: children,
            );
        Widget row({
          required IconData icon,
          required String title,
          required String description,
          required VoidCallback onTap,
          Widget? trailing,
        }) =>
            ListTile(
              leading: Icon(icon),
              title: Text(title),
              subtitle: description.isEmpty ? null : Text(description),
              trailing: trailing ?? GroupedRow.chevron(sheetContext),
              onTap: onTap,
            );

        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(0, 0, 0, 8 + MediaQuery.paddingOf(sheetContext).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: Row(children: [
                  GroupMonogram(
                      id: group.id,
                      name: group.name,
                      emoji: group.emoji,
                      color: group.color,
                      size: 40),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(group.name,
                          style: theme.textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w700)),
                    ),
                  ),
                ]),
              ),
              section(
                null,
                [
                  for (final tab in tabs.more)
                    row(
                      icon: _barIcon(tab).$1,
                      title: _tabLabel(context, tab),
                      description: '',
                      trailing: _tab == tab && tabs.more.contains(tab)
                          ? Icon(Icons.check, color: colors.primary)
                          : null,
                      onTap: () => close(() => _selectTab(tab)),
                    ),
                  row(
                    icon: Icons.savings_outlined,
                    title: l10n.budgetsTitle,
                    description: l10n.groupMoreBudgetsDescription,
                    onTap: () => close(() => unawaited(_openBudgets())),
                  ),
                  row(
                    icon: Icons.settings_outlined,
                    title: l10n.groupScreenMenuSettings,
                    description: l10n.groupMoreSettingsDescription,
                    onTap: () => close(() => unawaited(_openGroupSettings())),
                  ),
                ],
              ),
              if (canInvite)
                section(l10n.membersOpen, [
                  row(
                    icon: Icons.person_add_alt_1_outlined,
                    title: l10n.groupSettingsInviteTitle,
                    description: l10n.groupMoreInvitePeopleDescription,
                    onTap: () => close(() => unawaited(_openInviteSheet())),
                  ),
                  row(
                    icon: Icons.share_outlined,
                    title: l10n.groupMoreShareLink,
                    description: l10n.groupMoreShareLinkDescription,
                    onTap: () => close(() => unawaited(_shareGroup())),
                  ),
                  row(
                    icon: Icons.qr_code_2,
                    title: l10n.groupMoreShowQrCode,
                    description: l10n.groupMoreShowQrCodeDescription,
                    onTap: () => close(() => unawaited(_showGroupQr())),
                  ),
                ]),
              if (canChooseWhoYouAre)
                section(l10n.groupScreenActiveUserDialogTitle, [
                  row(
                    icon: Icons.person_outline,
                    title: _activeUserLabel(context),
                    description: l10n.groupMoreWhoAmIDescription,
                    onTap: () => close(() => unawaited(_pickActiveUser(firstAsk: false))),
                  ),
                ]),
            ],
          ),
        );
      },
    );
  }

  /// What the "who you are in this group" row says: the participant's name,
  /// or nobody.
  String _activeUserLabel(BuildContext context) {
    final me = _group?.participants.where((p) => p.id == _activeUserId).firstOrNull;
    return me?.name ?? context.l10n.groupScreenActiveUserNone;
  }

  /// The invite sheet: a link with copy and share buttons and its QR code. An
  /// online, admin action, like [GroupSettingsScreen].
  Future<void> _openInviteSheet() async {
    final group = _group;
    if (group == null) return;
    try {
      final url = await inviteLinkFor(widget.client, group.id);
      if (!mounted) return;
      await showInviteLinkSheet(context, inviteUrl: url, title: group.name);
    } catch (e, st) {
      final error = ErrorReporter.instance.report(e, st, operation: 'Creating an invite link');
      if (!mounted) return;
      showErrorSnackBar(context,
          e is SpliitApiException ? apiErrorText(context, e) : context.l10n.groupScreenShareFailed,
          diagnostics: error.diagnostics);
    }
  }

  Future<void> _openGroupSettings() async {
    await Navigator.of(context).push<Group>(
      MaterialPageRoute(
        builder: (_) => GroupSettingsScreen(
          client: widget.client,
          db: widget.db,
          group: _group!,
          activeUserId: _activeUserId,
        ),
      ),
    );
    if (!mounted) return;
    // Deleted, or left: the group is gone locally, so this screen has
    // nothing to show. Group settings pops after removing the cache row.
    if (await widget.db.groupRow(widget.groupId) == null && mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _shareGroup() => shareGroupInvite(
        context,
        client: widget.client,
        groupId: widget.groupId,
        subject: _group?.name,
        shareLink: widget.shareLink,
      );

  /// The same link as Share link, shown as a QR code other phones scan from
  /// the Join screen.
  Future<void> _showGroupQr() => showGroupInviteQr(
        context,
        client: widget.client,
        groupId: widget.groupId,
      );

  Future<void> _openAddExpense() async {
    final added = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ExpenseScreen(
          client: widget.client,
          db: widget.db,
          outbox: widget.outbox,
          group: _group!,
          activeUserId: _activeUserId,
        ),
      ),
    );
    if (added == true) {
      // ExpenseScreen's own save already wrote the pending row via
      // insertPending, which [_expensesSub] has already picked up by
      // now (issue #47) -- just kick off a sync.
      _syncThenRefresh();
    }
  }

  /// Opens [e]'s details sheet (issue #90) -- view first, with Edit,
  /// Retry and Discard inside it (see showExpenseDetails). An edit saved
  /// there, or a failed expense requeued, gets synced and refreshed.
  Future<void> _openExpenseDetails(Expense e) => _showExpense(e.id);

  /// [fetchIfMissing] for a notification's, which may not be on this
  /// phone yet.
  Future<void> _showExpense(String id, {bool fetchIfMissing = false}) async {
    final group = _group;
    if (group == null) return;
    final changed = await showExpenseDetails(
      context,
      expenseId: id,
      fetchIfMissing: fetchIfMissing,
      group: group,
      db: widget.db,
      client: widget.client,
      outbox: widget.outbox,
      categories: _categories,
      activeUserId: _activeUserId,
    );
    if (changed && mounted) _syncThenRefresh();
  }

  /// Resolves who "you" are in *this* group -- see resolveActiveParticipant
  /// and decisions/multi-group-design.md, decision 2. Called after every
  /// db-backed cache/refresh update to [_group] (via [_groupSub]) rather
  /// than being threaded through each individual load path (issue #47):
  /// participants can change, and this group's own stored choice or the
  /// device's default name might newly apply. Asks "Who are you?" at
  /// most once per group, ever (issue #85): the answer, even a dismissal,
  /// is stored, so later resolutions never land on NeedsPrompt again.
  Future<void> _resolveActiveUser() async {
    if (_group == null) return;
    // Cloud binds the account to a ledger participant. That is the answer,
    // not a guess by name, so it takes precedence over the old local
    // choice.
    final cloudMe = _group!.currentParticipantId;
    if (cloudMe != null &&
        _group!.participants.any((p) => p.id == cloudMe)) {
      if (_activeUserId != cloudMe) {
        await widget.db.setActiveParticipant(widget.groupId, cloudMe);
        if (mounted) setState(() => _activeUserId = cloudMe);
      }
      return;
    }
    // A group-list summary has neither the account binding nor the full
    // roster. Wait for the group's own fetch instead of guessing/prompting.
    if (_group!.members.isEmpty) return;
    final row = await widget.db.groupRow(widget.groupId);
    final defaultName = await _settings.defaultActiveUserName();
    final resolution = resolveActiveParticipant(
      storedActiveParticipantId: row?.activeParticipantId,
      defaultActiveUserName: defaultName,
      participants: _group!.participants,
    );
    switch (resolution) {
      case ActiveParticipantAlreadySet(:final participantId):
        if (mounted) setState(() => _activeUserId = participantId);
      case ActiveParticipantAutoMatched(:final participantId):
        await widget.db.setActiveParticipant(widget.groupId, participantId);
        if (mounted) setState(() => _activeUserId = participantId);
      case ActiveParticipantNobody():
        if (mounted) setState(() => _activeUserId = null);
      case ActiveParticipantNeedsPrompt():
        await _askWhoYouAre();
    }
  }

  // Every group emission (refresh, sync) re-resolves. One landing after
  // the dialog closes but before its answer is saved would otherwise ask
  // again.
  bool _asked = false;

  Future<void> _askWhoYouAre() async {
    if (_asked || !mounted || _group!.participants.isEmpty) return;
    // Not while anything is on top, including the dialog itself; a later
    // emission or visit asks instead.
    if (ModalRoute.of(context)?.isCurrent == false) return;
    _asked = true;
    await _pickActiveUser(firstAsk: true);
  }

  /// Which participant "you" are on this device, for *this* group --
  /// see [_resolveActiveUser] above. Mirrors the web app's own
  /// per-device setting; there's no account system to tie it to
  /// anything more meaningful than "the last person picked for this
  /// group, on this phone". On the first ask, dismissing counts as
  /// "Nobody" so it's never asked again; from Stats it changes nothing.
  Future<void> _pickActiveUser({required bool firstAsk}) async {
    final defaultName = await _settings.defaultActiveUserName();
    if (!mounted) return;
    final choice = await showActiveUserSheet(
      context,
      participants: _group!.participants,
      checkedId: firstAsk ? null : _activeUserId ?? nobodyParticipantId,
      defaultName: defaultName,
    );
    if (choice == null && !firstAsk) return;
    final stored = choice?.participantId ?? nobodyParticipantId;
    await widget.db.setActiveParticipant(widget.groupId, stored);
    final newId = stored == nobodyParticipantId ? null : stored;
    // The device's default name picks you in groups opened later; the
    // sheet asks whether this pick sets it, on by default only while it's
    // unset (#218).
    if (newId != null && choice!.rememberName) {
      final picked = _group!.participants.where((p) => p.id == newId);
      if (picked.isNotEmpty) {
        await _settings.setDefaultActiveUserName(picked.first.name);
      }
    }
    if (mounted) setState(() => _activeUserId = newId);
  }
}

/// What [_GroupScreenState._hero] shows.
class _Figures {
  const _Figures({required this.total, this.net, this.share = 0});

  factory _Figures.of(Group group, List<Expense> expenses, String? you) {
    final total = totalGroupSpendingCents(expenses);
    if (you == null) return _Figures(total: total);
    final totals = groupBalanceTotals(group, expenses);
    if (!totals.containsKey(you) && !group.participants.any((p) => p.id == you)) {
      return _Figures(total: total);
    }
    return _Figures(
      total: total,
      net: totals[you] ?? 0,
      share: computeParticipantSpending(group.participants, expenses, groupCurrencyCode: group.currencyCode)
              .where((p) => p.participantId == you)
              .firstOrNull
              ?.shareCents ??
          0,
    );
  }

  final int total;

  /// Null when nobody is picked as "you".
  final int? net;
  final int share;
}

/// The platform share sheet, via share_plus: the link as a URL, so iOS
/// shows the page's preview; Android shares it as text. The group's name
/// goes along as the subject, for email and the like.
Future<void> shareWithSystemSheet(Uri link, String? subject) async {
  await SharePlus.instance.share(ShareParams(uri: link, subject: subject));
}


