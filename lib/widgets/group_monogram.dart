import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../services/group_appearance.dart';
import '../theme.dart';
import 'text_scaled.dart';

// Matches spliit-ios MonogramPalette; see THIRD_PARTY_NOTICES.md.
int groupColorIndex(String id) {
  // Only the low three FNV-1a bits affect modulo eight. Keeping those
  // bits avoids platform-dependent integer overflow, including on web.
  var hash = 5;
  for (final byte in utf8.encode(id)) {
    hash = ((hash ^ byte) * 3) & 7;
  }
  return hash;
}

String groupInitials(String name) => name
    .trim()
    .split(RegExp(r'\s+'))
    .where((word) => word.isNotEmpty)
    .take(2)
    .map(_initial)
    .join()
    .toUpperCase();

/// A word's first letter: from its first character that is one. A leading
/// emoji or punctuation mark would otherwise be the whole initial.
String _initial(String word) {
  for (final rune in word.runes) {
    final char = String.fromCharCode(rune);
    if (RegExp(r'[A-Za-z\u00C0-\u024F\u0370-\u03FF\u0400-\u04FF\u0590-\u06FF\u0900-\u097F\u4E00-\u9FFF\uAC00-\uD7AF]')
        .hasMatch(char)) {
      return char;
    }
  }
  return word.characters.first;
}

/// A group's tile: its emoji when it has one, else its initials, in the
/// group's own color when it has one, else the color by id as before. The
/// foreground is a soft tint of the color, so it reads in light and dark mode.
class GroupMonogram extends StatelessWidget {
  const GroupMonogram(
      {super.key, required this.id, required this.name, this.emoji, this.color, this.size = 44});
  final String id;
  final String name;

  /// Cloud's stored emoji: null undecided, '' none picked, else the emoji.
  final String? emoji;

  /// Cloud's stored color: a palette id or `#rrggbb`; null or unknown falls
  /// back to the color by [id].
  final String? color;

  /// The tile's size at the usual text size.
  final double size;

  @override
  Widget build(BuildContext context) {
    final tileColor = parseGroupColor(color) ?? monogramPalette[groupColorIndex(id)];
    final glyph = displayGroupEmoji(emoji);
    return SoftTile(
      color: tileColor,
      size: size,
      builder: (context, color, size) => glyph == null
          ? Text(groupInitials(name),
              // Already scaled with the tile.
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                  color: color, fontSize: size * 0.38, fontWeight: FontWeight.w700))
          : Text(glyph,
              // Already scaled with the tile.
              textScaler: TextScaler.noScaling,
              style: TextStyle(fontSize: size * 0.5)),
    );
  }
}

/// A rounded square in a soft tint of [color], holding a group's emoji or
/// initials, or a category's glyph: what it holds is told its color and
/// the tile's size, which grows with the text (#294) if it [scales].
class SoftTile extends StatelessWidget {
  const SoftTile(
      {super.key, required this.color, required this.builder, this.size = 44, this.scales = true});

  final Color color;
  final Widget Function(BuildContext context, Color foreground, double size) builder;
  final double size;
  final bool scales;

  @override
  Widget build(BuildContext context) {
    final size = scales ? context.textScaled(this.size) : this.size;
    final tint = softTint(context, color);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
            color: tint.background, borderRadius: BorderRadius.circular(size * 0.3)),
        child: builder(context, tint.foreground, size),
      ),
    );
  }
}

/// [name]'s initials on a circle in a soft tint of [color]: a person's. A
/// group's is a rounded square ([GroupMonogram]), so the two tell apart.
///
/// [radius] is at the usual text size; it grows with the text (#294), and
/// the initials with it.
class Monogram extends StatelessWidget {
  const Monogram({super.key, required this.name, required this.color, this.radius = 20});
  final String name;
  final Color color;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final radius = context.textScaled(this.radius);
    final tint = softTint(context, color);
    return ExcludeSemantics(
      child: CircleAvatar(
        radius: radius,
        backgroundColor: tint.background,
        foregroundColor: tint.foreground,
        // Already scaled with the circle.
        child: Text(groupInitials(name),
            textScaler: TextScaler.noScaling,
            style: TextStyle(fontSize: radius * 0.8, fontWeight: FontWeight.w700)),
      ),
    );
  }
}

/// A person's [monogram] before their [name], level with the name's first
/// line however it wraps, rather than centered on the row (Kenneth, #296):
/// Paid for's rows, in the form and the expense details.
class MonogramLabel extends StatelessWidget {
  const MonogramLabel(
      {super.key, required this.monogram, required this.name, this.nameStyle, this.glyphSize = 24});

  final Widget monogram;
  final Widget name;

  /// [name]'s style, if not the surrounding text's, to find its line.
  final TextStyle? nameStyle;

  /// The monogram's size at the usual text size.
  final double glyphSize;

  @override
  Widget build(BuildContext context) {
    final painter = TextPainter(
        text: TextSpan(text: 'X', style: DefaultTextStyle.of(context).style.merge(nameStyle)),
        textScaler: MediaQuery.textScalerOf(context),
        textDirection: Directionality.of(context))
      ..layout();
    final line = painter.height;
    painter.dispose();
    final glyph = context.textScaled(glyphSize);
    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: EdgeInsets.only(top: math.max(0, (line - glyph) / 2)), child: monogram),
      const SizedBox(width: 16),
      Flexible(child: Padding(padding: EdgeInsets.only(top: math.max(0, (glyph - line) / 2)), child: name)),
    ]);
  }
}
