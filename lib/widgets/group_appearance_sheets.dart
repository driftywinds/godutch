import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../l10n/context_l10n.dart';
import '../services/group_appearance.dart';
import 'bottom_inset.dart';
import 'grouped_section.dart';

/// The sheet that picks a group's emoji: a grid of [groupEmojiSuggestions],
/// a field for any other emoji typed or pasted from the keyboard, and "No
/// emoji". Returns Cloud's stored value: '' for none, else the emoji; null
/// when dismissed.
Future<String?> showGroupEmojiSheet(BuildContext context, {required String current}) {
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _EmojiSheet(current: current),
  );
}

/// The sheet that picks a group's color: the palette's swatches, each named
/// for screen readers and checked when chosen, plus "No color". Returns a
/// palette id or `#rrggbb`, '' for none; null when dismissed.
Future<String?> showGroupColorSheet(BuildContext context, {required String current}) {
  // What is marked chosen: a palette id, '' when none is picked, or the custom
  // color itself (shown as an extra, selected swatch first so it can be kept).
  final palette = groupColorPalette.containsKey(current) ? current : null;
  final custom = palette == null ? parseGroupColor(current) : null;
  // Only an explicitly empty value is "No color"; an unknown one selects
  // nothing at all.
  final none = palette == null && custom == null && current.isEmpty;
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _ColorSheet(selected: palette, noColor: none, custom: custom),
  );
}

/// A color as #RRGGBB, for its swatch's name to a screen reader.
String hexColorLabel(Color c) =>
    '#${(c.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';

class _EmojiSheet extends StatefulWidget {
  const _EmojiSheet({required this.current});
  final String current;

  @override
  State<_EmojiSheet> createState() => _EmojiSheetState();
}

class _EmojiSheetState extends State<_EmojiSheet> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    // A custom emoji starts in the field, ready to change or clear.
    if (widget.current.isNotEmpty && !groupEmojiSuggestions.contains(widget.current)) {
      _controller.text = widget.current;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _pick(String value) => Navigator.of(context).pop(value);

  void _typed(String raw) {
    final normalized = normalizeGroupEmojiInput(raw);
    if (normalized == null) {
      setState(() => _error = context.l10n.groupAppearanceInvalidEmoji);
      return;
    }
    if (_error != null) setState(() => _error = null);
    // An emoji typed or pasted from the keyboard is the choice at once.
    if (normalized.isNotEmpty) _pick(normalized);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: withBottomInset(context, const EdgeInsets.fromLTRB(20, 0, 20, 20)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.groupAppearanceEmojiLabelFull,
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),
            GroupedSection(
              margin: EdgeInsets.zero,
              children: [
                ListTile(
                  leading: const Icon(Icons.block_outlined),
                  title: Text(l10n.groupAppearanceNoEmoji),
                  selected: widget.current.isEmpty,
                  trailing: widget.current.isEmpty ? const Icon(Icons.check) : null,
                  onTap: () => _pick(''),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text(l10n.groupAppearanceCustomEmojiLabel,
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            TextField(
              controller: _controller,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                hintText: l10n.groupAppearanceCustomEmojiHint,
                errorText: _error,
                errorMaxLines: 2,
              ),
              onChanged: _typed,
              onSubmitted: _typed,
            ),
            const SizedBox(height: 20),
            for (var row = 0; row * 6 < groupEmojiSuggestions.length; row++)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(children: [
                  for (var col = 0; col < 6; col++)
                    Expanded(
                      child: row * 6 + col < groupEmojiSuggestions.length
                          ? _EmojiCell(
                              emoji: groupEmojiSuggestions[row * 6 + col],
                              selected: groupEmojiSuggestions[row * 6 + col] == widget.current,
                              onTap: _pick,
                            )
                          : const SizedBox.shrink(),
                    ),
                ]),
              ),
          ],
        ),
      ),
    );
  }
}

