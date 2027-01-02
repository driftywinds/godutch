import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_slidable/flutter_slidable.dart';

import '../api/cloud_connection.dart';
import '../api/spliit_client.dart';
import '../db/app_database.dart';
import '../l10n/context_l10n.dart';
import '../models/account.dart';
import '../models/currency.dart';
import '../models/group_organization.dart';
import '../services/balance_calculator.dart';
import '../services/date_span_calculator.dart';
import '../services/error_reporting.dart';
import '../services/group_list_order.dart';
import '../services/receipt_cache.dart';
import '../services/receipt_downloader.dart';
import '../services/settings_service.dart';
import '../sync/outbox.dart';
import '../theme.dart';
import '../utils/date_format.dart';
import '../utils/haptics.dart';
import '../utils/money.dart';
import '../utils/spoken.dart';
import '../widgets/app_menu.dart';
import '../widgets/bottom_inset.dart';
import '../widgets/caption_icon.dart';
import '../widgets/api_error_text.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/error_message.dart';
import '../widgets/group_monogram.dart';
import '../widgets/group_row_actions.dart';
import '../widgets/grouped_section.dart';
import '../widgets/hero_card.dart';
import '../widgets/leave_group.dart';
import '../widgets/notice_banner.dart';
import '../widgets/receipt_download_indicator.dart';
import '../widgets/top_bar_buttons.dart';
import 'account_screen.dart';
import 'app_settings_screen.dart';
import 'friends_screen.dart';
import 'group_screen.dart';
import 'group_settings_screen.dart';
import 'join_group_screen.dart';
import 'qr_scanner_screen.dart';
import '../app_name.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Registered as a `MaterialApp.navigatorObservers` entry (main.dart) so
/// the list refreshes when a route pushed on top of it (a group, account,
/// join flow) is popped back.
final RouteObserver<PageRoute<void>> groupListRouteObserver =
    RouteObserver<PageRoute<void>>();

/// The signed-in account's groups -- the app's root once authenticated.
///
/// Spliit Cloud is the source of truth: [client.fetchGroupSummaries] brings
/// every group the account belongs to, and the local database only caches
/// it for offline reading. Favorites are the account's server preference,
/// so they follow the account to another device.
class GroupListScreen extends StatefulWidget {
  const GroupListScreen({
    super.key,
    required this.db,
    this.client,
    this.account,
    this.onAccountChanged,
    this.onSignOut,
    this.settings,
    this.clientFactory,
    this.openLastOnStart = false,
    this.sessionExpired = false,
    this.onSignInAgain,
  });

  final AppDatabase db;
  final SpliitClient? client;
  final CloudAccount? account;
  final ValueChanged<CloudAccount>? onAccountChanged;
  final Future<void> Function()? onSignOut;
  final SettingsService? settings;

  /// Legacy test hook: lets a widget test inject a MockClient-backed
  /// client when it doesn't have a real [CloudAccount].
  final SpliitClient Function(String baseUrl)? clientFactory;

  /// Whether a launch reopens the group the app was last left in (#316).
  /// On for the app's own root; off for screens tests mount directly, which
  /// want the list itself.
  final bool openLastOnStart;

  /// The server ended the session: the groups shown are as last synced, and
  /// a banner offers [onSignInAgain].
  final bool sessionExpired;
  final VoidCallback? onSignInAgain;

  @override
  State<GroupListScreen> createState() => _GroupListScreenState();
}

class _GroupListScreenState extends State<GroupListScreen> with RouteAware {
  List<GroupRow> _groups = [];
  bool _loading = true;
  GroupListSort _sort = GroupListSort.lastOpened;
  SettingsService get _settings => widget.settings ?? SettingsService();
  int _loadVersion = 0;
  final Map<String, int> _dismissVersions = {};
  Map<String, DateSpan?> _dateSpans = {};

  /// What each group owes the user (negative: they owe), for the groups
  /// whose expenses are on this phone and who know which member is them.
  Map<String, int> _nets = {};
  String? _syncError;
  bool _syncing = false;
  bool _reopenTried = false;

  /// The cloud client, or a stand-in for the widget tests that construct
  /// this screen without an account (they only exercise the local cache).
  SpliitClient get _client =>
      widget.client ??
      widget.clientFactory?.call(CloudConnection.defaultBaseUrl) ??
      SpliitClient(baseUrl: CloudConnection.defaultBaseUrl);

  CloudAccount get _account =>
      widget.account ??
      const CloudAccount(id: 'local', name: 'You', email: '');

  Future<void> _signOut() async => widget.onSignOut?.call();

