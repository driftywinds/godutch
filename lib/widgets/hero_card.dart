import 'package:flutter/material.dart';

import '../theme.dart';
import '../utils/spoken.dart';
import '../l10n/context_l10n.dart';
import 'grouped_section.dart';

/// The one figure a screen leads with, on the app's own green: where you
/// stand, or what a group has spent. Under it, up to a few smaller ones
/// that explain it.
class HeroCard extends StatelessWidget {
  const HeroCard({
    super.key,
    required this.label,
    required this.amount,
    this.figures = const [],
    this.note,
    this.onTap,
    this.margin = const EdgeInsets.fromLTRB(
        GroupedSection.inset, 0, GroupedSection.inset, 20),
  });

  /// Which way the money goes; [amount] has no sign.
  final String label;

  /// Already formatted by `formatMoney`.
  final String amount;
  final List<({String label, String value})> figures;
  final String? note;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = SpliitColors.of(context);
    const white = Colors.white;
    final soft = white.withValues(alpha: 0.88);
    final radius = BorderRadius.circular(26);
    return Padding(
      padding: margin,
      child: Semantics(
        container: true,
        button: onTap != null,
        label: spokenSentences([
          '$label $amount',
          for (final figure in figures) '${figure.label} ${figure.value}',
          if (note case final note?) note,
        ], context.l10n.spokenSentenceEnd),
        onTap: onTap,
        excludeSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [colors.heroStart, colors.heroEnd],
              ),
            ),
            child: InkWell(
              onTap: onTap,
              borderRadius: radius,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      Expanded(
                        child: Text(label,
                            style: text.bodyMedium?.copyWith(
                                color: soft, fontWeight: FontWeight.w600)),
                      ),
                      if (onTap != null)
                        Icon(Icons.arrow_forward, size: 20, color: soft),
                    ]),
                    const SizedBox(height: 4),
                    // Shrunk rather than wrapped: a figure broken over two
                    // lines reads as two.
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(amount,
                          maxLines: 1,
                          style: text.displaySmall?.copyWith(
                            color: white,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -1.2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          )),
                    ),
                    if (figures.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Divider(height: 1, color: white.withValues(alpha: 0.2)),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 28,
                        runSpacing: 10,
                        children: [
                          for (final figure in figures)
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(figure.label,
                                    style:
                                        text.bodySmall?.copyWith(color: soft)),
                                const SizedBox(height: 2),
                                Text(figure.value,
                                    style: text.titleMedium?.copyWith(
                                      color: white,
                                      fontWeight: FontWeight.w700,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    )),
                              ],
                            ),
                        ],
                      ),
                    ],
                    if (note case final note?) ...[
                      const SizedBox(height: 10),
                      Text(note, style: text.bodySmall?.copyWith(color: soft)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How much of the largest amount in its list a row's is: a thin bar in
/// the row's own color. The amount beside it says the figure, so a screen
/// reader skips this.
class ShareBar extends StatelessWidget {
  const ShareBar({super.key, required this.value, required this.color});

  /// From 0 to 1.
  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            child: SizedBox(
              height: 6,
              child: FractionallySizedBox(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: value.isFinite ? value.clamp(0.0, 1.0) : 0,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                      color: color, borderRadius: BorderRadius.circular(3)),
                ),
              ),
            ),
          ),
        ),
      );
}
