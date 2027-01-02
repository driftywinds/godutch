import 'dart:async';

import 'package:flutter/material.dart';

import '../api/spliit_client.dart';
import '../db/app_database.dart';
import '../l10n/context_l10n.dart';
import '../l10n/currency_names.dart';
import '../models/currency.dart';
import '../models/group.dart';
import '../models/group_organization.dart';
import '../services/date_span_calculator.dart';
import '../services/group_appearance.dart';
import '../services/error_reporting.dart';
import '../services/settings_service.dart';
import '../theme.dart';
import '../utils/date_format.dart';
import '../utils/request_id.dart';
import '../widgets/api_error_text.dart';
import '../widgets/bottom_inset.dart';
import '../widgets/app_switch.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/currency_picker.dart';
import '../widgets/error_message.dart';
import '../widgets/flag_glyph.dart';
import '../widgets/group_appearance_sheets.dart';
import '../widgets/group_monogram.dart';
import '../widgets/grouped_section.dart';
import '../widgets/leave_group.dart';
import '../widgets/notice_banner.dart';
import '../widgets/top_bar_buttons.dart';
import 'join_group_screen.dart' show cacheJoinedGroup;
import 'members_screen.dart';

/// The cloud group settings: name, appearance, notes, currency, archive/delete
/// and leaving. Members and invitations have a screen of their own, opened
/// from a row here.
///
/// Membership is no longer edited as a free-text participant list: Cloud
/// binds every participant to an account, so people join through an
/// invite link, and admins change roles/remove members from the Members
/// screen. Spliit Cloud also refuses a currency change once expenses exist,
/// because stored amounts are in that currency.
class GroupSettingsScreen extends StatefulWidget {
  const GroupSettingsScreen({
    super.key,
    required this.client,
    required this.db,
    required this.group,
    this.activeUserId,
  }) : creating = false;

  GroupSettingsScreen.create({
    super.key,
    required this.db,
    SpliitClient? client,
    SpliitClient Function(String baseUrl)? clientFactory,
  })  : client = client ??
            clientFactory?.call('https://api.spliit.cloud') ??
            SpliitClient(baseUrl: 'https://api.spliit.cloud'),
        group = null,
        activeUserId = null,
        creating = true;

  final SpliitClient client;
  final AppDatabase db;
  final Group? group;
  final String? activeUserId;
  final bool creating;

  @override
  State<GroupSettingsScreen> createState() => _GroupSettingsScreenState();
}

class _GroupSettingsScreenState extends State<GroupSettingsScreen> {
  late final _nameController =
      TextEditingController(text: widget.group?.name ?? '');
  late final _informationController =
      TextEditingController(text: widget.group?.information ?? '');
  late Currency _selectedCurrency = widget.creating
      ? defaultCurrencyFor(WidgetsBinding.instance.platformDispatcher.locale)
      : currencyByCode(widget.group?.currencyCode);
  late final _customSymbolController = TextEditingController(
      text: widget.creating ? _selectedCurrency.symbol : widget.group?.currency ?? '');

  bool _saving = false;
  String? _error;
  String? _errorDiagnostics;
  DateSpan? _dateSpan;

  /// The appearance picked here, as Cloud stores it: null leaves what the
  /// group has, '' means none. [color] is a palette id or `#rrggbb`.
  String? _emoji;
  String? _color;

  /// The appearance the group was last known to have, to send only what
  /// changed and to know whether anything did. The group as last read (the
  /// cache's latest for it), so after a save or a refresh the comparison
  /// starts again from its new look.
  String get _initialEmoji => _group?.emoji ?? '';
  String get _initialColor => _group?.color ?? '';

  /// A group this form already created. If reading it back failed, Save
  /// must retry the read, never create a second group.
  String? _createdGroupId;

  bool get _creating => widget.creating;

  /// The group as last read: the one the screen opened with, until an
  /// action here (archiving, scheduling deletion) reads it again.
  late Group? _group = widget.group;

