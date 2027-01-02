import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_slidable/flutter_slidable.dart';

import 'app_menu.dart';

/// One action shared by the anchored menu and swipe panes.
class GroupRowAction {
  const GroupRowAction(
      {required this.label,
      required this.icon,
      required this.onSelected,
      this.destructive = false});
  final String label;
  final IconData icon;
  final VoidCallback onSelected;
  final bool destructive;
}

/// Keeps the row uncluttered: swipe to reveal actions, or open the same
/// anchored menu from the row's long press and monogram button.
class GroupRowActions extends StatefulWidget {
  const GroupRowActions(
      {super.key, required this.actions, required this.builder});
  // Favorite, archive, remove, in that order.
  final List<GroupRowAction> actions;
  final Widget Function(BuildContext, VoidCallback openMenu) builder;

  @override
  State<GroupRowActions> createState() => _GroupRowActionsState();
}

class _GroupRowActionsState extends State<GroupRowActions>
    with SingleTickerProviderStateMixin {
  late final SlidableController _controller;
  static const _actionThreshold = 0.5;
  bool _pointerDown = false;
  bool _armed = false;

  void _trackThreshold() {
    if (!_pointerDown || _controller.closing) return;
    final armed = _controller.ratio.abs() >= _actionThreshold;
    if (armed != _armed) {
      _armed = armed;
      HapticFeedback.mediumImpact();
    }
  }

  void _endDrag() => _pointerDown = false;

  @override
  void initState() {
    super.initState();
    _controller = SlidableController(this);
    _controller.animation.addListener(_trackThreshold);
    _controller.endGesture.addListener(_endDrag);
  }

  @override
  void dispose() {
    _controller.animation.removeListener(_trackThreshold);
    _controller.endGesture.removeListener(_endDrag);
    _controller.dispose();
    super.dispose();
  }

  Offset? _pressPosition;
  bool _menuOpen = false;

  List<AppMenuItem> get _menuItems => [
        for (final action in widget.actions)
          AppMenuItem(
              label: action.label,
              icon: action.icon,
              destructive: action.destructive,
              onSelected: action.onSelected),
      ];

  Future<void> _openMenu() async {
    if (_menuOpen) return;
    _menuOpen = true;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final row = context.findRenderObject()! as RenderBox;
    final anchor =
        _pressPosition ?? row.localToGlobal(row.size.center(Offset.zero));
    _pressPosition = null;
    final localAnchor = overlay.globalToLocal(anchor);
    final actions = widget.actions;
    try {
      final selected = await showMenu<int>(
        context: context,
        position: RelativeRect.fromRect(
            Rect.fromLTWH(localAnchor.dx, localAnchor.dy, 1, 1),
            Offset.zero & overlay.size),
        // The popup route clamps the menu to safe screen edges and scrolls
        // when necessary. Text wraps only past the screen's width (#294).
        constraints: appMenuConstraints(context),
        items: [
          for (final (i, item) in _menuItems.indexed) appPopupMenuItem(context, i, item),
        ],
      );
      if (mounted && selected != null) actions[selected].onSelected();
    } finally {
      _menuOpen = false;
    }
  }

  Widget _swipeAction(GroupRowAction action) {
    final colors = Theme.of(context).colorScheme;
    return CustomSlidableAction(
      autoClose: false,
      onPressed: (actionContext) async {
        // Finish closing before the action can move/remove this row.
        await Slidable.of(actionContext)?.close();
        if (mounted) action.onSelected();
      },
      backgroundColor:
          action.destructive ? colors.error : colors.secondaryContainer,
      foregroundColor:
          action.destructive ? colors.onError : colors.onSecondaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Tooltip(
          message: action.label,
          child: Semantics(
              label: action.label,
              excludeSemantics: true,
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(action.icon),
                    const SizedBox(height: 4),
                    Flexible(
                        child: Text(action.label,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis)),
                  ]))),
    );
  }

  DismissiblePane _fullSwipe(GroupRowAction action) => DismissiblePane(
    dismissThreshold: _actionThreshold,
    onDismissed: () {
      action.onSelected(); // Runs synchronously in onDismissed!
    },
  );

  @override
  Widget build(BuildContext context) {
    // Favorite (the first) on the start; the rest, archive and remove, on the
    // end, shown so the last one is the full-swipe. A read-only or friend row
    // offers fewer, so the panes only cover the actions it has.
    final actions = widget.actions;
    final end = actions.length > 1 ? actions.sublist(1).reversed.toList() : const <GroupRowAction>[];
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        _pressPosition = event.position;
        _pointerDown = true;
        _armed = _controller.ratio.abs() >= _actionThreshold;
      },
      onPointerUp: (_) => _endDrag(),
      onPointerCancel: (_) => _endDrag(),
      child: Slidable(
        key: ObjectKey(this),
        controller: _controller,
        groupTag: 'groups',
        startActionPane: actions.isEmpty
            ? null
            : ActionPane(
                motion: const ScrollMotion(),
                extentRatio: 0.3,
                dismissible: _fullSwipe(actions[0]),
                children: [_swipeAction(actions[0])]),
        endActionPane: end.isEmpty
            ? null
            : ActionPane(
                motion: const ScrollMotion(),
                extentRatio: end.length > 1 ? 0.45 : 0.3,
                // Full swipes only change organization; Remove remains an
                // explicit tap.
                dismissible: end.length > 1 ? _fullSwipe(end.last) : null,
                children: [for (final action in end) _swipeAction(action)]),
        child: widget.builder(context, _openMenu),
      ),
    );
  }
}
