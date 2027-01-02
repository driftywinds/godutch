import '../../api/spliit_client.dart';
import '../../db/app_database.dart';
import '../../l10n/app_localizations.dart';
import '../../models/activity.dart';
import '../../models/group_organization.dart';
import '../activity_summary.dart' show isPaymentActivity;
import '../error_reporting.dart';
import '../settings_service.dart';
import 'notification_message.dart';
import 'notification_prefs.dart';

/// Reads each group's activity log for what happened since the last look,
/// and posts a notification for it.
///
/// Spliit Cloud has no push to subscribe to, so the audit log is the only
/// feed of "something happened": this is what a phone can know while the app
/// is closed, on the background poll's schedule.
class ActivityPoller {
  ActivityPoller({
    required this.db,
    required this.client,
    required this.sink,
    required this.settings,
    required this.l10n,
    DateTime Function()? now,
    this.maxGroups = 10,
    this.maxPerGroup = 5,
  }) : _now = now ?? DateTime.now;

  final AppDatabase db;
  final SpliitClient client;
  final NotificationSink sink;
  final SettingsService settings;
  final AppLocalizations l10n;
  final DateTime Function() _now;

  /// How many groups one run asks: a phone in thirty groups shouldn't make
  /// thirty requests every 15 minutes. Half are the most recently opened;
  /// the rest take turns, so every group is asked within a few runs.
  final int maxGroups;

  /// The most notifications one group gets in one poll. A busy day reads as
  /// the newest few, not a wall of banners.
  final int maxPerGroup;

  /// How old an event may be and still notify. Older ones only move the
  /// mark, so coming back from a holiday doesn't empty the shade.
  static const window = Duration(hours: 24);

  /// One page is enough for a group's activity between two polls.
  static const pageSize = 20;

  /// Posts what's new and returns how many notifications went out.
  Future<int> poll() async => (await run()).shown;

  /// Reads the groups' logs and posts what's new. [all] asks every group
  /// rather than [maxGroups] of them: what "Check now" does.
  Future<PollResult> run({bool all = false}) async {
    final prefs = await NotificationPrefs.load(settings);
    if (!prefs.enabled) return const PollResult();
    // Read while nothing can be shown, and the news would be marked as told
    // and never seen.
    final allowed = await sink.allowedCategories();
    if (allowed == null) return const PollResult(problem: PollProblem.blocked);
    final open = (await db.allJoinedGroups())
        .where((row) => row.organization != GroupOrganization.archived)
        .toList();
    final wanted = open.where((row) => prefs.allowsGroup(row.id)).toList();
    final muted = open.length - wanted.length;
    var shown = 0;
    var polled = 0;
    PollProblem? problem;
    for (final row in all ? wanted : await _thisRun(wanted)) {
      try {
        final result = await _pollGroup(row, prefs, allowed);
        shown += result.shown;
        if (!result.complete) problem ??= PollProblem.notShown;
        polled++;
      } catch (e, st) {
        // The session is gone: every other group would fail the same way.
        if (e is SpliitApiException && e.isUnauthorized) {
          problem = PollProblem.signedOut;
          break;
        }
        final error = ErrorReporter.instance
            .report(e, st, operation: 'Polling group ${row.id}');
        // No connection: nor will the others get through, each after its
        // own timeout.
        if (error.kind == ErrorKind.connection && e is! SpliitApiException) {
          problem = PollProblem.offline;
          break;
        }
        problem ??= PollProblem.server;
      }
    }
    return PollResult(
        groups: polled, shown: shown, muted: muted, problem: problem);
  }

  /// The groups this run asks: see [maxGroups].
  Future<List<GroupRow>> _thisRun(List<GroupRow> wanted) async {
    if (wanted.length <= maxGroups) return wanted;
    final recent = (maxGroups / 2).ceil();
    final rest = wanted.skip(recent).toList();
    final turns = maxGroups - recent;
    // By id, so a group opened meanwhile doesn't shift everyone's turn.
    rest.sort((a, b) => a.id.compareTo(b.id));
    final start = await settings.notificationPollCursor() % rest.length;
    await settings.setNotificationPollCursor((start + turns) % rest.length);
    return [
      ...wanted.take(recent),
      for (var i = 0; i < turns && i < rest.length; i++)
        rest[(start + i) % rest.length],
    ];
  }

