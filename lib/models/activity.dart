/// One entry in a group's server-side audit log -- what changed, when,
/// and (if it's still known) who did it. Mirrors Spliit's `Activity`
/// Prisma model and the `groups.activities.list` tRPC response (see
/// SpliitClient.fetchActivities) -- issue #26.
///
/// [wireType] keeps the server's own name: several kinds fold together here
/// (a comment added or deleted, an invitation accepted from one created).
enum ActivityType {
  updateGroup,
  createExpense,
  updateExpense,
  deleteExpense,
  inviteMember,
  comment,
  archiveGroup,
  unarchiveGroup,
  payment,

  /// A recurring expense's next instance -- a new expense, but made by its
  /// series rather than by a person.
  recurringExpense,

  /// A recurring series was stopped.
  recurringStopped,

  /// A batch of expenses was imported in one go.
  imported,

  /// Many expenses had their categories changed at once.
  categoriesUpdated,

  /// Someone was added to the group, left it, was removed from it or had
  /// their role changed.
  memberLeft,
  memberRemoved,
  memberRoleChanged,
  participantAdded,
  participantRemoved,

  /// An invitation was updated, accepted or declined (one created is
  /// [inviteMember]).
  invitationChanged,

  /// A type this app doesn't know yet: shown with a neutral sentence.
  other;

  /// The server's wire values. Older Spliit used `UPDATE_GROUP`,
  /// `CREATE_EXPENSE`, …; Spliit Cloud uses `GROUP_UPDATED`,
  /// `EXPENSE_CREATED`, …. Accept both so a cached/older response and the
  /// fork's own names render through the same screen.
  static ActivityType fromWire(String value) {
    switch (value) {
      case 'UPDATE_GROUP':
      case 'GROUP_UPDATED':
        return ActivityType.updateGroup;
      case 'CREATE_EXPENSE':
      case 'EXPENSE_CREATED':
        return ActivityType.createExpense;
      // A recurring expense's next instance: a new expense, made by its
      // series rather than by a person, which reads as one in the log too.
      case 'RECURRING_EXPENSE_CREATED':
        return ActivityType.recurringExpense;
      case 'RECURRING_EXPENSE_STOPPED':
        return ActivityType.recurringStopped;
      case 'UPDATE_EXPENSE':
      case 'EXPENSE_UPDATED':
        return ActivityType.updateExpense;
      case 'DELETE_EXPENSE':
      case 'EXPENSE_DELETED':
        return ActivityType.deleteExpense;
      case 'GROUP_ARCHIVED':
        return ActivityType.archiveGroup;
      case 'GROUP_UNARCHIVED':
        return ActivityType.unarchiveGroup;
      case 'INVITATION_CREATED':
        return ActivityType.inviteMember;
      case 'INVITATION_UPDATED':
      case 'INVITATION_ACCEPTED':
      case 'INVITATION_DECLINED':
        return ActivityType.invitationChanged;
      case 'INVITATION_REVOKED':
        return ActivityType.inviteMember;
      case 'EXPENSE_COMMENT_CREATED':
      case 'EXPENSE_COMMENTED':
      case 'EXPENSE_COMMENT_DELETED':
        return ActivityType.comment;
      case 'EXPENSE_PAID':
        return ActivityType.payment;
      case 'EXPENSES_IMPORTED':
        return ActivityType.imported;
      case 'EXPENSE_CATEGORIES_BULK_UPDATED':
        return ActivityType.categoriesUpdated;
      case 'MEMBER_LEFT':
        return ActivityType.memberLeft;
      case 'MEMBER_REMOVED':
        return ActivityType.memberRemoved;
      case 'MEMBER_ROLE_CHANGED':
        return ActivityType.memberRoleChanged;
      case 'PARTICIPANT_ADDED':
        return ActivityType.participantAdded;
      case 'PARTICIPANT_REMOVED':
        return ActivityType.participantRemoved;
      default:
        // The server may grow new activity types before this app's next
        // release -- fall back to something displayable rather than
        // throwing and losing the whole list over one unrecognized entry.
        // Not "changed the group settings": that would say something
        // happened that didn't.
        return ActivityType.other;
    }
  }

  static ActivityType fromCloud(String value) => fromWire(value);
}

class Activity {
  final String id;
  final DateTime time;
  final ActivityType activityType;

  /// The server's own name for [activityType] (`EXPENSE_CREATED`, …), which
  /// [ActivityType] folds together: it tells an invitation accepted from one
  /// made, or a comment added from one deleted. Empty when a response didn't
  /// say.
  final String wireType;

  final String? participantId;

  /// The actor's display name, captured by the server so it still reads
  /// after an account is deleted (cloud returns `actorName`).
  final String? actorName;
  final String? expenseId;

  /// The expense's title at the time of this activity -- the server
  /// stores it as a free-text snapshot (`Activity.data`), not a live
  /// reference, so it still reads correctly for a since-deleted expense.
  final String? data;

  /// What the server stored about the change, whole: its `kind` says which
  /// fields there are (`expense`, `expense_comment`, `group`, `member`,
  /// `invitation`, `import_summary`, …). Null from an older server.
  final Map<String, dynamic>? payload;

  /// The expense's category now (`settlement` for a payment back), if it
  /// still exists.
  final String? expenseCategoryId;

  /// Whether [expenseId] still points at an expense that exists --
  /// false for a deleted expense (or any create/update whose expense
  /// was later deleted). Only ever true when [expenseId] is set.
  /// Mirrors the web app's `activity.expense !== undefined` check,
  /// which gates whether the activity list item is tappable.
  final bool expenseExists;

  /// The old `EXPENSE_PAID` entry, which says so in its type alone: a
  /// payment to someone, not an expense.
  bool get isPaymentRecord => activityType == ActivityType.payment;

  const Activity({
    required this.id,
    required this.time,
    required this.activityType,
    this.wireType = '',
    this.participantId,
    this.actorName,
    this.expenseId,
    this.data,
    this.payload,
    this.expenseCategoryId,
    required this.expenseExists,
  });
}
