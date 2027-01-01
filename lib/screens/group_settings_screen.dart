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
import '../widgets/group_monogram.dart';
import '../widgets/grouped_section.dart';
import '../widgets/invite_link_sheet.dart';
import '../widgets/leave_group.dart';
import '../widgets/top_bar_buttons.dart';
import 'join_group_screen.dart' show cacheJoinedGroup;

/// The cloud group settings: name, notes, currency, member roster,
/// invitations, archive/delete and leaving.
///
/// Membership is no longer edited as a free-text participant list: Cloud
/// binds every participant to an account, so people join through an
/// invite link, and admins change roles/remove members through the
/// dedicated member endpoints. Spliit Cloud also refuses a currency change
/// once expenses exist, because stored amounts are in that currency.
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
  List<GroupInvitation> _invitations = const [];
  bool _loadingInvitations = false;

  /// A group this form already created. If reading it back failed, Save
  /// must retry the read, never create a second group.
  String? _createdGroupId;

  bool get _creating => widget.creating;

  /// The group as last read: the one the screen opened with, until an
  /// action here (a role, a removed member) reads it again.
  late Group? _group = widget.group;

  /// The name, notes and currency are the admins' to change, and nobody's
  /// while the group is archived.
  bool get _editable => _creating || (_group?.canManage ?? false);

  final _createId = RequestId();
  final _inviteId = RequestId();

  /// Whether leaving now loses something typed.
  bool get _dirty {
    if (!_editable) return false;
    final group = _group;
    if (group == null) {
      return _nameController.text.trim().isNotEmpty ||
          _informationController.text.trim().isNotEmpty;
    }
    return _nameController.text.trim() != group.name.trim() ||
        _informationController.text.trim() != (group.information ?? '').trim() ||
        _selectedCurrency.code != currencyByCode(group.currencyCode).code ||
        (_selectedCurrency.code.isEmpty &&
            _customSymbolController.text.trim() != group.currency.trim());
  }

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
      if (_group?.canManage == true) {
        unawaited(_loadInvitations());
      }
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

  Future<void> _loadInvitations() async {
    final group = _group;
    if (group == null) return;
    setState(() => _loadingInvitations = true);
    try {
      final invitations = await widget.client.fetchInvitations(group.id);
      if (!mounted) return;
      setState(() => _invitations = invitations);
    } catch (e, st) {
      ErrorReporter.instance
          .report(e, st, operation: 'Reading pending invitations');
    } finally {
      if (mounted) setState(() => _loadingInvitations = false);
    }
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
              requestId: _createId.forPayload(
                  '$name\n$information\n$currencySymbol\n${_selectedCurrency.code}'),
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
      await widget.client.updateGroup(
        groupId: group.id,
        name: name,
        information: information,
        currency: currencySymbol,
        currencyCode: isCustom ? null : _selectedCurrency.code,
        participants: group.participants,
      );
      final fresh = await widget.client.fetchGroup(group.id);
      await widget.db.cacheGroup(fresh);
      if (!mounted) return;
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

  Future<void> _createInvite() async {
    final group = _group;
    if (group == null) return;
    setState(() => _saving = true);
    try {
      final invite = await widget.client
          .createInviteLink(group.id, requestId: _inviteId.forPayload(group.id));
      _inviteId.done();
      if (!mounted) return;
      await _showInvite(invite);
      unawaited(_loadInvitations());
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Creating an invite link');
      if (!mounted) return;
      showErrorSnackBar(context, _errorText(e), diagnostics: error.diagnostics);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _showInvite(CreatedInvite invite) async {
    await showInviteLinkSheet(
      context,
      inviteUrl: invite.inviteUrl,
      title: invite.label,
    );
  }

  Future<void> _revoke(GroupInvitation invitation) async {
    final confirmed = await showConfirmDialog(context,
        title: context.l10n.groupSettingsRevokeInvite,
        message: [context.l10n.groupSettingsRevokeInviteBody],
        action: context.l10n.groupSettingsRevokeInvite,
        destructive: true);
    if (!confirmed) return;
    try {
      await widget.client.revokeInvitation(invitation.id);
      await _loadInvitations();
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Revoking an invitation');
      if (!mounted) return;
      showErrorSnackBar(context, _errorText(e), diagnostics: error.diagnostics);
    }
  }

  Future<void> _memberActions(GroupMember member) async {
    final group = _group;
    if (group == null || !group.canManage || member.accountId == widget.client.connection.account?.id) {
      return;
    }
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(member.isAdmin ? Icons.person_outline : Icons.shield_outlined),
              title: Text(member.isAdmin
                  ? context.l10n.groupSettingsMakeMember
                  : context.l10n.groupSettingsMakeAdmin),
              onTap: () => Navigator.of(context).pop(member.isAdmin ? 'demote' : 'promote'),
            ),
            ListTile(
              leading: const Icon(Icons.person_remove_outlined),
              iconColor: Theme.of(context).colorScheme.error,
              textColor: Theme.of(context).colorScheme.error,
              title: Text(context.l10n.groupSettingsRemoveMember),
              onTap: () => Navigator.of(context).pop('remove'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'remove') {
      final confirmed = await showConfirmDialog(context,
          title: context.l10n.groupSettingsRemoveMemberTitle(member.name),
          message: [context.l10n.groupSettingsRemoveMemberBody],
          action: context.l10n.groupSettingsRemoveMember,
          destructive: true);
      if (!confirmed || !mounted) return;
    }
    try {
      switch (action) {
        case 'promote':
          await widget.client.updateMemberRole(
              groupId: group.id, memberId: member.id, role: 'ADMIN');
        case 'demote':
          await widget.client.updateMemberRole(
              groupId: group.id, memberId: member.id, role: 'MEMBER');
        case 'remove':
          try {
            await widget.client.removeMember(
                groupId: group.id, memberId: member.id);
          } on SpliitApiException catch (e) {
            if (!e.isPreconditionFailed || !mounted) rethrow;
            final settle = await showConfirmDialog(context,
                title: context.l10n.groupSettingsRemoveMember,
                message: [context.l10n.groupSettingsRemoveMemberBalances],
                action: context.l10n.groupSettingsRemoveMember,
                destructive: true);
            if (!settle) return;
            await widget.client.removeMember(
                groupId: group.id,
                memberId: member.id,
                settleBalances: true);
          }
      }
      final fresh = await widget.client.fetchGroup(group.id);
      await widget.db.cacheGroup(fresh);
      if (!mounted) return;
      setState(() => _group = fresh);
      await _loadInvitations();
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Updating group members');
      if (!mounted) return;
      showErrorSnackBar(context, _errorText(e), diagnostics: error.diagnostics);
    }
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

  Future<void> _delete() async {
    final group = _group;
    if (group == null) return;
    final unsent = await widget.db.unsentExpenseCount(groupId: group.id);
    if (!mounted) return;
    final confirmed = await showConfirmDialog(context,
        title: context.l10n.groupSettingsDelete,
        message: [
          context.l10n.groupSettingsDeleteBody(group.name),
          if (unsent > 0) context.l10n.unsentExpensesLost(unsent),
        ],
        action: context.l10n.groupSettingsDelete,
        destructive: true);
    if (!confirmed) return;
    try {
      await widget.client.deleteGroup(group.id);
      await widget.db.leaveGroup(group.id);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Deleting the group');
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
    final ownId = widget.client.connection.account?.id;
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
                GroupedSection(children: [
                  _cell(TextField(
                    controller: _nameController,
                    readOnly: !_editable,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                        labelText: context.l10n.groupSettingsNameLabel),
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
                    caption: context.l10n.groupSettingsMembersHeading,
                    captionTrailing: _editable
                        ? IconButton(
                            icon: const Icon(Icons.person_add_outlined),
                            tooltip: context.l10n.groupSettingsInviteTitle,
                            onPressed: _saving ? null : _createInvite,
                          )
                        : null,
                    dividerIndent: 68,
                    children: [
                      if (group != null)
                        for (final member in group.members)
                          ListTile(
                            leading: Monogram(
                              name: member.name,
                              color: monogramPalette[
                                  groupColorIndex(member.accountId)],
                              radius: 18,
                            ),
                            title: Text(member.name),
                            subtitle: Text(member.isAdmin
                                ? context.l10n.groupSettingsRoleAdmin
                                : context.l10n.groupSettingsRoleMember),
                            trailing: _editable && member.accountId != ownId
                                ? const Icon(Icons.more_horiz)
                                : null,
                            onTap: _editable && member.accountId != ownId
                                ? () => _memberActions(member)
                                : null,
                          ),
                      if (_loadingInvitations)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      for (final invitation in _invitations)
                        ListTile(
                          leading: const Icon(Icons.mail_outline),
                          title: Text(invitation.temporaryName ??
                              invitation.email),
                          subtitle: Text(context.l10n.groupSettingsInvitePending),
                          trailing: invitation.canRevoke
                              ? IconButton(
                                  icon: const Icon(Icons.close),
                                  tooltip: context.l10n.groupSettingsRevokeInvite,
                                  onPressed: () => _revoke(invitation),
                                )
                              : null,
                        ),
                    ],
                  ),
                  GroupedSection(
                    dividerIndent: 56,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.logout),
                        title: Text(context.l10n.groupListLeaveAction),
                        subtitle: Text(context.l10n.groupSettingsLeaveBody),
                        onTap: _leave,
                      ),
                      if (isAdmin) ...[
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
                        ListTile(
                          leading: Icon(Icons.delete_outline,
                              color: Theme.of(context).colorScheme.error),
                          title: Text(context.l10n.groupSettingsDelete,
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.error)),
                          onTap: _delete,
                        ),
                      ],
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
}

