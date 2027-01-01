import 'dart:convert';

import 'package:flutter/foundation.dart';

/// What a notification is about, one Android channel each: the system's own
/// notification settings list them by those names, so each can be silenced
/// on its own.
enum NotificationCategory {
  expenses('expenses'),
  comments('comments'),
  settlements('settlements'),
  members('members');

  const NotificationCategory(this.id);

  /// The Android channel's id. Never change one: a channel is permanent once
  /// a phone has seen it.
  final String id;
}

/// One notification to post: the group's name in bold, what happened under
/// it.
@immutable
class NotificationMessage {
  const NotificationMessage({
    required this.id,
    required this.category,
    required this.title,
    required this.body,
    this.groupId,
    this.expenseId,
    this.silent = false,
    this.isSummary = false,
  });

  /// The shade's id: the same id replaces its notification instead of
  /// stacking another.
  final int id;

  final NotificationCategory category;

  /// The group's name.
  final String title;

  /// What happened, in a sentence.
  final String body;

  /// Where a tap goes; null for a notification that opens nothing (the test
  /// one).
  final String? groupId;
  final String? expenseId;

  /// Shown without a sound: the second and later ones of a group in one
  /// check, which would otherwise ring one after another.
  final bool silent;

  /// The line Android collapses a group's notifications under.
  final bool isSummary;

  String get payload => jsonEncode({
        if (groupId != null) 'groupId': groupId,
        if (expenseId != null) 'expenseId': expenseId,
      });
}

/// Where a poll's notifications go: the phone's shade, or a list in a test.
abstract class NotificationSink {
  /// Posts [message]; false when it couldn't be.
  Future<bool> show(NotificationMessage message);

  /// The kinds the phone lets this app show, or null when its
  /// notifications are off altogether.
  Future<Set<NotificationCategory>?> allowedCategories();
}

/// Why a check for new activity didn't get through.
enum PollProblem {
  /// The phone has no connection, or the server didn't answer.
  offline,

  /// The server answered, but not with a group's activity.
  server,

  /// The session ended: nothing can be read until the user signs in.
  signedOut,

  /// The phone's settings have this app's notifications off.
  blocked,

  /// There was news, and the phone wouldn't show it.
  notShown;

  static PollProblem? fromName(String? name) =>
      values.where((p) => p.name == name).firstOrNull;
}

/// What one check for new activity did.
@immutable
class PollResult {
  const PollResult({
    this.groups = 0,
    this.shown = 0,
    this.muted = 0,
    this.problem,
  });

  /// How many groups' activity was read.
  final int groups;

  /// How many notifications went out.
  final int shown;

  /// How many groups were passed over, being muted.
  final int muted;

  /// Why it wasn't complete, or null when every group asked was read and
  /// everything new was shown.
  final PollProblem? problem;
}

/// What a tapped notification asks the app to open.
@immutable
class NotificationTarget {
  const NotificationTarget({required this.groupId, this.expenseId});

  final String groupId;
  final String? expenseId;

  /// Reads a [NotificationMessage.payload] back; null for anything else.
  static NotificationTarget? fromPayload(String? payload) {
    if (payload == null || payload.isEmpty) return null;
    try {
      final json = jsonDecode(payload);
      if (json is! Map) return null;
      final groupId = json['groupId'];
      if (groupId is! String || groupId.isEmpty) return null;
      final expenseId = json['expenseId'];
      return NotificationTarget(
        groupId: groupId,
        expenseId: expenseId is String && expenseId.isNotEmpty ? expenseId : null,
      );
    } on FormatException {
      return null;
    }
  }
}
