import 'package:flutter/painting.dart';

/// Spliit Cloud's group colors, Tailwind's 500 shades: a stored group color is
/// one of these ids or a custom `#rrggbb`, and anything else means no color
/// of its own (the tile falls back to the color by group id).
const groupColorPalette = <String, int>{
  'slate': 0xff64748b,
  'stone': 0xff78716c,
  'red': 0xffef4444,
  'orange': 0xfff97316,
  'amber': 0xfff59e0b,
  'yellow': 0xffeab308,
  'lime': 0xff84cc16,
  'green': 0xff22c55e,
  'emerald': 0xff10b981,
  'teal': 0xff14b8a6,
  'cyan': 0xff06b6d4,
  'sky': 0xff0ea5e9,
  'blue': 0xff3b82f6,
  'indigo': 0xff6366f1,
  'violet': 0xff8b5cf6,
  'fuchsia': 0xffd946ef,
  'pink': 0xffec4899,
  'rose': 0xfff43f5e,
};

/// The colors to offer, in the order the web app lists them.
final groupColorIds = List<String>.unmodifiable(groupColorPalette.keys);

/// The color a stored `color` names, or null when it is unset, empty (none
/// picked) or not a color this app knows: then the group has no color of its
/// own.
Color? parseGroupColor(String? color) {
  if (color == null) return null;
  final value = color.trim().toLowerCase();
  final palette = groupColorPalette[value];
  if (palette != null) return Color(palette);
  final hex = RegExp(r'^#([0-9a-f]{6})$').firstMatch(value);
  if (hex == null) return null;
  return Color(0xff000000 | int.parse(hex.group(1)!, radix: 16));
}

/// The emoji a group shows, or null when it has none: unset (null, the
/// admin was never asked) and explicitly none ('') both show the initials.
String? displayGroupEmoji(String? emoji) => emoji == null || emoji.isEmpty ? null : emoji;

/// The emoji suggestions the appearance picker opens with: travel, home,
/// food, party, sport, work, couple, pets. Plain emoji rather than ZWJ
/// families or skin tones, which don't render the same on every phone.
const groupEmojiSuggestions = <String>[
  '🏖️', '✈️', '🏔️', '🚗', '🧳', '🏠',
  '🍕', '🍻', '☕', '🥂', '🍔', '🛒',
  '🎉', '🎂', '🎁', '🎄', '🎆', '🎊',
  '💪', '⚽', '🏂', '🎮', '🚴', '🏋️',
  '💼', '🎓', '📚', '💻', '🔧', '📈',
  '❤️', '💕', '👫', '🐶', '🐱', '🌸',
  '🌈', '⭐', '🔥', '💰',
];

/// A group's emoji as the user typed it: trimmed. Empty means none. Null when
/// it can't be stored: more than 32 UTF-16 units (Cloud's limit), or only
/// plain letters, digits, spaces, punctuation and single symbols such as © or
/// ™, which is no emoji.
String? normalizeGroupEmojiInput(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return '';
  if (value.length > 32) return null;
  if (!value.runes.any(_isEmojiLike)) return null;
  return value;
}

bool _isEmojiLike(int rune) {
  // Pictographs live in the supplementary planes, or among the symbols and
  // dingbats of the BMP; arrows, boxes and maths operators there aren't.
  if (rune >= 0x1F000 && rune <= 0x1FAFF) return true;
  if (rune >= 0x2600 && rune <= 0x27BF) return true;
  if (rune >= 0x2900 && rune <= 0x297F) return true;
  if (rune >= 0x2B00 && rune <= 0x2BFF) return true;
  return rune == 0x2934 || rune == 0x2935 || rune == 0x3030 || rune == 0x303D ||
      rune == 0x3297 || rune == 0x3299;
}