  /// One group's log, since where the last poll got to.
  /// [complete] is false when the phone wouldn't show some of it, which then
  /// waits for the next poll.
  Future<({int shown, bool complete})> _pollGroup(GroupRow row,
      NotificationPrefs prefs, Set<NotificationCategory> allowed) async {
    const nothing = (shown: 0, complete: true);
    final page = await client.fetchActivities(groupId: row.id, limit: pageSize);
    final markId = row.notificationsCheckedActivityId;
    final markAt = row.notificationsCheckedAt;
    if (markId == null && markAt == null) {
      // Never looked at this group: start from its newest entry rather than
      // ring for everything in the last day, which is what turning
      // notifications on would otherwise do with every group at once.
      // An empty log starts from before its first entry, or that one, the
      // group's first expense, would be taken for the starting point.
      final newest = page.activities.firstOrNull;
      await db.setNotificationsChecked(row.id,
          activityId: newest?.id,
          at: newest?.time ?? DateTime.fromMillisecondsSinceEpoch(0));
      return nothing;
    }
    // Newest first, the log's own order: stop at the entry the last poll saw.
    final fresh = <Activity>[];
    for (final activity in page.activities) {
      if (activity.id == markId) break;
      if (markAt != null && !activity.time.isAfter(markAt)) break;
      fresh.add(activity);
    }
    if (fresh.isEmpty) return nothing;

    final cutoff = _now().subtract(window);
    final worth = <(Activity, NotificationCategory)>[];
    for (final activity in fresh.reversed) {
      // Oldest first, as the shade reads.
      final category = _categoryOf(activity);
      if (category == null ||
          !prefs.allows(category) ||
          !allowed.contains(category)) {
        continue;
      }
      if (_isMine(row, activity)) continue;
      if (!activity.time.isAfter(cutoff)) continue;
      worth.add((activity, category));
    }
    final newest =
        worth.length > maxPerGroup ? worth.sublist(worth.length - maxPerGroup) : worth;
    Activity? lastShown;
    var shown = 0;
    for (final (activity, category) in newest) {
      // Only the first rings; the rest join it in the shade.
      final posted = await sink
          .show(_messageFor(row, activity, category, silent: shown > 0));
      if (!posted) break;
      shown++;
      lastShown = activity;
    }
    final complete = shown == newest.length;
    if (shown > 1) {
      await sink.show(NotificationMessage(
        id: 'summary ${row.id}'.hashCode & 0x7fffffff,
        category: newest.first.$2,
        title: row.name,
        body: l10n.notificationSummary(shown),
        groupId: row.id,
        silent: true,
        isSummary: true,
      ));
    }
    // Even the ones too old to show: the next poll shouldn't see them
    // again. But one the phone refused is still to be told.
    final upTo = complete ? fresh.first : lastShown;
    if (upTo != null) {
      await db.setNotificationsChecked(row.id,
          activityId: upTo.id, at: upTo.time);
    }
    return (shown: shown, complete: complete);
  }

  /// Whether the user did this themselves, here or on another device: not
  /// news to them. A recurring expense is, whoever set it up.
  bool _isMine(GroupRow row, Activity activity) {
    final actor = activity.participantId;
    if (actor == null || activity.wireType.contains('RECURRING')) return false;
    return actor == client.connection.account?.id ||
        actor == row.activeParticipantId;
  }

