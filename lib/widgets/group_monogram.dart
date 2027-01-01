import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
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
    .map((word) => word.characters.first)
    .join()
    .toUpperCase();

class GroupMonogram extends StatelessWidget {
  const GroupMonogram({super.key, required this.id, required this.name});
  final String id;
  final String name;
  @override
  Widget build(BuildContext context) =>
      SoftTile(
        color: monogramPalette[groupColorIndex(id)],
        builder: (context, color, size) => Text(groupInitials(name),
            // Already scaled with the tile.
            textScaler: TextScaler.noScaling,
            style: TextStyle(
                color: color, fontSize: size * 0.38, fontWeight: FontWeight.w700)),
      );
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
