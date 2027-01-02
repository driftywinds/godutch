import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api/spliit_client.dart';
import '../db/app_database.dart';
import '../l10n/context_l10n.dart';
import '../models/expense.dart';
import '../models/group.dart';
import '../services/balance_calculator.dart';
import '../services/error_reporting.dart';
import '../theme.dart';
import '../utils/money.dart';
import '../widgets/api_error_text.dart';
import '../widgets/bottom_inset.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/error_message.dart';
import '../widgets/group_monogram.dart';
import '../widgets/grouped_section.dart';
import '../widgets/invite_link_sheet.dart';
import '../widgets/participant_colors.dart';
import '../widgets/text_scaled.dart';

/// The error text for a member or invitation action, in Cloud's words where
/// it has any, else the saved-settings message.
String memberActionError(BuildContext context, Object error) => error is SpliitApiException
    ? apiErrorText(context, error, forbidden: context.l10n.groupListAdminOnly)
    : classifyError(error) == ErrorKind.connection
        ? context.l10n.errorConnection
        : context.l10n.groupSettingsSaveFailed;

/// Everyone in a group: each person's role or invitation status, and where
/// they stand, live from the cached expenses. Admins manage members and
/// pending invitations here; group settings opens it too.
///
/// Embedded as a tab of the group screen ([embedded]), or pushed with an app
/// bar of its own.
class MembersScreen extends StatefulWidget {
  const MembersScreen({
    super.key,
    required this.client,
    required this.db,
    required this.group,
    this.activeUserId,
    this.embedded = false,
    this.onInvite,
  });

  final SpliitClient client;
  final AppDatabase db;
  final Group group;

  /// Who "you" are in this group, or null when nobody is picked.
  final String? activeUserId;

  final bool embedded;

  /// What "Invite people" opens: the invite sheet, as the group's "More"
  /// sheet does. Null (a pushed screen) makes a new invite link and offers it
  /// directly.
  final VoidCallback? onInvite;

  @override
  State<MembersScreen> createState() => _MembersScreenState();
}

class _MembersScreenState extends State<MembersScreen> {
  /// The group as last read: the one the screen opened with, until an action
  /// here (a role, a removed member) reads it again, or the cache changes.
  late Group _group = widget.group;
  List<GroupInvitation> _invitations = const [];
  bool _loadingInvitations = false;
  bool _inviting = false;
  StreamSubscription<Group?>? _cachedSub;

  bool get _canManage => _group.canManage && !_group.isFriendLedger;

  @override
  void initState() {
    super.initState();
    // A refresh or a change made on the settings screen shows here too.
    _cachedSub = widget.db.watchCachedGroup(_group.id).listen((fresh) {
      if (!mounted || fresh == null) return;
      final couldManage = _canManage;
      setState(() => _group = fresh);
      // Becoming an admin shows the invitations and lets them be revoked.
      if (!couldManage && _canManage) unawaited(_loadInvitations());
    });
    if (_canManage) unawaited(_loadInvitations());
  }

  @override
  void didUpdateWidget(MembersScreen old) {
    super.didUpdateWidget(old);
    if (old.group.id != widget.group.id) {
      _group = widget.group;
      _invitations = const [];
      if (_canManage) unawaited(_loadInvitations());
      return;
    }
    // A parent passing a group whose role changed to admin: load the invites
    // once then, not on every rebuild.
    final couldManage = old.group.canManage && !old.group.isFriendLedger;
    if (!couldManage && _canManage) unawaited(_loadInvitations());
  }

  @override
  void dispose() {
    _cachedSub?.cancel();
    super.dispose();
  }

  Future<void> _loadInvitations() async {
    final group = _group;
    if (group.isFriendLedger) return;
    setState(() => _loadingInvitations = true);
    try {
      final invitations = await widget.client.fetchInvitations(group.id);
      if (!mounted) return;
      setState(() => _invitations = invitations);
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Reading pending invitations');
    } finally {
      if (mounted) setState(() => _loadingInvitations = false);
    }
  }

  /// Reads the group and its invitations back from Cloud: after an action
  /// here or a pull down. On failure what's cached stays on screen, the error
  /// is reported and shown like any action's error; false when it didn't get
  /// through.
  Future<bool> _reload() async {
    try {
      final fresh = await widget.client.fetchGroup(_group.id);
      await widget.db.cacheGroup(fresh);
      if (!mounted) return true;
      setState(() => _group = fresh);
      await _loadInvitations();
      return true;
    } catch (e, st) {
      final error = ErrorReporter.instance.report(e, st, operation: 'Reading the group back');
      if (mounted) {
        showErrorSnackBar(context, memberActionError(context, e), diagnostics: error.diagnostics);
      }
      return false;
    }
  }

