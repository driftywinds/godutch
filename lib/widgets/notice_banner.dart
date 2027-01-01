import 'package:flutter/material.dart';

import '../theme.dart';
import 'grouped_section.dart';

/// A notice above a screen's content: what's wrong with it, and the one
/// thing to do about it. On its own tinted card, so it reads as being
/// about the whole screen rather than as part of the list under it.
class NoticeBanner extends StatelessWidget {
  const NoticeBanner({
    super.key,
    required this.icon,
    required this.message,
    this.action,
    this.onAction,
    this.margin = const EdgeInsets.fromLTRB(
        GroupedSection.inset, 0, GroupedSection.inset, 16),
  });

  final IconData icon;
  final String message;

  /// The button's label; no button without both it and [onAction].
  final String? action;
  final VoidCallback? onAction;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = SpliitColors.of(context);
    final action = this.action;
    final onAction = this.onAction;
    return Padding(
      padding: margin,
      child: Semantics(
        container: true,
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.noticeSoft,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 20, color: colors.notice),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(message, style: theme.textTheme.bodyMedium),
                      if (action != null && onAction != null)
                        TextButton(
                          onPressed: onAction,
                          style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(48, 36),
                            alignment: AlignmentDirectional.centerStart,
                          ),
                          child: Text(action),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