  /// The name, notes and currency are the admins' to change, and nobody's
  /// while the group is archived.
  bool get _editable => _creating || (_group?.canManage ?? false);

  final _createId = RequestId();

  /// Whether leaving now loses something typed. A friend ledger's name isn't
  /// editable, so a change to it doesn't count.
  bool get _dirty {
    if (!_editable) return false;
    final group = _group;
    if (group == null) {
      return _nameController.text.trim().isNotEmpty ||
          _informationController.text.trim().isNotEmpty;
    }
    return (!group.isFriendLedger && _nameController.text.trim() != group.name.trim()) ||
        _informationController.text.trim() != (group.information ?? '').trim() ||
        _currencyChanged(group) ||
        (!group.isFriendLedger &&
            ((_emoji ?? _initialEmoji) != _initialEmoji ||
                (_color ?? _initialColor) != _initialColor));
  }

  /// Whether another currency (or custom symbol) was picked than [group]'s.
  bool _currencyChanged(Group group) =>
      _selectedCurrency.code != currencyByCode(group.currencyCode).code ||
      (_selectedCurrency.code.isEmpty &&
          _customSymbolController.text.trim() != group.currency.trim());

  Future<void> _confirmDiscard() async {
    final discard = await showConfirmDialog(context,
        title: context.l10n.expenseDiscardChangesTitle,
        action: context.l10n.expenseReceiptsDiscard,
        destructive: true);
    if (discard && mounted) Navigator.of(context).pop();
  }

  String _errorText(Object error) => error is SpliitApiException
      ? apiErrorText(context, error, forbidden: context.l10n.groupListAdminOnly)
      : classifyError(error) == ErrorKind.connection
          ? context.l10n.errorConnection
          : context.l10n.groupSettingsSaveFailed;

  @override
  void initState() {
    super.initState();
    if (!_creating) {
      _seeded = true;
      _watchCachedMeta();
      unawaited(_loadMuted());
      // A refresh or another screen's save updates the group this form is
      // about; what was typed here (an unsaved pick included) isn't thrown
      // away by it.
      _groupSub = widget.db.watchCachedGroup(widget.group!.id).listen((fresh) {
        if (!mounted || fresh == null || _saving) return;
        setState(() => _group = fresh);
      });
    }
  }

  /// Whether this group's notifications are switched off on this device;
  /// null until it's read. Device-local, and never part of the form's Save.
  bool? _muted;

  Future<void> _loadMuted() async {
    try {
      final muted = await SettingsService().notificationMutedGroups();
      if (mounted) setState(() => _muted = muted.contains(_group?.id));
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Reading the notification settings');
    }
  }

  /// Switches this group's notifications [notify] on. Unmuting starts from
  /// now rather than ringing for what was missed while muted.
  Future<void> _setMuted(bool notify) async {
    final groupId = _group?.id;
    if (groupId == null) return;
    final previous = _muted ?? false;
    setState(() => _muted = !notify);
    try {
      await SettingsService().setNotificationGroupMuted(groupId, !notify);
      if (notify) {
        // Forgotten first: should the newest entry not be readable now, the
        // next check starts from the newest it finds, without ringing.
        await widget.db.forgetGroupSeen(groupId);
        unawaited(_markNewestSeen(groupId));
      }
    } catch (e, st) {
      if (mounted) setState(() => _muted = previous);
      final error = ErrorReporter.instance.report(e, st, operation: 'Saving an app setting');
      if (mounted) {
        showErrorSnackBar(context, context.l10n.appSettingsSaveError,
            diagnostics: error.diagnostics);
      }
    }
  }

  Future<void> _markNewestSeen(String groupId) async {
    try {
      final page = await widget.client.fetchActivities(groupId: groupId, limit: 1);
      if (page.activities.firstOrNull case final newest?) {
        await widget.db.markGroupSeen(groupId, activityId: newest.id, at: newest.time);
      }
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Reading the newest activity');
    }
  }