  Future<void> _invite() async {
    if (widget.onInvite case final onInvite?) {
      onInvite();
      return;
    }
    if (_inviting) return;
    setState(() => _inviting = true);
    final CreatedInvite invite;
    try {
      invite = await widget.client.createInviteLink(_group.id);
    } catch (e, st) {
      final error = ErrorReporter.instance.report(e, st, operation: 'Creating an invite link');
      if (mounted) {
        setState(() => _inviting = false);
        showErrorSnackBar(context, memberActionError(context, e), diagnostics: error.diagnostics);
      }
      return;
    }
    if (!mounted) return;
    // The link is here: the spinner stops while the sheet shows it.
    setState(() => _inviting = false);
    await showInviteLinkSheet(context, inviteUrl: invite.inviteUrl, title: invite.label);
    if (mounted) unawaited(_loadInvitations());
  }

  Future<void> _revoke(GroupInvitation invitation) async {
    final confirmed = await showConfirmDialog(context,
        title: context.l10n.groupSettingsRevokeInvite,
        message: [context.l10n.groupSettingsRevokeInviteBody],
        action: context.l10n.groupSettingsRevokeInvite,
        destructive: true);
    if (!confirmed || !mounted) return;
    try {
      await widget.client.revokeInvitation(invitation.id);
      await _loadInvitations();
    } catch (e, st) {
      final error = ErrorReporter.instance.report(e, st, operation: 'Revoking an invitation');
      if (!mounted) return;
      showErrorSnackBar(context, memberActionError(context, e), diagnostics: error.diagnostics);
    }
  }

