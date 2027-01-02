import '../models/expense.dart';
import '../models/group.dart';

/// Participant names for a group, keyed by participant id: the group's current
/// participants, then the people on its expenses who have since left (Cloud
/// leaves them out of `participants` but still names them on each expense), so
/// their balances and history can be shown by name.
///
/// A participant with no name at all (none in the group, an empty name on an
/// expense) isn't in the map; use [participantName] to fall back to
/// [fallback] rather than showing an id.
Map<String, String> participantNames(
  Group group,
  Iterable<Expense> expenses,
) =>
    participantNamesOf(group.participants, expenses);

/// The same from just a participant list (a screen that doesn't hold the
/// whole [Group]) and the expenses.
Map<String, String> participantNamesOf(
  Iterable<Participant> participants,
  Iterable<Expense> expenses,
) {
  final names = <String, String>{};
  for (final p in participants) {
    if (p.name.trim().isNotEmpty) names[p.id] = p.name;
  }
  for (final e in expenses) {
    for (final p in e.formerParticipants) {
      if (p.name.trim().isNotEmpty) names.putIfAbsent(p.id, () => p.name);
    }
  }
  return names;
}

/// [participantId]'s name in [names], or [fallback] (typically "Former
/// member") for someone who has left or isn't known. Never the bare id.
String participantName(Map<String, String> names, String? participantId, String fallback) {
  if (participantId == null) return fallback;
  final name = names[participantId]?.trim() ?? '';
  return name.isEmpty ? fallback : name;
}