  bool _seeded = false;
  StreamSubscription<List<ExpenseRow>>? _expensesSub;
  StreamSubscription<Group?>? _groupSub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_seeded || !_creating) return;
    _seeded = true;
    _selectedCurrency = defaultCurrencyFor(View.of(context).platformDispatcher.locale);
    _customSymbolController.text = _selectedCurrency.symbol;
  }

  @override
  void dispose() {
    _expensesSub?.cancel();
    _groupSub?.cancel();
    _nameController.dispose();
    _informationController.dispose();
    _customSymbolController.dispose();
    super.dispose();
  }

  /// The cached span follows every write, not just the first read: a
  /// background refresh or a sync finishing updates it live (#55).
  void _watchCachedMeta() {
    final group = _group;
    if (group == null) return;
    _expensesSub = widget.db.watchExpensesForGroup(group.id).listen((rows) {
      if (!mounted) return;
      setState(() => _dateSpan = computeDateSpan(rows));
    });
  }

  Future<void> _pickCurrency() async {
    final picked = await pickCurrency(
      context,
      currencies: [Currency.custom, ...supportedCurrencies],
      selectedCode: _selectedCurrency.code,
    );
    if (picked == null) return;
    setState(() {
      _selectedCurrency = picked;
      if (picked.code.isNotEmpty) _customSymbolController.text = picked.symbol;
    });
  }

  String? _problem(String name, bool isCustom, String symbol) {
    final l10n = context.l10n;
    if (name.isEmpty) return l10n.groupSettingsNameRequired;
    if (name.length < 2 || name.length > 50) return l10n.groupSettingsNameLength;
    if (isCustom && symbol.isEmpty) return l10n.groupSettingsSymbolRequired;
    return null;
  }

  Future<void> _save() async {
    final name = _nameController.text.trim();
    final information = _informationController.text.trim();
    final isCustom = _selectedCurrency.code.isEmpty;
    final currencySymbol =
        isCustom ? _customSymbolController.text.trim() : _selectedCurrency.symbol;
    final problem = _problem(name, isCustom, currencySymbol);
    if (problem != null) {
      setState(() {
        _error = problem;
        _errorDiagnostics = null;
      });
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
      _errorDiagnostics = null;
    });
    try {
      if (_creating) {
        final id = _createdGroupId ??
            await widget.client.createGroup(
              name: name,
              information: information,
              currency: currencySymbol,
              currencyCode: isCustom ? null : _selectedCurrency.code,
              participantNames: [
                widget.client.connection.account?.name ?? context.l10n.createGroupMe,
              ],
              emoji: _emoji,
              color: _color,
              requestId: _createId.forPayload(
                  '$name\n$information\n$currencySymbol\n${_selectedCurrency.code}\n${_emoji ?? ''}\n${_color ?? ''}'),
            );
        _createdGroupId = id;
        final group = await widget.client.fetchGroup(id);
        await cacheJoinedGroup(
          db: widget.db,
          group: group,
          expenses: const [],
          serverUrl: widget.client.baseUrl,
          settings: SettingsService(),
        );
        if (!mounted) return;
        Navigator.of(context).pop(group.id);
        return;
      }
      final group = _group!;
      // Only what changed: null leaves a field as the group has it. Cloud
      // ignores appearance on a friend ledger, so it's never sent there.
      final emoji = group.isFriendLedger ? null : _emoji;
      final color = group.isFriendLedger ? null : _color;
      // Cloud refuses a currency that differs in any way from what it stores
      // once there are expenses: one that wasn't changed here isn't sent.
      final currencyChanged = _currencyChanged(group);
      await widget.client.updateGroup(
        groupId: group.id,
        name: name,
        information: information,
        currency: currencyChanged ? currencySymbol : null,
        currencyCode: !currencyChanged || isCustom ? null : _selectedCurrency.code,
        participants: group.participants,
        emoji: emoji == _initialEmoji ? null : emoji,
        color: color == _initialColor ? null : color,
      );
      final fresh = await widget.client.fetchGroup(group.id);
      await widget.db.cacheGroup(fresh);
      if (!mounted) return;
      // Saved: the picks are the group's own look now (the form closes; if
      // this save ever stayed open, its comparison starts from the fresh one).
      _emoji = null;
      _color = null;
      Navigator.of(context).pop(fresh);
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Saving group settings');
      if (!mounted) return;
      setState(() {
        _error = _errorText(e);
        _errorDiagnostics = error.diagnostics;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// What the group has now, or the picker's value while it isn't saved yet.
  String get _currentEmoji => _emoji ?? _initialEmoji;
  String get _currentColor => _color ?? _initialColor;

  Future<void> _pickEmoji() async {
    final picked = await showGroupEmojiSheet(context, current: _currentEmoji);
    if (picked == null || !mounted) return;
    setState(() => _emoji = picked);
  }

  Future<void> _pickColor() async {
    final picked = await showGroupColorSheet(context, current: _currentColor);
    if (picked == null || !mounted) return;
    setState(() => _color = picked);
  }

  Future<void> _openMembers() async {
    final group = _group;
    if (group == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MembersScreen(
          client: widget.client,
          db: widget.db,
          group: group,
          activeUserId: widget.activeUserId,
        ),
      ),
    );
  }

  Future<void> _archive(bool archived) async {
    final group = _group;
    if (group == null) return;
    try {
      if (archived) {
        try {
          await widget.client.archiveGroup(group.id, true);
        } on SpliitApiException catch (e) {
          if (!e.isPreconditionFailed || !mounted) rethrow;
          final force = await showConfirmDialog(context,
              title: context.l10n.groupListArchive,
              message: [context.l10n.groupListArchiveBalances],
              action: context.l10n.groupListArchive,
              destructive: true);
          if (!force) return;
          await widget.client.archiveGroup(group.id, true, force: true);
        }
      } else {
        await widget.client.archiveGroup(group.id, false);
      }
      final fresh = await widget.client.fetchGroup(group.id);
      await widget.db.cacheGroup(fresh);
      await widget.db.setGroupOrganization(
          group.id,
          fresh.archived
              ? GroupOrganization.archived
              : GroupOrganization.active);
      if (!mounted) return;
      Navigator.of(context).pop(fresh);
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Archiving the group');
      if (!mounted) return;
      showErrorSnackBar(context, _errorText(e), diagnostics: error.diagnostics);
    }
  }

  /// Schedules the group for deletion, seven days from now: it stays readable
  /// and becomes read-only until then, and an admin can still undo it. The
  /// dialog says so, in Cloud's own words.
  Future<void> _delete() async {
    final group = _group;
    if (group == null || group.scheduledDeletionAt != null) return;
    final l10n = context.l10n;
    final friend = group.isFriendLedger;
    final unsent = await widget.db.unsentExpenseCount(groupId: group.id);
    if (!mounted) return;
    final confirmed = await showConfirmDialog(context,
        title: friend ? l10n.groupSettingsDeleteFriendTitle : l10n.groupSettingsDeleteTitle,
        message: [
          friend ? l10n.groupSettingsDeleteFriendBody(group.name) : l10n.groupSettingsDeleteBodyScheduled(group.name),
          l10n.groupSettingsDeleteSoon,
          if (friend) l10n.groupSettingsDeleteFriendSoon else l10n.groupSettingsDeleteSoonBody,
          l10n.groupSettingsDeleteNote,
          if (unsent > 0) l10n.unsentExpensesLost(unsent),
        ],
        action: l10n.groupSettingsDeleteSchedule,
        cancel: l10n.commonCancel,
        destructive: true);
    if (!confirmed || !mounted) return;
    try {
      final until = await widget.client.deleteGroup(group.id);
      // The group is not gone yet: it's read-only until the date Cloud gave.
      // Read it back so the cached row shows the date and the banner, and
      // leave settings open rather than closing as if it had been deleted.
      Group fresh;
      try {
        fresh = await widget.client.fetchGroup(group.id);
      } catch (e, st) {
        ErrorReporter.instance.report(e, st, operation: 'Reading the group after scheduling deletion');
        fresh = group.copyWith(
            scheduledDeletionAt: until ?? DateTime.now().add(const Duration(days: 7)));
      }
      await widget.db.cacheGroup(fresh);
      if (!mounted) return;
      setState(() => _group = fresh);
      Navigator.of(context).pop(fresh);
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Scheduling the group\'s deletion');
      if (!mounted) return;
      showErrorSnackBar(context, _errorText(e), diagnostics: error.diagnostics);
    }
  }

  Future<void> _leave() async {
    final group = _group;
    if (group == null) return;
    try {
      final left = await leaveGroupWithConfirmation(context,
          client: widget.client, db: widget.db, groupId: group.id, name: group.name);
      if (!left || !mounted) return;
      Navigator.of(context).pop();
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Leaving the group');
      if (!mounted) return;
      showErrorSnackBar(context, _errorText(e), diagnostics: error.diagnostics);
    }
  }

  @override
  Widget build(BuildContext context) {
    final group = _group;
    final isCustom = _selectedCurrency.code.isEmpty;
    final isAdmin = !_creating && group?.isAdmin == true;
    final friend = group?.isFriendLedger == true;
    final deleting = group?.scheduledDeletionAt != null;
    // A friend ledger is named after the other person: Cloud ignores a name
    // change on it, so there is nothing to edit there.
    final nameEditable = _editable && !friend;
    // Cloud refuses these on a friend ledger, so they aren't offered: leaving
    // (use delete), archiving (only a settled shared history can be), and
    // inviting anyone (it's always just the two of you). Its appearance is
    // ignored too, so the card isn't shown there.
    final canLeave = !_creating && !friend;
    final canArchive = isAdmin && !friend && !deleting;
    final canDelete = isAdmin && group?.archived != true && !deleting;
    final showAppearance = !friend;
    final memberCount = group?.members.where((m) => m.isActive).length ?? 0;
    // Rebuilt as the form is typed in: whether Back asks first depends on
    // it.
    return ListenableBuilder(
      listenable: Listenable.merge(
          [_nameController, _informationController, _customSymbolController]),
      builder: (context, child) => PopScope<Object?>(
        canPop: !_dirty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !_saving) _confirmDiscard();
        },
        child: child!,
      ),
      child: Scaffold(
      appBar: AppBar(
        title: Text(_creating
            ? context.l10n.createGroupTitle
            : context.l10n.groupSettingsTitle),
        actions: [
          if (_editable)
            TopBarButtons(children: [
              _saving
                  ? SizedBox.square(
                      dimension: TopBarButtons.slotSize(context),
                      child: const Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  : IconButton(
                      icon: const Icon(Icons.check),
                      tooltip: _creating
                          ? context.l10n.createGroupSubmitTooltip
                          : context.l10n.groupSettingsSaveTooltip,
                      onPressed: _save,
                    ),
            ]),
        ],
      ),
      body: AboveBottomBar(
        child: Theme(
          data: Theme.of(context).copyWith(
            inputDecorationTheme: const InputDecorationTheme(
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
              errorBorder: InputBorder.none,
              focusedErrorBorder: InputBorder.none,
              filled: false,
            ),
          ),
          child: GroupedScrollClip(
            child: ListView(
              keyboardDismissBehavior:
                  ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.symmetric(vertical: 16),
              children: [
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: ErrorMessage(_error!, diagnostics: _errorDiagnostics),
                  ),
                if (!_creating && deleting)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: NoticeBanner(
                      icon: Icons.delete_outline,
                      message: context.l10n.groupSettingsReadOnlyBannerDeleting,
                      margin: EdgeInsets.zero,
                    ),
                  ),
                GroupedSection(children: [
                  if (showAppearance)
                    _appearancePreview(context, _nameController.text.trim()),
                  _cell(TextField(
                    controller: _nameController,
                    readOnly: !nameEditable,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                        labelText: context.l10n.groupSettingsNameLabel,
                        helperText: friend ? context.l10n.groupSettingsFriendNameLocked : null),
                  )),
                  InkWell(
                    onTap: _editable ? _pickCurrency : null,
                    child: _cell(InputDecorator(
                      decoration: InputDecoration(
                          labelText: context.l10n.groupSettingsCurrencyLabel),
                      child: Row(
                        children: [
                          if (_selectedCurrency.flagEmoji.isNotEmpty) ...[
                            FlagGlyph(_selectedCurrency.flagEmoji, size: 18),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                              child: Text(localizedCurrencyLabel(
                                  context, _selectedCurrency))),
                          if (_editable) const Icon(Icons.unfold_more, size: 20),
                        ],
                      ),
                    )),
                  ),
                  if (isCustom)
                    _cell(TextField(
                      controller: _customSymbolController,
                      readOnly: !_editable,
                      decoration: InputDecoration(
                        labelText: context.l10n.groupSettingsSymbolLabel,
                        hintText: context.l10n.groupSettingsSymbolHint,
                        helperText: context.l10n.groupSettingsSymbolHelper,
                      ),
                      maxLength: 5,
                    )),
                  if (!_creating)
                    _cell(InputDecorator(
                      decoration: InputDecoration(
                          labelText: context.l10n.groupSettingsDateSpanLabel),
                      child: Text(formatDateSpan(_dateSpan,
                          locale: context.appLocale)),
                    )),
                ]),
                if (showAppearance) _appearanceCard(context),
                if (_editable || _informationController.text.trim().isNotEmpty)
                  GroupedSection(children: [
                  _cell(TextField(
                    controller: _informationController,
                    readOnly: !_editable,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      labelText: context.l10n.groupSettingsInfoLabel,
                      hintText: context.l10n.groupSettingsInfoHint,
                      alignLabelWithHint: true,
                    ),
                    minLines: 2,
                    maxLines: 6,
                    maxLength: _editable ? 10000 : null,
                  )),
                ]),
                if (!_creating) ...[
                  // Device-local, applied at once: not part of the form's
                  // Save like the name and notes above.
                  GroupedSection(
                    caption: context.l10n.notificationsTitle,
                    children: [
                      ListTile(
                        leading: Icon(_muted == true
                            ? Icons.notifications_off_outlined
                            : Icons.notifications_active_outlined),
                        title: Text(context.l10n.notificationsMaster),
                        subtitle: Text(_muted == true
                            ? context.l10n.groupSettingsNotificationsMuted
                            : context.l10n.groupSettingsNotificationsHint),
                        trailing: AppSwitch(
                          value: _muted != true,
                          onChanged: _muted == null ? null : _setMuted,
                        ),
                      ),
                    ],
                  ),
                  GroupedSection(
                    children: [
                      // Members and their roles are on their own screen now.
                      ListTile(
                        leading: const Icon(Icons.people_outline),
                        title: Text(context.l10n.groupSettingsMembersHeading),
                        subtitle: Text(context.l10n.membersCount(memberCount)),
                        trailing: GroupedRow.chevron(context),
                        onTap: () => _openMembers(),
                      ),
                    ],
                  ),
                  GroupedSection(
                    dividerIndent: 56,
                    children: [
                      if (canLeave) ...[
                        ListTile(
                          enabled: group?.isReadOnly != true,
                          leading: const Icon(Icons.logout),
                          title: Text(context.l10n.groupListLeaveAction),
                          subtitle: Text(context.l10n.groupSettingsLeaveBody),
                          onTap: group?.isReadOnly == true ? null : _leave,
                        ),
                      ],
                      if (canArchive)
                        ListTile(
                          leading: Icon(group?.archived == true
                              ? Icons.unarchive_outlined
                              : Icons.archive_outlined),
                          title: Text(group?.archived == true
                              ? context.l10n.groupListUnarchive
                              : context.l10n.groupListArchive),
                          subtitle: Text(context.l10n.groupSettingsArchiveBody),
                          onTap: () => _archive(group?.archived != true),
                        ),
                      if (canDelete)
                        ListTile(
                          leading: Icon(Icons.delete_outline,
                              color: Theme.of(context).colorScheme.error),
                          title: Text(
                              friend
                                  ? context.l10n.groupSettingsDeleteFriend
                                  : context.l10n.groupSettingsDelete,
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.error)),
                          onTap: _delete,
                        ),
                    ],
                  ),
                ],
                if (_creating)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      context.l10n.createGroupInviteHint,
                      textAlign: TextAlign.center,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(
                              color:
                                  Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }

  Widget _cell(Widget field) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: field,
      );

  /// The appearance preview, at the top of the form beside the name and
  /// currency: the group's tile as the group list and title bar draw it.
  /// Tapping it opens the emoji picker (the first of the Appearance card's
  /// rows). See [_appearanceCard] for both pickers.
  Widget _appearancePreview(BuildContext context, String name) {
    final l10n = context.l10n;
    return Padding(
      // Same vertical padding as a row of the card's other tiles.
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(children: [
        GroupMonogram(
          id: _group?.id ?? '',
          name: name.isEmpty ? l10n.groupAppearanceUntitled : name,
          emoji: _currentEmoji,
          color: _currentColor,
          size: 36,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            l10n.groupAppearanceLabel,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: SpliitColors.of(context).secondaryContent),
          ),
        ),
      ]),
    );
  }

  String _colorLabel(BuildContext context, Color? value) {
    final l10n = context.l10n;
    final color = _currentColor;
    if (groupColorPalette.containsKey(color)) return groupColorName(l10n, color);
    return value == null ? l10n.groupAppearanceNoColor : hexColor(value);
  }

  /// The Appearance card's two rows: the emoji and the color, each opening
  /// its picker. Admins only while the group is writable; a friend ledger
  /// gets none (Cloud ignores its appearance).
  Widget _appearanceCard(BuildContext context) {
    final l10n = context.l10n;
    final emojiName = displayGroupEmoji(_currentEmoji);
    final colorValue = parseGroupColor(_currentColor);
    return GroupedSection(
      caption: l10n.groupAppearanceTitle,
      dividerIndent: 56,
      children: [
        ListTile(
          leading: _EmojiPreview(emoji: emojiName),
          title: Text(l10n.groupAppearanceEmojiLabelFull),
          subtitle: Text(emojiName ?? l10n.groupAppearanceNoEmoji),
          trailing: _editable ? GroupedRow.chevron(context) : null,
          enabled: _editable,
          onTap: _editable ? _pickEmoji : null,
        ),
        ListTile(
          leading: _ColorPreview(color: colorValue),
          title: Text(l10n.groupAppearanceColorLabelFull),
          subtitle: Text(_colorLabel(context, colorValue)),
          trailing: _editable ? GroupedRow.chevron(context) : null,
          enabled: _editable,
          onTap: _editable ? _pickColor : null,
        ),
      ],
    );
  }
}

String hexColor(Color c) => '#${(c.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// A group emoji as a small round chip, or a blank circle for none.
class _EmojiPreview extends StatelessWidget {
  const _EmojiPreview({required this.emoji});
  final String? emoji;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: CircleAvatar(
        radius: 18,
        backgroundColor: scheme.surfaceContainerHighest,
        child: emoji == null
            ? Icon(Icons.face_outlined, size: 20, color: scheme.onSurfaceVariant)
            : Text(emoji!,
                // The emoji doesn't need to grow with the whole text size.
                textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.25),
                style: const TextStyle(fontSize: 18, height: 1.2)),
      ),
    );
  }
}

/// A group color as a swatch, or a crossed circle for none.
class _ColorPreview extends StatelessWidget {
  const _ColorPreview({required this.color});
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color,
          border: color == null ? Border.all(color: scheme.outline, width: 1.5) : null,
        ),
        child: color == null ? Icon(Icons.block_outlined, size: 18, color: scheme.onSurfaceVariant) : null,
      ),
    );
  }
}