  /// Change [member]'s role or remove them, after the confirmations Cloud
  /// asks for. Never offered for yourself or anyone who isn't an active
  /// account-backed member.
  Future<void> _memberActions(GroupMember member) async {
    final group = _group;
    if (!_canManage ||
        !member.isActive ||
        member.accountId == widget.client.connection.account?.id) {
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
          await widget.client.updateMemberRole(groupId: group.id, memberId: member.id, role: 'ADMIN');
        case 'demote':
          await widget.client.updateMemberRole(groupId: group.id, memberId: member.id, role: 'MEMBER');
        case 'remove':
          try {
            await widget.client.removeMember(groupId: group.id, memberId: member.id);
          } on SpliitApiException catch (e) {
            if (!e.isPreconditionFailed || !mounted) rethrow;
            final settle = await showConfirmDialog(context,
                title: context.l10n.groupSettingsRemoveMember,
                message: [context.l10n.groupSettingsRemoveMemberBalances],
                action: context.l10n.groupSettingsRemoveMember,
                destructive: true);
            if (!settle) return;
            await widget.client
                .removeMember(groupId: group.id, memberId: member.id, settleBalances: true);
          }
      }
      await _reload();
    } catch (e, st) {
      final error = ErrorReporter.instance.report(e, st, operation: 'Updating group members');
      if (!mounted) return;
      showErrorSnackBar(context, memberActionError(context, e), diagnostics: error.diagnostics);
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = _body(context);
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.groupSettingsMembersHeading)),
      body: AboveBottomBar(child: body),
    );
  }

  Widget _body(BuildContext context) {
    final l10n = context.l10n;
    final group = _group;
    final ownId = widget.client.connection.account?.id;
    // Who may invite: the rule group settings used (admins of a live group;
    // Cloud refuses invitations on a friend ledger, always just the two of
    // you). Anyone else, in a read-only group included, gets no button.
    final showInvite = _canManage;
    return StreamBuilder<List<ExpenseRow>>(
      stream: widget.db.watchExpensesForGroup(group.id),
      builder: (context, snapshot) {
        final rows = snapshot.data;
        final expenses = rows?.map(widget.db.rowToExpense).toList() ?? const <Expense>[];
        final totals = groupBalanceTotals(group, expenses);
        String amount(int cents) => formatMoney(cents, group.currency,
            decimalDigits: group.decimalDigits, locale: context.appLocale);
        final colors = participantColors(group.participants, widget.activeUserId);
        final members = [
          for (final m in group.members)
            if (m.isActive) m,
        ];
        GroupMember? memberFor(Participant p) => members
            .where((m) =>
                (m.participantId != null && m.participantId == p.id) ||
                (m.accountId.isNotEmpty && m.accountId == p.accountId))
            .firstOrNull;
        bool isYou(Participant p) => p.id == widget.activeUserId;
        // The people in the group (pending invitations have their own section
        // below): you first, then by name.
        final people = [
          for (final p in group.participants)
            if (!p.pending) p,
        ]..sort((a, b) {
            if (isYou(a) != isYou(b)) return isYou(a) ? -1 : 1;
            final name = a.name.toLowerCase().compareTo(b.name.toLowerCase());
            return name != 0 ? name : a.id.compareTo(b.id);
          });
        final invites = _pendingInvites(group);
        _Balance balance(int net) => _Balance(net: net, amount: amount);

        return RefreshIndicator(
          onRefresh: _reload,
          child: GroupedScrollClip(
            child: ListView(
              padding: withBottomInset(context, const EdgeInsets.only(top: 16)),
              children: [
                if (showInvite)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                        GroupedSection.inset, 0, GroupedSection.inset, 16),
                    child: FilledButton.icon(
                      onPressed: _inviting ? null : _invite,
                      icon: _inviting
                          ? const SizedBox.square(
                              dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.person_add_outlined),
                      label: Text(l10n.groupSettingsInviteTitle),
                    ),
                  ),
                if (people.isNotEmpty)
                  GroupedSection(
                    // Headed for a screen reader; no visible caption above,
                    // the button and the tab already name the list.
                    caption: null,
                    semanticsLabel: l10n.groupSettingsMembersHeading,
                    dividerIndent: 58,
                    children: [
                      for (final p in people)
                        _participantRow(
                          context,
                          participant: p,
                          member: memberFor(p),
                          isYou: isYou(p),
                          balance: balance(totals[p.id] ?? 0),
                          color: colors[p.id] ?? monogramPalette.first,
                          canManage: _canManage &&
                              memberFor(p) != null &&
                              memberFor(p)!.accountId != ownId,
                          onManage: memberFor(p) == null
                              ? null
                              : () => _memberActions(memberFor(p)!),
                        ),
                    ],
                  ),
                if (invites.isNotEmpty || (_loadingInvitations && _canManage))
                  GroupedSection(
                    caption: l10n.groupSettingsInvitePending,
                    dividerIndent: 58,
                    children: [
                      for (final invite in invites)
                        _inviteRow(context, invite, balance: balance, totals: totals),
                      if (invites.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Every pending invitation once. The group's pending participants and the
  /// server's pending invitations are the same person when the invitation's
  /// temporary name is the participant's name: the only field the invitation
  /// list shares with a participant (it carries no participant id). An
  /// invitation with no placeholder is its own row.
  List<_PendingInvite> _pendingInvites(Group group) {
    final listed = [
      for (final i in _invitations)
        if (i.status == 'PENDING' || i.status.isEmpty) i,
    ];
    final used = <GroupInvitation>{};
    final rows = <_PendingInvite>[];
    String key(String s) => s.trim().toLowerCase();
    for (final p in group.participants) {
      if (!p.pending) continue;
      final name = key(p.name);
      final match = listed
          .where((i) =>
              !used.contains(i) && name.isNotEmpty && key(i.temporaryName ?? '') == name)
          .firstOrNull;
      if (match != null) used.add(match);
      rows.add(_PendingInvite(participant: p, invitation: match));
    }
    for (final i in listed) {
      if (!used.contains(i)) rows.add(_PendingInvite(invitation: i));
    }
    return rows;
  }

  Widget _participantRow(
    BuildContext context, {
    required Participant participant,
    required GroupMember? member,
    required bool isYou,
    required _Balance balance,
    required Color color,
    required bool canManage,
    required VoidCallback? onManage,
  }) {
    final l10n = context.l10n;
    final name = (member?.name.trim().isNotEmpty ?? false) ? member!.name : participant.name;
    final title = isYou ? l10n.expenseDetailsYou(name) : name;
    final role = member == null
        ? (participant.pending ? l10n.membersInvitePending : l10n.membersNoAccountYet)
        : (member.isAdmin ? l10n.groupSettingsRoleAdmin : l10n.groupSettingsRoleMember);
    return _MemberRow(
      monogram: Monogram(name: name, color: color, radius: 18),
      name: title,
      role: role,
      balance: balance,
      trailing: canManage ? const Icon(Icons.more_horiz) : null,
      onTap: canManage ? onManage : null,
    );
  }

  /// A pending invitation's row: the group's placeholder and the server's
  /// invitation as one person. The revoke button (when the server says it may
  /// be revoked) and the placeholder's balance, when it has one, are on it.
  Widget _inviteRow(
    BuildContext context,
    _PendingInvite invite, {
    required _Balance Function(int) balance,
    required Map<String, int> totals,
  }) {
    final l10n = context.l10n;
    final invitation = invite.invitation;
    final participant = invite.participant;
    final email = (invitation?.email ?? '').trim();
    final temporary = (invitation?.temporaryName ?? '').trim();
    final name = (participant?.name.trim().isNotEmpty ?? false)
        ? participant!.name.trim()
        : (temporary.isNotEmpty ? temporary : (email.isNotEmpty ? email : l10n.groupSettingsInvitePending));
    final status = email.isNotEmpty && email != name
        ? '${l10n.membersInvitePending} · $email'
        : l10n.membersInvitePending;
    final net = participant == null ? null : totals[participant.id];
    final canRevoke = _canManage && invitation != null && invitation.canRevoke;
    return _MemberRow(
      monogram: Monogram(name: name, color: monogramPalette[6], radius: 18),
      name: name,
      role: status,
      // A placeholder's balance, if it has one; zero shows "settled up".
      balance: net == null ? null : balance(net),
      trailing: canRevoke
          ? IconButton(
              icon: const Icon(Icons.close),
              tooltip: l10n.groupSettingsRevokeInvite,
              onPressed: () => _revoke(invitation),
            )
          : null,
    );
  }
}

/// One pending invitation as it is shown: the group's pending participant
/// and/or the server's invitation for it.
class _PendingInvite {
  const _PendingInvite({this.participant, this.invitation});
  final Participant? participant;
  final GroupInvitation? invitation;
}

/// A member row: avatar on the left; name over the role; the balance at the
/// right, vertically centred on the row; then the more-actions icon if there
/// is one. When the name and balance don't fit beside each other (a long
/// name or large text), the balance goes under the role, left-aligned with
/// the name: nothing is cut off.
class _MemberRow extends StatelessWidget {
  const _MemberRow({
    required this.monogram,
    required this.name,
    required this.role,
    required this.balance,
    this.trailing,
    this.onTap,
  });

  final Widget monogram;
  final String name;
  final String role;
  final _Balance? balance;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glyph = context.textScaled(36);
    const gap = 16.0;
    // The row is inside a card; the grouped rows pad 16 each side, the
    // monogram follows the gap, and the action icon (when there is one) sits
    // 8 before the trailing edge.
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth - 2 * gap;
      final textRoom = width - glyph - gap - (trailing == null ? 0 : 24 + 8);
      final balance = this.balance;
      final beside = balance == null ||
          _Balance.fitsBeside(context, balance, name, role, theme.textTheme, textRoom);
      final nameBlock = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: theme.textTheme.bodyLarge),
          Text(role,
              style:
                  theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ],
      );
      return InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: gap, vertical: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            monogram,
            const SizedBox(width: gap),
            Expanded(
              child: balance == null || beside
                  ? Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                      Expanded(child: nameBlock),
                      if (balance != null) ...[const SizedBox(width: 12), balance],
                    ])
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      nameBlock,
                      const SizedBox(height: 4),
                      balance,
                    ]),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          ]),
        ),
      );
    });
  }
}