class _EmojiCell extends StatelessWidget {
  const _EmojiCell({required this.emoji, required this.selected, required this.onTap});
  final String emoji;
  final bool selected;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: emoji,
      excludeSemantics: true,
      child: InkWell(
        onTap: () => onTap(emoji),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          margin: const EdgeInsets.symmetric(horizontal: 2),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? scheme.primaryContainer
                : scheme.surfaceContainerHighest.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(14),
            border: selected ? Border.all(color: scheme.primary, width: 1.5) : null,
          ),
          // The emoji grows a little with the text, but doesn't crowd the grid.
          child: Text(emoji,
              textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.25),
              style: const TextStyle(fontSize: 24, height: 1.25)),
        ),
      ),
    );
  }
}

class _ColorSheet extends StatelessWidget {
  const _ColorSheet({this.selected, this.noColor = false, this.custom});

  /// The palette id chosen, or null when none of the palette is.
  final String? selected;

  /// Whether "No color" is the chosen one (the group has no color picked).
  final bool noColor;

  /// The group's own custom color, when it has one: an extra swatch first,
  /// checked, whose tap keeps it.
  final Color? custom;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: withBottomInset(context, const EdgeInsets.fromLTRB(20, 0, 20, 20)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.groupAppearanceColorLabelFull,
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              if (custom case final custom?)
                _Swatch(
                  label: hexColorLabel(custom),
                  selected: true,
                  color: custom,
                  onTap: () => Navigator.of(context).pop(),
                ),
              for (final entry in groupColorPalette.entries)
                _Swatch(
                  label: groupColorName(l10n, entry.key),
                  selected: selected == entry.key,
                  color: Color(entry.value),
                  onTap: () => Navigator.of(context).pop(entry.key),
                ),
              _Swatch(
                label: l10n.groupAppearanceNoColor,
                selected: noColor,
                color: null,
                onTap: () => Navigator.of(context).pop(''),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({required this.label, required this.selected, required this.color, required this.onTap});
  final String label;
  final bool selected;
  final Color? color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isNone = color == null;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 48,
          height: 48,
          padding: const EdgeInsets.all(3),
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isNone ? null : color,
              border: isNone
                  ? Border.all(color: scheme.outlineVariant, width: 1.5)
                  : null,
              boxShadow: selected
                  ? [BoxShadow(color: scheme.primary, spreadRadius: 2, blurRadius: 0)]
                  : null,
            ),
            child: isNone
                ? Icon(Icons.block_outlined, size: 20, color: scheme.onSurfaceVariant)
                : selected
                    ? const Icon(Icons.check, color: Colors.white, size: 22)
                    : null,
          ),
        ),
      ),
    );
  }
}

/// The palette color's name in the app's language.
String groupColorName(AppLocalizations l10n, String id) => switch (id) {
      'slate' => l10n.groupAppearanceColorsSlate,
      'stone' => l10n.groupAppearanceColorsStone,
      'red' => l10n.groupAppearanceColorsRed,
      'orange' => l10n.groupAppearanceColorsOrange,
      'amber' => l10n.groupAppearanceColorsAmber,
      'yellow' => l10n.groupAppearanceColorsYellow,
      'lime' => l10n.groupAppearanceColorsLime,
      'green' => l10n.groupAppearanceColorsGreen,
      'emerald' => l10n.groupAppearanceColorsEmerald,
      'teal' => l10n.groupAppearanceColorsTeal,
      'cyan' => l10n.groupAppearanceColorsCyan,
      'sky' => l10n.groupAppearanceColorsSky,
      'blue' => l10n.groupAppearanceColorsBlue,
      'indigo' => l10n.groupAppearanceColorsIndigo,
      'violet' => l10n.groupAppearanceColorsViolet,
      'fuchsia' => l10n.groupAppearanceColorsFuchsia,
      'pink' => l10n.groupAppearanceColorsPink,
      'rose' => l10n.groupAppearanceColorsRose,
      _ => id,
    };
