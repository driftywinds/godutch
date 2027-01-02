import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme.dart';
import 'form_text.dart';

/// A number typed at a row's end (Kenneth, 2026-10-10): plain
/// right-aligned text on the card rather than a box, only as wide as its
/// digits, with [prefix] (a currency symbol) or [suffix] ("%") right
/// beside them, dimmed with the "0" hint until something's typed. The
/// amount and each person's value in the split are one (#289).
///
/// The text is only as wide as typed, so the whole value is the tap
/// target, or with a [label] or a [row], the whole row. A row is then one
/// element to a screen reader, named by [name] (#263): "Amount, 30",
/// "Bea, Percent, 50", with its tap target the row's. It owns its focus.
class InlineNumberField extends StatefulWidget {
  const InlineNumberField({
    super.key,
    required this.fieldKey,
    required this.controller,
    required this.name,
    this.label,
    this.row,
    this.prefix,
    this.suffix,
    this.contentPadding,
    this.focusNode,
    this.onSubmitted,
  });

  /// The text field's own key, for tests and for a refused save to find.
  final Key fieldKey;
  final TextEditingController controller;

  /// What a screen reader calls it ([namedField]).
  final String name;

  /// The row's label: the field then lays out the row, label first.
  final Widget? label;

  /// Or the row around the field, for a row laid out otherwise. What in
  /// it repeats [name] is for it to leave out of the semantics.
  final Widget Function(BuildContext context, Widget field)? row;
  final String? prefix;
  final String? suffix;
  final EdgeInsetsGeometry? contentPadding;

  /// The caller's focus node, to move the keyboard here from another field
  /// (the title's "next" key goes to the amount). The field makes its own
  /// when null.
  final FocusNode? focusNode;

  /// What the keyboard's action key does (e.g. "done" closes it).
  final VoidCallback? onSubmitted;

  @override
  State<InlineNumberField> createState() => _InlineNumberFieldState();
}

class _InlineNumberFieldState extends State<InlineNumberField> {
  FocusNode? _ownFocus;
  FocusNode get _focus => widget.focusNode ?? (_ownFocus ??= FocusNode());

  @override
  void dispose() {
    _ownFocus?.dispose();
    super.dispose();
  }

  /// A text field keeps room for its caret after the text, 2 wide and 1
  /// apart. Once typed, the value moves over it, to end where the other
  /// rows' values do; the "0" hint has no caret room, and a suffix ("%")
  /// has the line's end.
  static const _caretRoom = 3.0;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    // On an iPhone, its ⓧ after the "%".
    final value = RetypeAssist(
      focus: _focus,
      controller: controller,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, field) {
          final style = controller.text.isEmpty
              ? TextStyle(color: SpliitColors.of(context).secondaryContent)
              : formValueStyle(context);
          final row = Row(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              // The name says what it's in.
              if (widget.prefix case final prefix?) ExcludeSemantics(child: Text(prefix, style: style)),
              Flexible(child: field!),
              if (widget.suffix case final suffix?) ExcludeSemantics(child: Text(suffix, style: style)),
            ],
          );
          final shift = controller.text.isEmpty || widget.suffix != null ? 0.0 : _caretRoom;
          return Transform.translate(
              offset: Offset(Directionality.of(context) == TextDirection.ltr ? shift : -shift, 0), child: row);
        },
        child: IntrinsicWidth(
          child: namedField(
            widget.name,
            TextFormField(
              key: widget.fieldKey,
              controller: controller,
              focusNode: _focus,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => widget.onSubmitted?.call(),
              // Longer than any real amount, and short enough that its
              // cents stay an exact whole number.
              inputFormatters: [LengthLimitingTextInputFormatter(14)],
              textAlign: TextAlign.end,
              decoration: InputDecoration(
                  hint: unreadHint(context, '0'), isDense: true, contentPadding: widget.contentPadding),
            ),
          ),
        ),
      ),
    );
    final row = switch ((widget.label, widget.row)) {
      // The label is the name.
      (final label?, _) => formFieldRow(context, ExcludeSemantics(child: label), value),
      (_, final row?) => row(context, value),
      _ => null,
    };
    final tappable = GestureDetector(behavior: HitTestBehavior.opaque, onTap: _focus.requestFocus, child: row ?? value);
    return row == null ? tappable : MergeSemantics(child: tappable);
  }
}
