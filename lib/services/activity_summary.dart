import '../l10n/app_localizations.dart';
import '../models/activity.dart';

/// One "field: before → after" line under an edited activity.
class ActivityChange {
  /// The field's label, as the web app names it ("Amount", "Paid by").
  final String field;

  /// The text before and after, or null when unset (shown as "Not set").
  final String? before;
  final String? after;

  const ActivityChange({required this.field, this.before, this.after});
}

/// What an activity row says: one sentence in the active voice (who did what)
/// and, for an edit whose payload carries them, the changes it made.
class ActivitySummary {
  final String sentence;

  /// The first few changes, at most [maxChanges].
  final List<ActivityChange> changes;

  /// How many more changes there were than [changes] shows.
  final int moreChanges;

  /// Whether it reads as a payment (a settlement) rather than an expense.
  final bool isPayment;

  const ActivitySummary(
    this.sentence, {
    this.changes = const [],
    this.moreChanges = 0,
    this.isPayment = false,
  });
}

/// How many change lines a row shows before summarising the rest.
const int maxActivityChanges = 3;

String? _string(Object? value) {
  if (value is String) return value;
  return null;
}

String? _trimmed(Object? value) {
  final s = _string(value)?.trim();
  return s == null || s.isEmpty ? null : s;
}

/// The server's payload for this activity, if it is a map (an unexpected
/// shape is treated as none at all).
Map? _payload(Activity a) => a.payload is Map ? a.payload as Map : null;

/// Whether [a] is about a payment between people: an expense in Cloud's
/// `settlement` category. When the expense still exists that's the server's
/// category for it; a deleted one may say so in its payload's category.
bool isPaymentActivity(Activity a) {
  if (a.isPaymentRecord) return true;
  final category = a.expenseCategoryId ?? _trimmed(_payload(a)?['categoryId']);
  return category == 'settlement';
}

Map? _payloadKind(Map? payload, String kind) =>
    payload != null && payload['kind'] == kind ? payload : null;

/// The list of before/after changes a payload holds, or none when it doesn't
/// hold a proper list of them.
List<ActivityChange> _changes(
  Map? payload,
  String Function(String field) label, {
  String payloadKind = 'expense',
}) {
  final data = _payloadKind(payload, payloadKind) ?? payload;
  if (data == null) return const [];
  final raw = data['changes'];
  if (raw is! List) return const [];
  final changes = <ActivityChange>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    final field = _trimmed(entry['field']);
    if (field == null) continue;
    changes.add(ActivityChange(
      field: label(field),
      before: _trimmed(entry['before']),
      after: _trimmed(entry['after']),
    ));
  }
  return changes;
}

String _expenseField(AppLocalizations l10n, String field) => switch (field) {
      'title' => l10n.activityFieldTitle,
      'amount' => l10n.activityFieldAmount,
      'date' => l10n.activityFieldDate,
      'category' => l10n.activityFieldCategory,
      'notes' => l10n.activityFieldNotes,
      'payers' => l10n.activityFieldPayers,
      'split' => l10n.activityFieldSplit,
      'items' => l10n.activityFieldItems,
      'documents' => l10n.activityFieldDocuments,
      'recurrence' => l10n.activityFieldRecurrence,
      'settlement' => l10n.activityFieldSettlement,
      'reimbursement' => l10n.activityFieldSettlement,
      'conversionSource' => l10n.activityFieldConversionSource,
      'conversionRate' => l10n.activityFieldConversionRate,
      _ => field,
    };

String _groupField(AppLocalizations l10n, String field) => switch (field) {
      'name' => l10n.activityFieldName,
      'information' => l10n.activityFieldInformation,
      'currency' => l10n.activityFieldCurrency,
      'currencyCode' => l10n.activityFieldCurrencyCode,
      'defaultEntryCurrencyCode' => l10n.activityFieldDefaultEntryCurrencyCode,
      'defaultSettlementView' => l10n.activityFieldDefaultSettlementView,
      'emoji' => l10n.activityFieldEmoji,
      'color' => l10n.activityFieldColor,
      'linkedParticipant' => l10n.activityFieldLinkedParticipant,
      'subgroupsEnabled' => l10n.activityFieldSubgroups,
      'subgroups' => l10n.activityFieldSubgroups,
      'splitPresets' => l10n.activityFieldSplitPresets,
      'publicViewLink' => l10n.activityFieldPublicViewLink,
      _ => field,
    };