  /// Groups the account isn't in any more, kept for their unsent expenses.
  Set<String> _keptForUnsent = const {};
  void _accountChanged(CloudAccount value) => widget.onAccountChanged?.call(value);

  /// The account's Cloud profile picture, or their initial while it loads,
  /// when there isn't one, or if it can't be fetched.
  Widget _accountButtonIcon() {
    final image = _account.image;
    final initial = Text(
      _account.displayName.isEmpty
          ? '?'
          : _account.displayName.characters.first.toUpperCase(),
      style: const TextStyle(fontSize: 12),
    );
    if (image == null || image.trim().isEmpty) {
      return CircleAvatar(radius: 14, child: initial);
    }
    return CircleAvatar(
      radius: 14,
      foregroundImage: NetworkImage(image),
      // The child is the fallback, so a broken or blocked picture still shows
      // the account's initial rather than an empty circle.
      onForegroundImageError: (_, __) {},
      child: initial,
    );
  }

  // Only a signed-in screen syncs: a client without an account (tests, a
  // half-signed-out state) has nothing to read from Cloud, but can still
  // carry a group action to the server.
  bool get _syncEnabled =>
      widget.client != null && widget.account != null && !widget.sessionExpired;

  @override
  void initState() {
    super.initState();
    _load();
    if (_syncEnabled) unawaited(_sync());
    if (widget.openLastOnStart) unawaited(_openLastOnStart());
  }

  /// Reopens the group the app was last left in (#316), unless the user
  /// went back to the list last time.
  Future<void> _openLastOnStart() async {
    if (_reopenTried) return;
    _reopenTried = true;
    try {
      if (!await _settings.reopenLastGroup()) return;
      final row = await widget.db.mostRecentlyOpenedGroup();
      if (!mounted || row == null) return;
      await _openGroup(row);
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Reopening the last group');
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<void>) groupListRouteObserver.subscribe(this, route);
  }

  @override
  void didUpdateWidget(GroupListScreen old) {
    super.didUpdateWidget(old);
    // Signed in again: catch up with the server.
    if (old.sessionExpired && !widget.sessionExpired) {
      _syncError = null;
      if (_syncEnabled) unawaited(_sync());
    }
  }

  @override
  void dispose() {
    groupListRouteObserver.unsubscribe(this);
    super.dispose();
  }

  @override
  void didPopNext() {
    _load();
    if (_syncEnabled) unawaited(_sync());
    unawaited(_rememberInGroup(false));
  }

