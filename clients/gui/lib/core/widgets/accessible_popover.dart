import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

/// Builder signature for triggers rendered inside [AccessiblePopover] and
/// [AccessiblePopoverMenu].
///
/// Callers must wire [expanded] to the trigger control's semantics (`expanded:`)
/// and attach [triggerFocusNode] to the trigger's `focusNode:` so assistive
/// technology announces open/closed state (WCAG 2.2 SC 4.1.2) and pressing
/// Escape restores keyboard focus to the trigger (WCAG 2.2 SC 2.4.3).
typedef AccessiblePopoverTriggerBuilder = Widget Function(
  BuildContext context,
  bool expanded,
  FocusNode triggerFocusNode,
  VoidCallback toggle,
);

/// Shared accessible popover wrapper around [SaPopover].
///
/// Automatically owns and disposes an internal trigger [FocusNode] (unless an
/// external [childFocusNode] is supplied for managed-controller triggers) and
/// subscribes to [SaPopoverController] state changes so [triggerBuilder]
/// receives synchronized `expanded` state and `triggerFocusNode` on every open
/// and close transition.
class AccessiblePopover extends StatefulWidget {
  const AccessiblePopover({
    super.key,
    required this.triggerBuilder,
    required this.contentBuilder,
    this.controller,
    this.childFocusNode,
    this.alignEnd = true,
    this.popupGap = 6,
    this.minWidth = 188,
    this.maxWidth,
    this.padding = const EdgeInsets.all(6),
    this.bare = false,
    this.reducedMotionOverride,
  });

  final AccessiblePopoverTriggerBuilder triggerBuilder;
  final Widget Function(BuildContext context, VoidCallback close)
  contentBuilder;
  final SaPopoverController? controller;
  final FocusNode? childFocusNode;
  final bool alignEnd;
  final double popupGap;
  final double minWidth;
  final double? maxWidth;
  final EdgeInsetsGeometry padding;
  final bool bare;
  final bool? reducedMotionOverride;

  @override
  State<AccessiblePopover> createState() => _AccessiblePopoverState();
}

class _AccessiblePopoverState extends State<AccessiblePopover> {
  FocusNode? _ownedFocusNode;
  SaPopoverController? _ownedController;

  FocusNode get _effectiveFocusNode =>
      widget.childFocusNode ??
      (_ownedFocusNode ??= FocusNode(debugLabel: 'AccessiblePopoverTrigger'));

  SaPopoverController get _effectiveController =>
      widget.controller ?? (_ownedController ??= SaPopoverController());

  @override
  void didUpdateWidget(AccessiblePopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.childFocusNode == null && widget.childFocusNode != null) {
      _ownedFocusNode?.dispose();
      _ownedFocusNode = null;
    }
    if (oldWidget.controller == null && widget.controller != null) {
      _ownedController?.dispose();
      _ownedController = null;
    }
  }

  @override
  void dispose() {
    _ownedFocusNode?.dispose();
    _ownedController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _effectiveController;
    final triggerFocusNode = _effectiveFocusNode;

    return SaPopover(
      controller: controller,
      triggerFocusNode: triggerFocusNode,
      alignEnd: widget.alignEnd,
      popupGap: widget.popupGap,
      minWidth: widget.minWidth,
      maxWidth: widget.maxWidth,
      padding: widget.padding,
      bare: widget.bare,
      reducedMotionOverride: widget.reducedMotionOverride,
      contentBuilder: widget.contentBuilder,
      triggerBuilder: (ctx, isOpen, toggle) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => widget.triggerBuilder(
          context,
          controller.isOpen || isOpen,
          triggerFocusNode,
          toggle,
        ),
      ),
    );
  }
}

/// Shared accessible popover menu wrapper around [SaMenu].
///
/// Automatically owns and disposes an internal trigger [FocusNode] (unless an
/// external [childFocusNode] is supplied for managed-controller triggers) and
/// subscribes to [SaPopoverController] state changes so [triggerBuilder]
/// receives synchronized `expanded` state and `triggerFocusNode` on every open
/// and close transition.
class AccessiblePopoverMenu extends StatefulWidget {
  const AccessiblePopoverMenu({
    super.key,
    this.entries = const <SaMenuEntry>[],
    this.entriesBuilder,
    required this.triggerBuilder,
    this.controller,
    this.childFocusNode,
    this.alignEnd = true,
    this.popupGap = 6,
    this.minWidth = 200,
    this.maxWidth,
    this.reducedMotionOverride,
  });

  final List<SaMenuEntry> entries;
  final List<SaMenuEntry> Function(BuildContext context)? entriesBuilder;
  final AccessiblePopoverTriggerBuilder triggerBuilder;
  final SaPopoverController? controller;
  final FocusNode? childFocusNode;
  final bool alignEnd;
  final double popupGap;
  final double minWidth;
  final double? maxWidth;
  final bool? reducedMotionOverride;

  @override
  State<AccessiblePopoverMenu> createState() => _AccessiblePopoverMenuState();
}

class _AccessiblePopoverMenuState extends State<AccessiblePopoverMenu> {
  FocusNode? _ownedFocusNode;
  SaPopoverController? _ownedController;

  FocusNode get _effectiveFocusNode =>
      widget.childFocusNode ??
      (_ownedFocusNode ??= FocusNode(
        debugLabel: 'AccessiblePopoverMenuTrigger',
      ));

  SaPopoverController get _effectiveController =>
      widget.controller ?? (_ownedController ??= SaPopoverController());

  @override
  void didUpdateWidget(AccessiblePopoverMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.childFocusNode == null && widget.childFocusNode != null) {
      _ownedFocusNode?.dispose();
      _ownedFocusNode = null;
    }
    if (oldWidget.controller == null && widget.controller != null) {
      _ownedController?.dispose();
      _ownedController = null;
    }
  }

  @override
  void dispose() {
    _ownedFocusNode?.dispose();
    _ownedController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _effectiveController;
    final triggerFocusNode = _effectiveFocusNode;

    return SaMenu(
      entries: widget.entries,
      entriesBuilder: widget.entriesBuilder,
      controller: controller,
      triggerFocusNode: triggerFocusNode,
      alignEnd: widget.alignEnd,
      popupGap: widget.popupGap,
      minWidth: widget.minWidth,
      maxWidth: widget.maxWidth,
      reducedMotionOverride: widget.reducedMotionOverride,
      triggerBuilder: (ctx, isOpen, toggle) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => widget.triggerBuilder(
          context,
          controller.isOpen || isOpen,
          triggerFocusNode,
          toggle,
        ),
      ),
    );
  }
}

/// Lightweight helper for detached managed-controller triggers where the
/// [AccessiblePopover] or [AccessiblePopoverMenu] wraps an outer container
/// (such as the composer card) while the trigger button sits nested inside.
///
/// Subscribes to [controller] via [ListenableBuilder] and forwards the
/// synchronized `expanded` state and shared [focusNode] to [builder].
class AccessiblePopoverTrigger extends StatelessWidget {
  const AccessiblePopoverTrigger({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.builder,
  });

  final SaPopoverController controller;
  final FocusNode focusNode;
  final AccessiblePopoverTriggerBuilder builder;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) =>
          builder(context, controller.isOpen, focusNode, controller.toggle),
    );
  }
}
