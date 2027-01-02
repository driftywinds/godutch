import 'package:flutter/widgets.dart';

import '../api/spliit_client.dart';
import '../l10n/context_l10n.dart';
import '../widgets/api_error_text.dart';
import '../widgets/error_message.dart';
import '../widgets/invite_link_sheet.dart';
import 'error_reporting.dart';

/// An invite link for [groupId]: a live shared link if one exists, otherwise
/// a new one. Each group has a small cap on pending links, and members should
/// share the same one.
Future<String> inviteLinkFor(SpliitClient client, String groupId) async {
  final invitations = await client.fetchInvitations(groupId);
  final reusable = invitations.where((i) =>
      i.canCopyLink &&
      i.isShared &&
      i.status == 'PENDING' &&
      (i.maxUses == null || i.useCount < i.maxUses!));
  if (reusable.isNotEmpty) {
    return client.invitationUrl(groupId: groupId, invitationId: reusable.first.id);
  }
  return (await client.createInviteLink(groupId)).inviteUrl;
}

/// [groupId]'s invite link through the system share sheet, [subject] the
/// group's name, as the sheet's subject for email and the like. Works offline
/// only up to the error: creating the link is an online, admin action.
Future<void> shareGroupInvite(
  BuildContext context, {
  required SpliitClient client,
  required String groupId,
  String? subject,
  required Future<void> Function(Uri link, String? subject) shareLink,
}) async {
  try {
    // The group's id is enough to make an invite; the name is only the
    // share sheet's subject, and may not be cached yet.
    final url = await inviteLinkFor(client, groupId);
    if (!context.mounted) return;
    await shareLink(Uri.parse(url), subject);
  } catch (e, st) {
    final error = ErrorReporter.instance.report(e, st, operation: 'Creating an invite link');
    if (!context.mounted) return;
    showErrorSnackBar(context,
        e is SpliitApiException ? apiErrorText(context, e) : context.l10n.groupScreenShareFailed,
        diagnostics: error.diagnostics);
  }
}

/// The same link as sharing, shown as a QR code other phones scan from the
/// Join screen.
Future<void> showGroupInviteQr(
  BuildContext context, {
  required SpliitClient client,
  required String groupId,
}) async {
  try {
    final url = await inviteLinkFor(client, groupId);
    if (!context.mounted) return;
    await showInviteLinkSheet(
      context,
      inviteUrl: url,
      title: context.l10n.groupSettingsInviteTitle,
    );
  } catch (e, st) {
    final error = ErrorReporter.instance.report(e, st, operation: 'Creating an invite link');
    if (!context.mounted) return;
    showErrorSnackBar(context,
        e is SpliitApiException ? apiErrorText(context, e) : context.l10n.groupScreenShareFailed,
        diagnostics: error.diagnostics);
  }
}