String _invitationField(AppLocalizations l10n, String field) => switch (field) {
      'deliveryType' => l10n.activityFieldDeliveryType,
      'destination' => l10n.activityFieldDestination,
      'displayName' => l10n.activityFieldDisplayName,
      'role' => l10n.activityFieldRole,
      'credential' => l10n.activityFieldCredential,
      'label' => l10n.activityFieldLabel,
      'maxUses' => l10n.activityFieldMaxUses,
      'expiry' => l10n.activityFieldExpiry,
      _ => field,
    };

String _role(AppLocalizations l10n, Object? role) => switch (role) {
      'ADMIN' => l10n.activityRoleAdmin,
      'MEMBER' => l10n.activityRoleMember,
      _ => '',
    };

/// "[participant] removed [target] from the group" when only the old summary
/// has the whole sentence as "Participant X was removed"; newer rows store
/// just the name (the web app's `participantSummaryToName`).
String _participantNameFromSummary(String summary) {
  const prefix = 'Participant ';
  const suffix = ' was removed';
  if (summary.startsWith(prefix) && summary.endsWith(suffix)) {
    final name = summary.substring(prefix.length, summary.length - suffix.length).trim();
    if (name.isNotEmpty) return name;
  }
  return summary;
}

/// What [a] says, given the actor's name and (for someone removed or invited)
/// the target's.
///
/// [actorName] is the server's captured actor name, or null; an anonymous
/// placeholder is never shown. [participantName] resolves an id to a name
/// ("Someone" when unknown). [fallbackActor] is "Someone".
ActivitySummary describeActivity(
  Activity a,
  AppLocalizations l10n,
  String Function(String? id) participantName, {
  String fallbackActor = 'Someone',
}) {
  final payload = _payload(a);
  Map? ofKind(String kind) => _payloadKind(payload, kind);
  // The actor: the server's captured name, the comment author's name, or
  // "Someone".
  var actor = _trimmed(a.actorName);
  if (actor == null && ofKind('expense_comment') != null) {
    actor = _trimmed(payload?['authorName']);
  }
  actor ??= _trimmed(a.participantId) == null ? null : _trimmed(participantName(a.participantId));
  final name = actor ?? fallbackActor;
  // The activity's own subject, as a title: the payload's title, the
  // comment's expense title, or an expense payload's summary. Only a row
  // with no payload (an older server) has the free-text `data` to fall back
  // on; when the payload is there but doesn't say, never show its JSON as
  // if it were a title.
  final payloadTitle = _trimmed(payload?['title']) ??
      _trimmed(payload?['expenseTitle']) ??
      (payload?['kind'] == 'expense' ? _trimmed(payload?['summary']) : null);
  final dataTitle = payloadTitle ??
      (payload == null ? _trimmed(a.data) : null) ??
      l10n.notificationAnExpense;
  final payment = isPaymentActivity(a);

  ActivitySummary summary(String sentence, {List<ActivityChange> changes = const [], bool? payment}) {
    final shown = changes.length > maxActivityChanges ? changes.sublist(0, maxActivityChanges) : changes;
    return ActivitySummary(sentence,
        changes: shown, moreChanges: changes.length - shown.length, isPayment: payment ?? isPaymentActivity(a));
  }

  switch (a.activityType) {
    case ActivityType.createExpense:
      return summary(payment
          ? l10n.activityPaymentCreated(name, dataTitle)
          : l10n.activityExpenseCreated(dataTitle, name));
    case ActivityType.recurringExpense:
      return summary(payment
          ? l10n.activityPaymentCreated(name, dataTitle)
          : l10n.activityRecurringCreated(name, dataTitle));
    case ActivityType.updateExpense:
      return summary(payment
          ? l10n.activityPaymentUpdated(name, dataTitle)
          : l10n.activityExpenseUpdated(dataTitle, name), changes: _changes(payload, (f) => _expenseField(l10n, f)));
    case ActivityType.deleteExpense:
      return summary(payment
          ? l10n.activityPaymentDeleted(name, dataTitle)
          : l10n.activityExpenseDeleted(dataTitle, name));
    case ActivityType.recurringStopped:
      return summary(l10n.activityRecurringStopped(name, dataTitle));
    case ActivityType.comment:
      final comment = ofKind('expense_comment');
      final title = _trimmed(comment?['expenseTitle']) ?? dataTitle;
      final excerpt = _trimmed(comment?['excerpt']);
      return summary(excerpt == null
          ? l10n.activityCommentedNoText(name, title)
          : l10n.activityCommented(name, title, excerpt));
    case ActivityType.payment:
      return summary(l10n.activityPaymentCreated(name, dataTitle));
    case ActivityType.updateGroup:
      return summary(l10n.activityGroupUpdated(name), changes: _changes(payload, (f) => _groupField(l10n, f), payloadKind: 'group'));
    case ActivityType.archiveGroup:
      return summary(l10n.activityGroupArchived(name));
    case ActivityType.unarchiveGroup:
      return summary(l10n.activityGroupUnarchived(name));
    case ActivityType.inviteMember:
      final data = ofKind('invitation') ?? payload;
      final target = _trimmed(data?['displayLabel']);
      return switch (a.wireType) {
        'INVITATION_REVOKED' => summary(target == null
            ? l10n.activityInvitationRevokedSomeone(name)
            : l10n.activityInvitationRevoked(name, target)),
        _ => summary(target == null ? l10n.activityInvitedSomeone(name) : l10n.activityInvited(name, target)),
      };
    case ActivityType.invitationChanged:
      final target = _trimmed(ofKind('invitation')?['displayLabel']);
      final changes =
          _changes(payload, (f) => _invitationField(l10n, f), payloadKind: 'invitation');
      return switch (a.wireType) {
        'INVITATION_ACCEPTED' => summary(l10n.activityInvitationAccepted(target ?? l10n.activityInvitationSomeone)),
        'INVITATION_DECLINED' => summary(l10n.activityInvitationDeclined(target ?? l10n.activityInvitationSomeone)),
        _ => summary(
            target == null
                ? l10n.activityInvitationUpdatedSomeone(name)
                : l10n.activityInvitationUpdated(name, target),
            changes: changes),
      };
    case ActivityType.imported:
      final count = ofKind('import_summary')?['count'];
      final n = count is num ? count.round() : null;
      return summary(n == 1 ? l10n.activityImportedOne(name) : l10n.activityImportedMany(name, n ?? 0));
    case ActivityType.categoriesUpdated:
      final count = ofKind('expense_categories_bulk_updated')?['count'];
      final n = count is num ? count.round() : null;
      return summary(n == null || n <= 0
          ? l10n.activityCategoriesUpdatedPlain(name)
          : l10n.activityCategoriesUpdated(name, n));
    case ActivityType.memberLeft:
      return summary(l10n.activityMemberLeft(name));
    case ActivityType.memberRemoved:
    case ActivityType.participantRemoved:
      final data = ofKind('member') ?? payload;
      // A participant's name is in the payload's `summary` (possibly in
      // the old whole-sentence form); older rows only have the free-text
      // `data`.
      final rawTarget = a.activityType == ActivityType.participantRemoved
          ? (_trimmed(payload?['summary']) ?? _trimmed(a.data))
          : (_trimmed(data?['targetDisplayName']) ?? _trimmed(data?['displayName']));
      final target = rawTarget == null ? null : _participantNameFromSummary(rawTarget);
      return summary(target == null || target.isEmpty
          ? l10n.activityMemberRemovedSomeone(name)
          : l10n.activityMemberRemoved(name, target));
    case ActivityType.memberRoleChanged:
      final data = ofKind('member') ?? payload;
      final target = _trimmed(data?['targetDisplayName']) ?? _trimmed(data?['displayName']);
      final previous = _role(l10n, data?['previousRole']);
      final next = _role(l10n, data?['nextRole']);
      if (target == null) return summary(l10n.activityGroupUpdated(name));
      if (previous.isEmpty || next.isEmpty) {
        return summary(next.isEmpty
            ? l10n.activityGroupUpdated(name)
            : l10n.activityMemberRoleChangedTo(name, target, next));
      }
      return summary(l10n.activityMemberRoleChanged(name, target, previous, next));
    case ActivityType.participantAdded:
      final target = _trimmed(payload?['summary']);
      return summary(target == null
          ? l10n.activityParticipantAddedSomeone(name)
          : l10n.activityParticipantAdded(name, target));
    case ActivityType.other:
      return summary(l10n.activitySomethingChanged, payment: false);
  }
}

/// The "and N more" line after [summary]'s changes, or null when every change
/// is shown.
String? moreChangesText(ActivitySummary summary, AppLocalizations l10n) =>
    summary.moreChanges > 0 ? l10n.activityAndMoreChanges(summary.moreChanges) : null;