  /// Which channel an entry belongs in, or null for one not worth a
  /// notification (a renamed group, an invitation sent).
  ///
  /// The mapping follows what Cloud notifies of (its
  /// `notificationCategoryForActivityType`): expense changes, recurring
  /// instances, imports and bulk category updates are Expenses; comments are
  /// Comments; a payment between people (a settlement) is Payments; an
  /// accepted invitation is Members. Group settings, archival, members leaving
  /// or changing role, invitations made or revoked, and any type this app
  /// doesn't know are null.
  static NotificationCategory? _categoryOf(Activity activity) {
    // A payment between people goes under Payments, whichever type says it:
    // a created one is an ordinary EXPENSE_CREATED with the settlement
    // category, and an edited or deleted one keeps that category.
    if (isPaymentActivity(activity) && _isExpenseRecord(activity)) {
      return NotificationCategory.settlements;
    }
    final wire = activity.wireType;
    if (wire.isEmpty) return _categoryOfKind(activity.activityType);
    switch (wire) {
      case 'EXPENSE_COMMENT_CREATED':
      case 'EXPENSE_COMMENTED':
        return NotificationCategory.comments;
      // A deleted comment isn't news.
      case 'EXPENSE_COMMENT_DELETED':
        return null;
      case 'INVITATION_ACCEPTED':
        return NotificationCategory.members;
      case 'EXPENSE_PAID':
        return NotificationCategory.settlements;
      case 'EXPENSE_CREATED':
      case 'RECURRING_EXPENSE_CREATED':
      case 'EXPENSE_UPDATED':
      case 'EXPENSE_DELETED':
      case 'RECURRING_EXPENSE_STOPPED':
      case 'EXPENSES_IMPORTED':
      case 'EXPENSE_CATEGORIES_BULK_UPDATED':
        return NotificationCategory.expenses;
      default:
        // Group settings, archival, invitations made or revoked, members
        // leaving or changing role, anything unknown: not news.
        return null;
    }
  }

  /// Whether the entry is about an expense (so a settlement category makes it
  /// a payment to notify about).
  static bool _isExpenseRecord(Activity activity) {
    final kind = activity.activityType;
    if (kind == ActivityType.payment) return true;
    final wire = activity.wireType;
    if (wire.isEmpty) {
      return kind == ActivityType.createExpense ||
          kind == ActivityType.recurringExpense ||
          kind == ActivityType.updateExpense ||
          kind == ActivityType.deleteExpense ||
          kind == ActivityType.recurringStopped;
    }
    switch (wire) {
      case 'EXPENSE_PAID':
      case 'EXPENSE_CREATED':
      case 'RECURRING_EXPENSE_CREATED':
      case 'EXPENSE_UPDATED':
      case 'EXPENSE_DELETED':
      case 'RECURRING_EXPENSE_STOPPED':
        return true;
      default:
        return false;
    }
  }

  /// The channel for an entry that came without a wire name.
  static NotificationCategory? _categoryOfKind(ActivityType kind) =>
      switch (kind) {
        ActivityType.createExpense ||
        ActivityType.recurringExpense ||
        ActivityType.updateExpense ||
        ActivityType.deleteExpense ||
        ActivityType.recurringStopped ||
        ActivityType.imported ||
        ActivityType.categoriesUpdated =>
          NotificationCategory.expenses,
        ActivityType.comment => NotificationCategory.comments,
        ActivityType.payment => NotificationCategory.settlements,
        ActivityType.inviteMember || ActivityType.invitationChanged => NotificationCategory.members,
        ActivityType.updateGroup ||
        ActivityType.archiveGroup ||
        ActivityType.unarchiveGroup ||
        ActivityType.memberLeft ||
        ActivityType.memberRemoved ||
        ActivityType.memberRoleChanged ||
        ActivityType.participantAdded ||
        ActivityType.participantRemoved ||
        ActivityType.other =>
          null,
      };