  Future<void> _rememberInGroup(bool inGroup) async {
    try {
      await _settings.setReopenLastGroup(inGroup);
    } catch (e, st) {
      ErrorReporter.instance
          .report(e, st, operation: 'Remembering the last screen');
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    final version = ++_loadVersion;
    try {
      final sort = groupListSortFromTag(await _settings.groupListSort());
      final rows = await widget.db.allJoinedGroups();
      // One query for every group's first/last date instead of reading each
      // group's whole history.
      final byGroup = await widget.db.groupExpenseSpans();
      final spans = <String, DateSpan?>{
        for (final row in rows)
          row.id: switch (byGroup[row.id]) {
            final span? => DateSpan(first: span.first, last: span.last),
            null => null,
          },
      };
      final nets = await _readNets(rows, byGroup.keys.toSet());
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _sort = sort;
        _groups = rows;
        _dateSpans = spans;
        _nets = nets;
        _loading = false;
      });
    } catch (e, st) {
      // A database failure (a corrupt cache, a failed migration) used to
      // leave the screen on its spinner forever.
      final error = ErrorReporter.instance.report(e, st, operation: 'Reading the group list');
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _loading = false;
        _syncError = errorMessageFor(context, error,
            unexpected: context.l10n.groupListSyncFailed,
            userMessage: (_) => null);
      });
    }
  }

  Future<Map<String, int>> _readNets(List<GroupRow> rows, Set<String> withExpenses) async {
    final nets = <String, int>{};
    for (final row in rows) {
      final you = row.activeParticipantId;
      if (you == null) continue;
      final people = jsonDecode(row.participantsJson) as List;
      if (!people.any((p) => p is Map && p['id'] == you)) continue;
      // The group's cached row carries Cloud's balance adjustment for what a
      // friend ledger doesn't list ("split with friends" expenses); computed
      // totals alone would leave the row disagreeing with its Balances tab.
      final group = await widget.db.cachedGroup(row.id);
      final expenses = [
        for (final expense in await widget.db.expensesForGroup(row.id)) widget.db.rowToExpense(expense),
      ];
      final adjusted = group != null && hasBalanceAdjustments(group);
      if (!withExpenses.contains(row.id) && !adjusted) continue;
      final totals = group == null ? balanceTotals(expenses) : groupBalanceTotals(group, expenses);
      nets[row.id] = totals[you] ?? 0;
    }
    return nets;
  }

  /// Where the user stands over every group this phone can tell for, one
  /// figure per currency, the one most groups use first. Archived groups
  /// are settled, or meant to be left alone.
  Widget? _overall(BuildContext context) {
    final l10n = context.l10n;
    final current = [
      for (final row in _groups)
        if (row.organization != GroupOrganization.archived) row,
    ];
    final counted = [
      for (final row in current)
        if (_nets.containsKey(row.id)) row,
    ];
    if (counted.isEmpty) return null;
    final byCurrency = <String, List<GroupRow>>{};
    for (final row in counted) {
      (byCurrency['${row.currencyCode} ${row.currency}'] ??= []).add(row);
    }
    final currencies = byCurrency.values.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    ({String label, String value}) figure(List<GroupRow> rows) {
      final net = rows.fold(0, (sum, row) => sum + _nets[row.id]!);
      return (
        label: net > 0
            ? l10n.balancesYouAreOwed
            : net < 0
                ? l10n.balancesYouOwe
                : l10n.balancesYouSettled,
        value: _money(rows.first, net.abs()),
      );
    }

    final first = figure(currencies.first);
    return HeroCard(
      label: first.label,
      amount: first.value,
      figures: [for (final rows in currencies.skip(1)) figure(rows)],
      note: counted.length == current.length
          ? l10n.groupListOverallAll(counted.length)
          : l10n.groupListOverallSome(counted.length, current.length),
    );
  }

  String _money(GroupRow row, int cents) => formatMoney(cents, row.currency,
      decimalDigits: currencyByCode(row.currencyCode).decimalDigits,
      locale: context.appLocale);

  /// Pulls the account's groups from Cloud, caches the summaries, applies
  /// the server-backed favorite/archive state, and drops groups the
  /// account is no longer a member of.
  Future<void> _sync() async {
    if (!_syncEnabled || _syncing) return;
    // Signing out pops what's over this screen before taking it away too.
    bool gone() => !mounted || _client.connection.isSignedOut;
    if (gone()) return;
    _syncing = true;
    try {
      // The account's group tab order, kept on this phone for the group screen's
      // bar: refreshed with the groups, once at start and on each return.
      unawaited(_refreshGroupTabs());
      final summaries = await _client.fetchGroupSummaries();
      final ids = <String>{};
      for (final summary in summaries) {
        // Signed out meanwhile: the phone was just cleared of these.
        if (gone()) return;
        final group = summary.group;
        ids.add(group.id);
        await widget.db.cacheGroupSummary(
          group,
          serverUrl: _client.baseUrl,
        );
        await widget.db.setGroupOrganization(
          group.id,
          group.archived
              ? GroupOrganization.archived
              : summary.starred
                  ? GroupOrganization.favorite
                  : GroupOrganization.active,
        );
      }
      if (gone()) return;
      final kept = <String>{};
      for (final row in await widget.db.allJoinedGroups()) {
        if (ids.contains(row.id)) continue;
        // Removed from the group, or it was deleted. What was added here
        // and never sent exists nowhere else: the user decides about it.
        if (await widget.db.unsentExpenseCount(groupId: row.id) > 0) {
          kept.add(row.id);
        } else {
          await widget.db.leaveGroup(row.id);
        }
      }
      if (mounted) {
        setState(() {
          _syncError = null;
          _keptForUnsent = kept;
        });
      }
      await _load();
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Refreshing cloud groups');
      if (!mounted) return;
      setState(() => _syncError = error.kind == ErrorKind.connection
          ? context.l10n.errorConnection
          : context.l10n.groupListSyncFailed);
    } finally {
      _syncing = false;
    }
  }

  /// Reads the account's group tab preferences into the phone's copy the
  /// group screen's bar is drawn from. Best effort: offline, the last known
  /// ones stay.
  Future<void> _refreshGroupTabs() async {
    try {
      final prefs = await _client.accountPreferences();
      if (!mounted || _client.connection.isSignedOut) return;
      await _settings.setGroupTabs(
        order: [for (final id in prefs['groupTabOrder'] as List? ?? const []) '$id'],
        hidden: [for (final id in prefs['hiddenGroupTabs'] as List? ?? const []) '$id'],
      );
    } catch (e, st) {
      if (e is! SpliitApiException) {
        ErrorReporter.instance.report(e, st, operation: 'Refreshing the group tab order');
      }
    }
  }

  Future<void> _openGroup(GroupRow row) async {
    await widget.db.recordGroupOpened(row.id, serverUrl: _client.baseUrl);
    final outbox = Outbox(widget.db, _client, groupId: row.id);
    await _rememberInGroup(true);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GroupScreen(
          client: _client,
          db: widget.db,
          outbox: outbox,
          groupId: row.id,
        ),
      ),
    );
    await _load();
  }

  Future<void> _joinAnother() async {
    final joinedId = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => JoinGroupScreen(
          db: widget.db,
          client: _client,
        ),
      ),
    );
    if (joinedId != null) {
      await _load();
      unawaited(_sync());
    }
  }

  /// Scans a group's invite QR code and joins with it, as pasting its link
  /// does: the scan hands the link to the Join screen.
  Future<void> _scanToJoin() async {
    final scanned = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScannerScreen()),
    );
    if (scanned == null || !mounted) return;
    final joinedId = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => JoinGroupScreen(
          db: widget.db,
          client: _client,
          initialUrl: scanned,
        ),
      ),
    );
    if (joinedId != null) {
      await _load();
      unawaited(_sync());
    }
  }

  /// The add button's sheet: create a group, join with a link or code, or
  /// scan one. One row each, with a line saying what it's for.
  Future<void> _openAddSheet() async {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        void close(VoidCallback action) {
          Navigator.of(sheetContext).pop();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) action();
          });
        }

        Widget row({required IconData icon, required String title, required String description,
                required VoidCallback onTap}) =>
            GroupedRow(
              leading: Icon(icon),
              title: Text(title),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(description,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ),
              navigates: true,
              onTap: onTap,
            );
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(0, 0, 0, 8 + MediaQuery.paddingOf(sheetContext).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Semantics(
                  header: true,
                  child: Text(l10n.groupListAddTitle,
                      style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                ),
              ),
              GroupedSection(
                margin: const EdgeInsets.fromLTRB(GroupedSection.inset, 0, GroupedSection.inset, 20),
                dividerIndent: 56,
                children: [
                  row(
                    icon: Icons.group_add_outlined,
                    title: l10n.groupListCreateGroup,
                    description: l10n.groupListCreateDescription,
                    onTap: () => close(() => unawaited(_createGroup())),
                  ),
                  row(
                    icon: Icons.link,
                    title: l10n.groupListJoinButton,
                    description: l10n.groupListJoinDescription,
                    onTap: () => close(() => unawaited(_joinAnother())),
                  ),
                  row(
                    icon: Icons.qr_code_scanner,
                    title: l10n.joinGroupScanButton,
                    description: l10n.groupListScanDescription,
                    onTap: () => close(() => unawaited(_scanToJoin())),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _openFriends() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => FriendsScreen(client: _client)),
    );
  }

  Future<void> _createGroup() async {
    final createdId = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => GroupSettingsScreen.create(
          db: widget.db,
          client: _client,
        ),
      ),
    );
    if (createdId != null) {
      await _load();
      unawaited(_sync());
    }
  }

  Future<void> _openAccount() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AccountScreen(
          client: _client,
          account: _account,
          onAccountChanged: _accountChanged,
          onSignOut: _signOut,
          unsentExpenses: widget.db.unsentExpenseCount,
        ),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          Image.asset('assets/godutch/transparent-logo.png',
              width: 32, height: 32, excludeFromSemantics: true),
          const SizedBox(width: 8),
          const Flexible(
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(appName,
                      style: TextStyle(fontWeight: FontWeight.w800)))),
        ]),
        actions: [
          TopBarButtons(children: [
            AppMenuButton(
              tooltip: context.l10n.groupListSort,
              icon: const Icon(Icons.sort),
              items: [
                for (final sort in GroupListSort.values)
                  AppMenuItem(
                      label: _sortLabel(sort),
                      checked: sort == _sort,
                      onSelected: () => _setSort(sort)),
              ],
            ),
            IconButton(
              icon: const Icon(Icons.settings),
              tooltip: context.l10n.appSettingsTitle,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                    builder: (_) =>
                        AppSettingsScreen(
                            receipts: ReceiptCache.of(widget.db),
                            client: _client)),
              ),
            ),
            IconButton(
              icon: _accountButtonIcon(),
              tooltip: context.l10n.accountTitle,
              onPressed: _openAccount,
            ),
          ]),
        ],
      ),
      body: _body(context),
      floatingActionButton: FloatingActionButton(
        onPressed: _openAddSheet,
        tooltip: context.l10n.groupListJoinTooltip,
        child: const Icon(Icons.add),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final banner = _banner(context);
    if (_groups.isEmpty) {
      // No groups at all: what they are for, and the two ways to start one.
      return RefreshIndicator(
        onRefresh: _sync,
        child: EmptyState.logo(
          banner: banner,
          title: context.l10n.groupListEmptyTitle,
          description: context.l10n.groupListEmptyDescription,
          actions: [
            FilledButton(
                onPressed: _createGroup,
                child: Text(context.l10n.groupListCreateGroup)),
            const SizedBox(height: 8),
            OutlinedButton(
                onPressed: _joinAnother,
                child: Text(context.l10n.groupListJoinButton)),
          ],
        ),
      );
    }
    final sorted = [..._groups]
      ..sort((a, b) => compareGroupRows(a, b, _sort, _dateSpans));
    bool starred(GroupRow g) => g.organization == GroupOrganization.favorite;
    bool archivedAt(GroupRow g) => g.organization == GroupOrganization.archived;
    bool friend(GroupRow g) => g.groupType == 'FRIEND';
    // The web's sections, in its order: starred first (friends and groups
    // alike), then the groups, the friend ledgers, and the archived ones
    // folded away at the end. Empty ones aren't shown.
    final groups = sorted.where((g) => !starred(g) && !archivedAt(g) && !friend(g)).toList();
    final friends = sorted.where((g) => !starred(g) && !archivedAt(g) && friend(g)).toList();
    final favourites = sorted.where(starred).toList();
    final archived = sorted.where(archivedAt).toList();

    Widget rows(List<GroupRow> list) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < list.length; i++)
              GroupedItem(
                key: ValueKey('group-${list[i].id}'),
                first: i == 0,
                last: i == list.length - 1,
                dividerIndent: 76,
                child: _groupTile(list[i]),
              ),
          ],
        );
    Widget section(String caption, List<GroupRow> list, {bool allFriends = false}) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GroupedCaption(caption,
                margin: GroupedCaption.listMargin,
                trailing: allFriends
                    ? TextButton(
                        onPressed: _openFriends,
                        style: TextButton.styleFrom(
                            minimumSize: const Size(48, 36),
                            padding: const EdgeInsets.symmetric(horizontal: 10)),
                        child: Text(context.l10n.groupListAllFriends),
                      )
                    : null),
            rows(list),
          ],
        );

    final archivedOpen = _archivedOpen;
    return RefreshIndicator(
      onRefresh: _sync,
      child: SlidableAutoCloseBehavior(
        child: Padding(
          padding: EdgeInsets.only(bottom: bottomBarGap(context)),
          child: GroupedScrollClip(
            child: ListView(
              padding: const EdgeInsets.only(top: 16, bottom: 88),
              children: [
                if (banner != null) banner,
                if (_overall(context) case final overall?) overall,
                if (favourites.isNotEmpty) section(context.l10n.groupListFavorites, favourites),
                if (groups.isNotEmpty) section(context.l10n.groupListGroups, groups),
                // "All friends" opens the friends screen; there are friends
                // to list once a group is shared.
                if (friends.isNotEmpty) section(context.l10n.groupListFriends, friends, allFriends: true),
                if (archived.isNotEmpty)
                  _collapsedSection(
                    context,
                    caption: context.l10n.groupListArchived,
                    count: archived.length,
                    open: archivedOpen,
                    onToggle: () => _toggleArchived(!archivedOpen),
                    child: rows(archived),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The Archived section: folded away until opened, its count beside the
  /// name. Opened, its groups are the same rows as the others.
  Widget _collapsedSection(
    BuildContext context, {
    required String caption,
    required int count,
    required bool open,
    required VoidCallback onToggle,
    required Widget child,
  }) {
    // The whole caption row is the button (the tap target spans the row and
    // is at least 48 high); a screen reader hears "Archived, 3" as a button
    // that is expanded or collapsed, not a bare number.
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: GroupedCaption.listMargin,
          child: Semantics(
            button: true,
            expanded: open,
            label: '$caption, $count',
            excludeSemantics: true,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: onToggle,
                borderRadius: BorderRadius.circular(12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(children: [
                      Expanded(
                        child: Text(caption,
                            style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: SpliitColors.of(context).secondaryContent)),
                      ),
                      Text('$count',
                          style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: SpliitColors.of(context).secondaryContent)),
                      const SizedBox(width: 4),
                      Icon(open ? Icons.expand_less : Icons.expand_more,
                          size: 20, color: SpliitColors.of(context).secondaryContent),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (open) child,
      ],
    );
  }

  /// Whether the Archived section is open; closed on a fresh screen, as the
  /// web's starts closed.
  bool _archivedOpen = false;

  void _toggleArchived(bool open) {
    setState(() => _archivedOpen = open);
  }

  /// Why the list may not be up to date, most important first.
  Widget? _banner(BuildContext context) {
    final l10n = context.l10n;
    if (widget.sessionExpired) {
      return NoticeBanner(
        icon: Icons.lock_clock_outlined,
        message: l10n.sessionExpiredBanner,
        action: l10n.signInSubmit,
        onAction: widget.onSignInAgain,
      );
    }
    final kept = [
      for (final row in _groups)
        if (_keptForUnsent.contains(row.id)) row.name,
    ];
    if (kept.isNotEmpty) {
      return NoticeBanner(
          icon: Icons.sync_problem,
          message: l10n.groupListKeptForUnsent(kept.join(', ')));
    }
    if (_syncError case final message?) {
      return NoticeBanner(
        icon: Icons.cloud_off_outlined,
        message: message,
        action: l10n.commonRetry,
        onAction: _syncEnabled ? () => unawaited(_sync()) : null,
      );
    }
    return null;
  }

  String _sortLabel(GroupListSort sort) => switch (sort) {
        GroupListSort.firstExpense => context.l10n.groupListSortFirst,
        GroupListSort.lastExpense => context.l10n.groupListSortLast,
        GroupListSort.created => context.l10n.groupListSortCreated,
        GroupListSort.lastOpened => context.l10n.groupListSortOpened,
      };

  Future<void> _setSort(GroupListSort sort) async {
    try {
      await _settings.setGroupListSort(sort.name);
      if (mounted) await _load();
    } catch (e, st) {
      _showSaveError(e, st, 'Saving the group list sort');
    }
  }

  void _showSaveError(Object e, StackTrace st, String operation) {
    final error = ErrorReporter.instance.report(e, st, operation: operation);
    if (!mounted) return;
    showErrorSnackBar(context, context.l10n.appSettingsSaveError,
        diagnostics: error.diagnostics);
  }

  Future<void> _performGroupAction(GroupRow row, String action) async {
    if (!mounted) return;
    _dismissVersions[row.id] = (_dismissVersions[row.id] ?? 0) + 1;
    try {
      switch (action) {
        case 'favorite':
          final favorite = row.organization != GroupOrganization.favorite;
          await _client.setGroupStarred(row.id, favorite);
          await widget.db.setGroupOrganization(
              row.id,
              favorite
                  ? GroupOrganization.favorite
                  : GroupOrganization.active);
          await _favoriteChanged(row, favorite);
        case 'archive':
          final archived = row.organization != GroupOrganization.archived;
          if (archived) {
            try {
              await _client.archiveGroup(row.id, true);
            } on SpliitApiException catch (e) {
              if (!e.isPreconditionFailed || !mounted) rethrow;
              final force = await showConfirmDialog(context,
                  title: context.l10n.groupListArchive,
                  message: [context.l10n.groupListArchiveBalances],
                  action: context.l10n.groupListArchive,
                  destructive: true);
              if (!force) return;
              await _client.archiveGroup(row.id, true, force: true);
            }
          } else {
            await _client.archiveGroup(row.id, false);
          }
          await widget.db.setGroupOrganization(
              row.id,
              archived
                  ? GroupOrganization.archived
                  : GroupOrganization.active);
          if (row.organization == GroupOrganization.favorite && archived) {
            await _favoriteChanged(row, false);
          }
        case 'remove':
          final left = await leaveGroupWithConfirmation(context,
              client: _client,
              db: widget.db,
              groupId: row.id,
              name: row.name,
              removed: _keptForUnsent.contains(row.id));
          if (left) unawaited(Haptics.deleted());
      }
    } on SpliitApiException catch (e, st) {
      if (!mounted) return;
      final error =
          ErrorReporter.instance.report(e, st, operation: 'Updating a group');
      showErrorSnackBar(context,
          apiErrorText(context, e, forbidden: context.l10n.groupListAdminOnly),
          diagnostics: error.diagnostics);
    } catch (e, st) {
      _showSaveError(e, st, 'Updating group ${row.id}');
    } finally {
      if (mounted) await _load();
    }
  }

  Future<void> _favoriteChanged(GroupRow row, bool favorite) async {
    final downloads = ReceiptDownloader.of(widget.db);
    if (favorite) {
      unawaited(downloads.run(row.id, _client));
    } else {
      await downloads.unfavorited(row.id);
    }
  }

  /// The day a group scheduled for deletion goes, as a calendar date in the
  /// phone's zone.
  String _deletionDate(DateTime when) {
    final local = when.toLocal();
    return formatDate(DateTime(local.year, local.month, local.day),
        locale: context.regionalDateLocale);
  }

  String _sortDateText(GroupRow row, {bool spoken = false}) {
    final date = groupSortDate(row, _sort, _dateSpans);
    if (date == null) return '—';
    final local = switch (_sort) {
      GroupListSort.firstExpense || GroupListSort.lastExpense => date,
      GroupListSort.created || GroupListSort.lastOpened => date.toLocal(),
    };
    return spoken
        ? formatDate(local, locale: context.appLocale)
        : formatShortDate(local, locale: context.appLocale);
  }

  static const _nameStyle = TextStyle(fontWeight: FontWeight.w600);

  String? _spokenSortDate(GroupRow row) {
    final l10n = context.l10n;
    final date = groupSortDate(row, _sort, _dateSpans);
    if (date == null) {
      return switch (_sort) {
        GroupListSort.firstExpense || GroupListSort.lastExpense =>
          l10n.groupListSpokenNoExpenses,
        GroupListSort.created || GroupListSort.lastOpened => null,
      };
    }
    final text = _sortDateText(row, spoken: true);
    return switch (_sort) {
      GroupListSort.firstExpense => l10n.groupListSpokenFirstExpense(text),
      GroupListSort.lastExpense => l10n.groupListSpokenLastExpense(text),
      GroupListSort.created => l10n.groupListSpokenCreated(text),
      GroupListSort.lastOpened => l10n.groupListSpokenOpened(text),
    };
  }

  Widget _groupTile(GroupRow row) {
    final count = row.memberCount > 0
        ? row.memberCount
        : (jsonDecode(row.participantsJson) as List).length;
    final downloads = ReceiptDownloader.of(widget.db);
    void retryDownloads() => unawaited(
        downloads.run(row.id, _client, retry: true));
    // A group scheduled for deletion is read-only until its date: Cloud
    // refuses archiving and leaving it, so neither is offered.
    final deleting = row.scheduledDeletionAt != null;
    final actions = [
      GroupRowAction(
          label: row.organization == GroupOrganization.favorite
              ? context.l10n.groupListUnfavorite
              : context.l10n.groupListFavorite,
          icon: row.organization == GroupOrganization.favorite
              ? Icons.star_border
              : Icons.star,
          onSelected: () => _performGroupAction(row, 'favorite')),
      if (!deleting && (row.role == 'ADMIN' || row.role == null) && row.groupType != 'FRIEND')
        GroupRowAction(
            label: row.organization == GroupOrganization.archived
                ? context.l10n.groupListUnarchive
                : context.l10n.groupListArchive,
            icon: row.organization == GroupOrganization.archived
                ? Icons.unarchive_outlined
                : Icons.archive_outlined,
            onSelected: () => _performGroupAction(row, 'archive')),
      if (!deleting && row.groupType != 'FRIEND')
        GroupRowAction(
          label: context.l10n.groupListLeaveAction,
          icon: Icons.logout,
          destructive: true,
          onSelected: () => _performGroupAction(row, 'remove')),
    ];
    final spokenDate = _spokenSortDate(row);
    final net = _nets[row.id];
    final isFriend = row.groupType == 'FRIEND';
    final deletion = row.scheduledDeletionAt == null ? null : _deletionDate(row.scheduledDeletionAt!);
    final spoken = spokenSentences([
      row.name,
      if (deletion != null) context.l10n.groupDeletionSpoken(deletion),
      if (net != null && net > 0) context.l10n.groupListSpokenOwed(_money(row, net)),
      if (net != null && net < 0) context.l10n.groupListSpokenOwe(_money(row, -net)),
      if (net == 0) context.l10n.groupListSettledUp,
      if (spokenDate != null) spokenDate,
      if (isFriend)
        context.l10n.groupListFriendCount(count)
      else
        context.l10n.groupListParticipantCount(count),
    ], context.l10n.spokenSentenceEnd);
    final clip = ReceiptRowClip();
    return GroupRowActions(
      key: ValueKey('${row.id}_${_dismissVersions[row.id] ?? 0}'),
      actions: actions,
      builder: (context, openMenu) => Stack(children: [
        ListTile(
          contentPadding:
              const EdgeInsetsDirectional.only(start: GroupedSection.inset, end: 4),
          // A friend ledger is a person: initials on a circle. A group is its
          // emoji, or initials in its own color, on a rounded square.
          leading: isFriend
              ? Monogram(name: row.name, color: _friendColor(row), radius: 22)
              : GroupMonogram(id: row.id, name: row.name, emoji: row.emoji, color: row.color),
          title: Semantics(
            label: spoken,
            customSemanticsActions: {
              for (final action in actions)
                CustomSemanticsAction(label: action.label):
                    action.onSelected,
            },
            excludeSemantics: true,
            child: LayoutBuilder(builder: (context, constraints) {
              final style =
                  DefaultTextStyle.of(context).style.merge(_nameStyle);
              final longestWord = row.name
                  .split(' ')
                  .map((word) => (TextPainter(
                          text: TextSpan(text: word, style: style),
                          textDirection: Directionality.of(context),
                          textScaler: MediaQuery.textScalerOf(context),
                          maxLines: 1)
                        ..layout())
                      .width)
                  .fold(0.0, (a, b) => a > b ? a : b);
              return Row(children: [
                Expanded(child: Text(row.name, style: _nameStyle)),
                ReceiptDownloadIndicator(
                  row: clip,
                  status: downloads.status(row.id),
                  onRetry: retryDownloads,
                  maxRowSize: constraints.maxWidth - longestWord - 1,
                ),
              ]);
            }),
          ),
          subtitle: ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (net != null) ...[
                    _netAmount(row, net),
                    const SizedBox(height: 2),
                  ],
                  _caption(row, count),
                  // A group on its way out says when, as Cloud's own badge does.
                  if (deletion != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.delete_outline,
                            size: 14, color: Theme.of(context).colorScheme.error),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(context.l10n.groupDeletionListBadge(deletion),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: DefaultTextStyle.of(context)
                                  .style
                                  .copyWith(color: Theme.of(context).colorScheme.error)),
                        ),
                      ]),
                    ),
                ],
              ),
            ),
          ),
          // A tap on the row opens the group; the actions have a button
          // of their own rather than hiding behind a long press.
          trailing: IconButton(
            icon: const Icon(Icons.more_vert),
            color: SpliitColors.of(context).secondaryContent,
            tooltip: context.l10n.groupListActions(row.name),
            onPressed: openMenu,
          ),
          onTap: () => _openGroup(row),
          onLongPress: openMenu,
        ),
        Positioned(
          top: 0,
          left: 0,
          child: ReceiptDownloadTapArea(
              row: clip,
              status: downloads.status(row.id),
              onRetry: retryDownloads),
        ),
      ]),
    );
  }

  /// The color of a friend ledger's round monogram: by the id it is stored
  /// under, as the group's color by id has always been.
  Color _friendColor(GroupRow row) => monogramPalette[groupColorIndex(row.id)];

  /// Where the user stands in the group, in words as the web's card says it:
  /// "You owe €12.00", "You are owed €12.00" or "Settled up", colored as
  /// Balances colors it. A line of its own, under the group's name.
  Widget _netAmount(GroupRow row, int net) {
    final colors = SpliitColors.of(context);
    final l10n = context.l10n;
    final money = _money(row, net.abs());
    final text = net > 0
        ? l10n.groupListOwedLine(money)
        : net < 0
            ? l10n.groupListOweLine(money)
            : l10n.groupListSettledUp;
    final color = net > 0
        ? colors.moneyPositive
        : net < 0
            ? colors.moneyNegative
            : colors.secondaryContent;
    final icon = net > 0
        ? LucideIcons.arrowDownLeft
        : net < 0
            ? LucideIcons.arrowUpRight
            : LucideIcons.circleCheck;
    return _NetLine(icon: icon, color: color, text: text);
  }

  /// The row's last line: the date the list is sorted by, and how many people
  /// are there, side by side on one line (the date shrinks, as it always did,
  /// when both don't fit; the two never stack).
  Widget _caption(GroupRow row, int count) {
    final dateText = _sortDateText(row);
    return Row(children: [
      Flexible(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
        const CaptionIcon(LucideIcons.calendar),
        const SizedBox(width: 4),
        Flexible(
            child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(dateText, maxLines: 1, softWrap: false))),
      ])),
      const SizedBox(width: 12),
      Row(mainAxisSize: MainAxisSize.min, children: [
        const CaptionIcon(LucideIcons.users),
        const SizedBox(width: 4),
        Text('$count'),
      ]),
    ]);
  }
}

/// A group's balance in the list, in words, on a line of its own: an arrow,
/// then the sentence in Balances' colors, wrapping to a second line when a
/// narrow phone at large text needs one rather than cutting the amount off.
class _NetLine extends StatelessWidget {
  const _NetLine({required this.icon, required this.color, required this.text});
  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.only(top: 1), child: CaptionIcon(icon, color: color)),
      const SizedBox(width: 4),
      Flexible(
        child: Text(text,
            maxLines: 2,
            softWrap: true,
            style: const TextStyle(
                    fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])
                .copyWith(color: color)),
      ),
    ]);
  }
}


