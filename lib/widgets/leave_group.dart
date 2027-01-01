import 'package:flutter/material.dart';

import '../api/spliit_client.dart';
import '../db/app_database.dart';
import '../l10n/context_l10n.dart';
import '../services/error_reporting.dart';
import '../services/receipt_cache.dart';
import '../services/receipt_downloader.dart';
import 'confirm_dialog.dart';

/// Asks, then leaves [groupId] on the server and removes it from this
/// phone: the same from the group list and the group's settings. True when
/// it was left; throws what the server refused it with.
///
/// [removed] is a group the account isn't in any more, kept here for its
/// unsent expenses: only this phone's copy is left to remove.
Future<bool> leaveGroupWithConfirmation(
  BuildContext context, {
  required SpliitClient client,
  required AppDatabase db,
  required String groupId,
  required String name,
  bool removed = false,
}) async {
  LeavePreview? preview;
  if (!removed) {
    try {
      preview = await client
          .leavePreview(groupId)
          .timeout(const Duration(seconds: 6));
    } catch (e, st) {
      // Only what the dialog says depends on it; leaving will say.
      ErrorReporter.instance.report(e, st, operation: 'Reading what leaving means');
    }
  }
  final unsent = await db.unsentExpenseCount(groupId: groupId);
  if (!context.mounted) return false;
  final l10n = context.l10n;

  // The server refuses it: someone has to be able to manage the group.
  if (preview != null &&
      preview.isLastAdmin &&
      !preview.isLastActiveMember &&
      preview.promotableMembers.isNotEmpty) {
    await showConfirmDialog(context,
        title: l10n.groupLeaveLastAdminTitle,
        message: [l10n.groupLeaveLastAdminBody],
        cancel: MaterialLocalizations.of(context).okButtonLabel);
    return false;
  }

  final confirmed = await showConfirmDialog(context,
      title: l10n.groupListLeaveTitle,
      message: [
        l10n.groupListLeaveCloudBody(name),
        if (preview?.hasUnsettledBalance ?? false) l10n.groupLeaveUnsettled,
        if (unsent > 0) l10n.unsentExpensesLost(unsent),
      ],
      action: l10n.groupListLeaveConfirm,
      destructive: true);
  if (!confirmed) return false;
  if (!removed) {
    try {
      await client.leaveGroup(groupId,
          force: preview?.hasUnsettledBalance ?? false);
    } on SpliitApiException catch (e) {
      if (e.isPreconditionFailed && preview == null && context.mounted) {
        final force = await showConfirmDialog(context,
            title: l10n.groupListLeaveTitle,
            message: [l10n.groupLeaveUnsettled],
            action: l10n.groupListLeaveConfirm,
            destructive: true);
        if (!force) return false;
        await client.leaveGroup(groupId, force: true);
      } else if (!e.isNotFound) {
        rethrow;
      }
    }
  }
  ReceiptDownloader.of(db).removed(groupId);
  await db.leaveGroup(groupId);
  ReceiptCache.of(db).sweep().ignore();
  return true;
}