  NotificationMessage _messageFor(
      GroupRow row, Activity activity, NotificationCategory category,
      {required bool silent}) {
    final actor = _actor(activity);
    final payload = activity.payload is Map ? activity.payload as Map : null;
    // The subject's title: the payload's title, or the free-text data of a row
    // from an older server with no payload. A payload that doesn't say never
    // falls back to its JSON as a title.
    final what = _text(payload?['title']) ??
        _text(payload?['expenseTitle']) ??
        (payload?['kind'] == 'expense' ? _text(payload?['summary']) : null) ??
        (payload == null ? _text(activity.data) : null) ??
        '';
    final expense = what.isEmpty ? l10n.notificationAnExpense : what;
    final payment = isPaymentActivity(activity);
    final String body;
    if (category == NotificationCategory.comments &&
        (activity.wireType == 'EXPENSE_COMMENTED' || activity.wireType == 'EXPENSE_COMMENT_CREATED')) {
      // A comment: "Ana commented on “Lunch”: “text”" -- or just that they
      // commented when there's no excerpt to show.
      final comment = payload?['kind'] == 'expense_comment' ? payload! : null;
      final title = _text(comment?['expenseTitle']) ?? what;
      final excerpt = _text(comment?['excerpt']) ?? _text(payload?['excerpt']);
      body = excerpt == null
          ? l10n.notificationExpenseCommented(_commenter(activity, actor), title.isEmpty ? l10n.notificationAnExpense : title)
          : l10n.notificationCommentOn(
              _commenter(activity, actor),
              title.isEmpty ? l10n.notificationAnExpense : title,
              excerpt);
    } else if (payment) {
      body = switch (activity.activityType) {
        ActivityType.updateExpense => l10n.notificationPaymentUpdated(actor, expense),
        ActivityType.deleteExpense => l10n.notificationPaymentDeleted(actor, expense),
        _ => l10n.notificationPayment(actor, expense),
      };
    } else if (activity.wireType == 'RECURRING_EXPENSE_STOPPED') {
      body = l10n.notificationRecurrenceStopped(actor, expense);
    } else if (activity.wireType == 'RECURRING_EXPENSE_CREATED' || activity.activityType == ActivityType.recurringExpense) {
      // A monthly expense's next instance wasn't added by anyone: the series
      // did it.
      body = l10n.notificationExpenseRecurred(expense);
    } else if (activity.wireType == 'EXPENSES_IMPORTED' ||
        (activity.wireType.isEmpty && activity.activityType == ActivityType.imported)) {
      final count = payload?['count'];
      final n = count is num ? count.round() : 0;
      body = n == 1 ? l10n.notificationImportedOne(actor) : l10n.notificationImportedMany(actor, n);
    } else if (activity.wireType == 'EXPENSE_CATEGORIES_BULK_UPDATED' ||
        (activity.wireType.isEmpty && activity.activityType == ActivityType.categoriesUpdated)) {
      body = l10n.notificationCategoriesUpdated(actor);
    } else if (activity.wireType == 'EXPENSE_PAID' || activity.activityType == ActivityType.payment) {
      body = l10n.notificationPayment(actor, expense);
    } else {
      body = switch (activity.activityType) {
        ActivityType.createExpense => l10n.notificationExpenseAdded(actor, expense),
        ActivityType.updateExpense => l10n.notificationExpenseUpdated(actor, expense),
        ActivityType.deleteExpense => l10n.notificationExpenseDeleted(actor, expense),
        ActivityType.comment => what.isEmpty
            ? l10n.notificationCommented(actor)
            : l10n.notificationComment(actor, what),
        ActivityType.inviteMember || ActivityType.invitationChanged => l10n.notificationJoined(actor),
        _ => l10n.notificationGroupChanged(actor),
      };
    }
    return NotificationMessage(
      // Stable per entry, so a re-post replaces rather than stacks.
      id: activity.id.hashCode & 0x7fffffff,
      category: category,
      title: row.name,
      body: body,
      groupId: row.id,
      // A deleted expense can't be opened; its group can.
      expenseId: activity.activityType == ActivityType.deleteExpense
          ? null
          : activity.expenseId,
      silent: silent,
    );
  }

  static String? _text(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Who commented: the entry's actor name (never an anonymous placeholder
  /// address), else the payload's author name.
  String _commenter(Activity activity, String actor) {
    final byActor = _text(activity.actorName);
    if (byActor != null && !byActor.endsWith('@anonymous.placeholder.local')) return byActor;
    final payload = activity.payload is Map ? activity.payload as Map : null;
    final author = _text(payload?['authorName']);
    if (author != null && !author.endsWith('@anonymous.placeholder.local')) return author;
    return actor;
  }

  /// The name to credit, or "Someone" when the server has none. Anonymous
  /// accounts are named after their placeholder address, which would put
  /// `guest-…@anonymous.placeholder.local` in the shade.
  String _actor(Activity activity) {
    final name = activity.actorName?.trim() ?? '';
    if (name.isEmpty || name.endsWith('@anonymous.placeholder.local')) {
      return l10n.notificationSomeone;
    }
    return name;
  }
}