/// The width of [text] on one line in [style] at the screen's text scale.
double _textWidth(BuildContext context, String text, TextStyle? style) {
  final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1)
    ..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// A member's balance in words: what they get back, what they owe.
String _balanceText(BuildContext context, int net, String Function(int) amount) {
  final l10n = context.l10n;
  return net > 0
      ? l10n.balancesGetsBack(amount(net))
      : net < 0
          ? l10n.balancesOwesAmount(amount(-net))
          : l10n.balancesSettledUp;
}

/// A member's balance in words and money: money coming back in green, owed
/// in red, settled up muted.
class _Balance extends StatelessWidget {
  const _Balance({required this.net, required this.amount});

  final int net;
  final String Function(int) amount;

  /// Whether this balance fits beside a name and role block in [room] (the
  /// width left for both). If not (a long name, large text), it goes under
  /// the role instead: the name gets a line of its own and the balance the
  /// row below, never cut off.
  static bool fitsBeside(BuildContext context, _Balance balance, String name, String role,
      TextTheme text, double room) {
    final icon = context.textScaled(15) + 4;
    final words = _balanceText(context, balance.net, balance.amount);
    final label = math.max(
        _textWidth(context, name, text.bodyLarge), _textWidth(context, role, text.bodyMedium));
    final value =
        icon + _textWidth(context, words, text.bodyMedium?.copyWith(fontWeight: FontWeight.w600));
    // A pixel to spare: the figures' widths are rounded apart.
    return label + 12 + value + 1 <= room;
  }

  @override
  Widget build(BuildContext context) {
    final text = _balanceText(context, net, amount);
    final colors = SpliitColors.of(context);
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final (icon, color) = net > 0
        ? (Icons.arrow_downward, colors.moneyPositive)
        : net < 0
            ? (Icons.arrow_upward, colors.moneyNegative)
            : (Icons.check, muted);
    final base = Theme.of(context).textTheme.bodyMedium!;
    final style = base.copyWith(color: color, fontWeight: net == 0 ? FontWeight.w500 : FontWeight.w600);
    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Icon(icon, size: context.textScaled(15), color: color),
      ),
      const SizedBox(width: 4),
      Flexible(
        child: Text(text,
            textAlign: TextAlign.end,
            style: net == 0
                ? style
                : style.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
      ),
    ]);
  }
}
