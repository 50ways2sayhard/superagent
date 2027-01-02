import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import '../../../core/theme/app_theme.dart';

import 'chat_scroll_coordinator.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/async_state_widgets.dart';
import '../../../core/widgets/chat_scroll_constants.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/theme/app_visual_tokens.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Resolves the WCAG 2.2 SC 1.4.11 (>= 3.0:1) scrollbar thumb color using
/// opaque [AppVisualTokens] scroll indicator tokens.
Color virtualScrollbarThumbColorFor(
  AppVisualTokens tokens, {
  required bool active,
}) {
  return active ? tokens.scrollIndicatorActive : tokens.scrollIndicatorIdle;
}

/// Computes virtual scrollbar geometry for a reverse-anchored (`reverse: true`)
/// conversation list, remaining invariant as older pages append above
/// [maxScrollExtent] by counting [remainingOlderCount] unloaded items.
///
/// In reverse coordinates:
/// - [minScrollExtent] is the visual bottom (newest messages).
/// - [maxScrollExtent] is the visual top (oldest loaded messages).
/// - `thumbFractionOffset == 0.0` is the visual top and `1.0` is the visual bottom.
({
  double virtualMinExtent,
  double virtualMaxExtent,
  double thumbFractionOffset,
  double thumbExtentFraction,
  bool scrollable,
})
computeVirtualScrollbarGeometry({
  required double minScrollExtent,
  required double maxScrollExtent,
  required double pixels,
  required double viewportDimension,
  required int remainingOlderCount,
  required double estimatedItemExtent,
}) {
  final virtualMin = minScrollExtent;
  final virtualMax =
      maxScrollExtent +
      (remainingOlderCount > 0
          ? remainingOlderCount * estimatedItemExtent
          : 0.0);
  final range = virtualMax - virtualMin;
  if (range <= 1.0 || viewportDimension <= 0.0) {
    return (
      virtualMinExtent: virtualMin,
      virtualMaxExtent: virtualMax,
      thumbFractionOffset: 0.0,
      thumbExtentFraction: 1.0,
      scrollable: false,
    );
  }
  final totalContent = range + viewportDimension;
  final extentFraction = (viewportDimension / totalContent).clamp(0.0, 1.0);
  final clampedPixels = pixels.clamp(virtualMin, virtualMax);
  final offsetFraction = ((virtualMax - clampedPixels) / range).clamp(0.0, 1.0);
  return (
    virtualMinExtent: virtualMin,
    virtualMaxExtent: virtualMax,
    thumbFractionOffset: offsetFraction,
    thumbExtentFraction: extentFraction,
    scrollable: true,
  );
}

/// A virtualized, bottom-anchored (`reverse: true`) conversation list that opens
/// settled at the newest message on Frame 1, top-aligns short conversations,
/// preserves reading position when newer or older batches arrive, caches measured
/// item heights, and renders a stable virtualized scrollbar.
class LazyConversationList<T> extends StatefulWidget {
  const LazyConversationList({
    super.key,
    required this.listKey,
    required this.slotId,
    required this.scrollController,
    required this.onUserScroll,
    required this.items,
    required this.sortKeyOf,
    required this.itemBuilder,
    required this.topHeader,
    this.emptyPlaceholder,
    this.bottomFooter,
    required this.hasMore,
    required this.loadingMore,
    this.onLoadMore,
    required this.canTriggerLoadMore,
    required this.readAnchor,
    required this.writeAnchor,
    this.measuredExtents,
    this.remainingOlderCount = 0,
    this.visuallySettled = true,
    this.defaultItemExtent = ChatScrollConstants.defaultItemExtent,
    this.padding = const EdgeInsets.all(16),
    this.loadMoreThreshold = ChatScrollConstants.loadMoreThreshold,
    this.maxContentWidth,
    this.scrollbarRightInset = 2.0,
  });

  final Key listKey;
  final String slotId;
  final ScrollController scrollController;
  final bool Function(UserScrollNotification notification) onUserScroll;

  /// Chronological items (oldest at index 0, newest at index `length - 1`).
  final List<T> items;
  final int Function(T item) sortKeyOf;
  final Widget Function(BuildContext context, T item, int index) itemBuilder;
  final Widget topHeader;
  final Widget? emptyPlaceholder;
  final Widget? bottomFooter;
  final bool hasMore;
  final bool loadingMore;
  final VoidCallback? onLoadMore;
  final bool Function() canTriggerLoadMore;
  final ChatPaginationAnchor? Function() readAnchor;
  final ValueChanged<ChatPaginationAnchor> writeAnchor;

  /// Optional external height cache owned by [ChatScrollCoordinator] so measured
  /// extents survive tab/section switches.
  final Map<int, double>? measuredExtents;
  final int remainingOlderCount;
  final bool visuallySettled;
  final double defaultItemExtent;
  final EdgeInsets padding;
  final double loadMoreThreshold;

  /// When set, every piece of conversation content (header, placeholder,
  /// items, banner, footer) is centered inside a column capped at this width
  /// while the scroll view and virtual scrollbar stay flush with the stage.
  final double? maxContentWidth;

  /// Right inset for the 24px virtual scrollbar hit track (widened to clear
  /// `shell.rightResizeHandle` when an inline right dock is open).
  final double scrollbarRightInset;

  @override
  State<LazyConversationList<T>> createState() =>
      _LazyConversationListState<T>();
}

class _LazyConversationListState<T> extends State<LazyConversationList<T>> {
  final Key _centerKey = UniqueKey();
  final ReverseScrollAnchorController _reverseAnchorController =
      ReverseScrollAnchorController();
  final Map<int, double> _localMeasuredExtents = {};
  int? _lastRequestedHeadKey;

  Map<int, double> get _measuredExtents =>
      widget.measuredExtents ?? _localMeasuredExtents;

  @override
  void dispose() {
    _reverseAnchorController.clear();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant LazyConversationList<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.slotId != widget.slotId) {
      _reverseAnchorController.clear();
      _lastRequestedHeadKey = null;
      _localMeasuredExtents.clear();
      return;
    }
    if (oldWidget.loadingMore && !widget.loadingMore) {
      _lastRequestedHeadKey = null;
    } else if (oldWidget.items.isNotEmpty &&
        widget.items.isNotEmpty &&
        widget.sortKeyOf(oldWidget.items.first) !=
            widget.sortKeyOf(widget.items.first)) {
      _lastRequestedHeadKey = null;
    }
  }

  void _maybeTriggerLoadMore(ScrollMetrics metrics) {
    if (!widget.hasMore ||
        widget.loadingMore ||
        widget.onLoadMore == null ||
        widget.items.isEmpty ||
        !widget.canTriggerLoadMore()) {
      return;
    }
    // In reverse: true coordinates, extentAfter is the distance to visual top.
    if (metrics.extentAfter > widget.loadMoreThreshold) return;
    final headKey = widget.sortKeyOf(widget.items.first);
    if (_lastRequestedHeadKey == headKey) return;
    _lastRequestedHeadKey = headKey;
    widget.onLoadMore!();
  }

  ChatPaginationAnchor? _resolveOrSeedAnchor() {
    if (widget.items.isEmpty) return null;
    final existing = widget.readAnchor();
    if (existing != null) return existing;
    final seeded = ChatPaginationAnchor(
      anchorSortKey: widget.sortKeyOf(widget.items.last),
    );
    widget.writeAnchor(seeded);
    return seeded;
  }

  Widget _constrainContentWidth(Widget child) {
    final maxWidth = widget.maxContentWidth;
    if (maxWidth == null) return child;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: SizedBox(width: double.infinity, child: child),
      ),
    );
  }

  Widget _buildMeasuredItem(BuildContext context, T item, int index) {
    final key = widget.sortKeyOf(item);
    // The width constraint wrapper sits outside the extent measurement so
    // `_MeasureExtent` lays its child out at the constrained width and the
    // cached extent matches exactly what is painted.
    return _constrainContentWidth(
      _MeasureExtent(
        sortKey: key,
        cache: _measuredExtents,
        child: widget.itemBuilder(context, item, index),
      ),
    );
  }

  SliverList _buildCachedSliverList({
    required int itemCount,
    required int? Function(int index) sortKeyAt,
    required NullableIndexedWidgetBuilder itemBuilder,
  }) {
    return SliverList(
      delegate: _CachingSliverChildBuilderDelegate(
        itemBuilder,
        childCount: itemCount,
        sortKeyAt: sortKeyAt,
        measuredExtents: _measuredExtents,
        defaultItemExtent: widget.defaultItemExtent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.padding;
    final anchor = _resolveOrSeedAnchor();
    final slivers = <Widget>[];

    if (widget.items.isEmpty || anchor == null) {
      if (widget.bottomFooter != null) {
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(p.left, 0, p.right, p.bottom),
            sliver: SliverToBoxAdapter(
              child: _constrainContentWidth(widget.bottomFooter!),
            ),
          ),
        );
      }
      slivers.add(
        SliverPadding(
          key: _centerKey,
          padding: EdgeInsets.fromLTRB(
            p.left,
            0,
            p.right,
            widget.bottomFooter == null ? p.bottom : 0,
          ),
          sliver: SliverToBoxAdapter(
            child: widget.emptyPlaceholder != null
                ? _constrainContentWidth(widget.emptyPlaceholder!)
                : const SizedBox.shrink(),
          ),
        ),
      );
      slivers.add(
        SliverPadding(
          padding: EdgeInsets.fromLTRB(p.left, p.top, p.right, 0),
          sliver: SliverToBoxAdapter(
            child: _constrainContentWidth(widget.topHeader),
          ),
        ),
      );
    } else {
      // Split around anchorSortKey using exact match first so non-monotonic
      // synthetic keys (e.g. RightPanelTaskDetail) still split accurately.
      var splitIdx = widget.items.lastIndexWhere(
        (e) => widget.sortKeyOf(e) == anchor.anchorSortKey,
      );
      if (splitIdx < 0) {
        splitIdx = widget.items.lastIndexWhere(
          (e) => widget.sortKeyOf(e) <= anchor.anchorSortKey,
        );
      }
      if (splitIdx < 0) {
        splitIdx = widget.items.length - 1;
      }
      final olderOrAnchorItems = widget.items.sublist(0, splitIdx + 1);
      final newerItems = widget.items.sublist(splitIdx + 1);

      // 1. Visual bottom (reverse growth, below center): bottomFooter
      if (widget.bottomFooter != null) {
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(p.left, 0, p.right, p.bottom),
            sliver: SliverToBoxAdapter(
              child: _constrainContentWidth(widget.bottomFooter!),
            ),
          ),
        );
      }

      // 2. Newer items arriving after anchor (reverse growth, below center).
      // Always kept in tree so sliver positions before center stay stable.
      slivers.add(
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            p.left,
            0,
            p.right,
            widget.bottomFooter == null && newerItems.isNotEmpty ? p.bottom : 0,
          ),
          sliver: _buildCachedSliverList(
            itemCount: newerItems.length,
            sortKeyAt: (index) => widget.sortKeyOf(newerItems[index]),
            itemBuilder: (context, index) => _buildMeasuredItem(
              context,
              newerItems[index],
              splitIdx + 1 + index,
            ),
          ),
        ),
      );

      // 3. Center sliver (forward growth = upward into history):
      // index 0 is newest <= anchor (at pixels == 0), growing upward to oldest.
      slivers.add(
        SliverPadding(
          key: _centerKey,
          padding: EdgeInsets.fromLTRB(
            p.left,
            0,
            p.right,
            widget.bottomFooter == null && newerItems.isEmpty ? p.bottom : 0,
          ),
          sliver: _buildCachedSliverList(
            itemCount: olderOrAnchorItems.length,
            sortKeyAt: (revIdx) {
              final originalIdx = olderOrAnchorItems.length - 1 - revIdx;
              return widget.sortKeyOf(olderOrAnchorItems[originalIdx]);
            },
            itemBuilder: (context, revIdx) {
              final originalIdx = olderOrAnchorItems.length - 1 - revIdx;
              return _buildMeasuredItem(
                context,
                olderOrAnchorItems[originalIdx],
                originalIdx,
              );
            },
          ),
        ),
      );

      // 4. Visual top (forward growth, above oldest item): banner or topHeader
      if (widget.hasMore) {
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(p.left, p.top, p.right, 10),
            sliver: SliverToBoxAdapter(
              child: _constrainContentWidth(
                _OlderHistoryBanner(
                  loading: widget.loadingMore,
                  onTap: widget.onLoadMore,
                ),
              ),
            ),
          ),
        );
      } else {
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(p.left, p.top, p.right, 0),
            sliver: SliverToBoxAdapter(
              child: _constrainContentWidth(widget.topHeader),
            ),
          ),
        );
      }
    }

    final showContent = widget.visuallySettled || widget.items.isEmpty;

    return Opacity(
      opacity: showContent ? 1.0 : 0.0,
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.depth != 0) return false;
          if (notification is UserScrollNotification) {
            if (notification.direction != ScrollDirection.idle) {
              _reverseAnchorController.clear();
            }
            return widget.onUserScroll(notification);
          }
          if (notification is ScrollUpdateNotification) {
            if ((notification.scrollDelta ?? 0) > 0) {
              _maybeTriggerLoadMore(notification.metrics);
            }
          } else if (notification is OverscrollNotification) {
            if (notification.overscroll > 0) {
              _maybeTriggerLoadMore(notification.metrics);
            }
          }
          return false;
        },
        child: _VirtualConversationScrollbar(
          slotId: widget.slotId,
          controller: widget.scrollController,
          remainingOlderCount: widget.remainingOlderCount,
          estimatedItemExtent: widget.defaultItemExtent,
          visible: showContent,
          rightInset: widget.scrollbarRightInset,
          onUserDrag: _reverseAnchorController.clear,
          onDraggedNearTop: (metrics) => _maybeTriggerLoadMore(metrics),
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context)
                .copyWith(scrollbars: false),
            child: ReverseScrollAnchorScope(
              controller: _reverseAnchorController,
              child: _TopAlignedReverseScrollView(
                key: widget.listKey,
                controller: widget.scrollController,
                reverse: true,
                center: _centerKey,
                anchorController: _reverseAnchorController,
                physics: conversationScrollPhysicsFor(
                  Theme.of(context).platform,
                ),
                slivers: slivers,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [CustomScrollView] variant that top-aligns short conversations in `reverse: true`
/// mode and avoids empty air above the top when content overflows via reverse slivers.
class _TopAlignedReverseScrollView extends CustomScrollView {
  final ReverseScrollAnchorController anchorController;

  const _TopAlignedReverseScrollView({
    super.key,
    super.controller,
    super.reverse,
    super.center,
    super.physics,
    super.slivers,
    required this.anchorController,
  });

  @override
  Widget buildViewport(
    BuildContext context,
    ViewportOffset offset,
    AxisDirection axisDirection,
    List<Widget> slivers,
  ) {
    assert(() {
      switch (axisDirection) {
        case AxisDirection.up:
        case AxisDirection.down:
          return debugCheckHasDirectionality(
            context,
            why: 'to determine the cross-axis direction of the scroll view',
          );
        case AxisDirection.left:
        case AxisDirection.right:
          return true;
      }
    }());
    return _TopAlignedReverseViewport(
      axisDirection: axisDirection,
      offset: offset,
      slivers: slivers,
      scrollCacheExtent: scrollCacheExtent,
      center: center,
      anchor: anchor,
      clipBehavior: clipBehavior,
      anchorController: anchorController,
    );
  }
}

class _TopAlignedReverseViewport extends Viewport {
  final ReverseScrollAnchorController anchorController;

  _TopAlignedReverseViewport({
    required super.axisDirection,
    required super.offset,
    super.anchor,
    super.center,
    super.scrollCacheExtent,
    super.slivers,
    super.clipBehavior,
    required this.anchorController,
  });

  @override
  RenderViewport createRenderObject(BuildContext context) {
    return _RenderTopAlignedReverseViewport(
      axisDirection: axisDirection,
      crossAxisDirection:
          crossAxisDirection ??
          Viewport.getDefaultCrossAxisDirection(context, axisDirection),
      anchor: anchor,
      offset: offset,
      scrollCacheExtent: scrollCacheExtent,
      clipBehavior: clipBehavior,
      anchorController: anchorController,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderTopAlignedReverseViewport renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject.anchorController = anchorController;
  }
}

class _RenderTopAlignedReverseViewport extends RenderViewport {
  ReverseScrollAnchorController? _anchorController;

  _RenderTopAlignedReverseViewport({
    super.axisDirection,
    required super.crossAxisDirection,
    required super.offset,
    super.anchor,
    super.scrollCacheExtent,
    super.clipBehavior,
    ReverseScrollAnchorController? anchorController,
  }) {
    _anchorController = anchorController;
  }

  set anchorController(ReverseScrollAnchorController? value) {
    if (identical(_anchorController, value)) return;
    _anchorController?.detachViewport(this);
    _anchorController = value;
    if (attached) {
      _anchorController?.attachViewport(this, _readAnchorSnapshot);
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _anchorController?.attachViewport(this, _readAnchorSnapshot);
  }

  @override
  void detach() {
    _anchorController?.detachViewport(this);
    super.detach();
  }

  bool _isInForwardSliver(RenderObject candidate) {
    RenderObject? node = candidate;
    while (node != null && !identical(node.parent, this)) {
      node = node.parent;
    }
    if (node is! RenderSliver) return false;
    var passedCenter = false;
    var sliver = firstChild;
    while (sliver != null) {
      if (identical(sliver, center)) {
        passedCenter = true;
      }
      if (identical(sliver, node)) {
        return passedCenter;
      }
      sliver = childAfter(sliver);
    }
    return false;
  }

  ReverseViewportSnapshot? _readAnchorSnapshot() {
    if (!attached ||
        !hasSize ||
        axisDirection != AxisDirection.up ||
        anchor != 0.0 ||
        center == null) {
      return null;
    }
    return (
      viewportBox: this,
      pixels: offset.pixels,
      isInForwardSliver: _isInForwardSliver,
      resolveItem: _resolveMeasuredItem,
      readItemHeight: _readMeasuredItemHeight,
    );
  }

  RenderBox? _resolveMeasuredItem(RenderObject target) {
    RenderObject? node = target;
    while (node != null && !identical(node, this)) {
      if (node is _RenderMeasureExtent) return node;
      node = node.parent;
    }
    return null;
  }

  double? _readMeasuredItemHeight(RenderBox item) =>
      item is _RenderMeasureExtent ? item.laidOutHeight : null;

  ({double reverseExtent, double forwardExtent}) _measureSplitExtents() {
    var reverseExtent = 0.0;
    var forwardExtent = 0.0;
    var passedCenter = false;
    var child = firstChild;
    while (child != null) {
      if (identical(child, center)) {
        passedCenter = true;
      }
      final extent = child.geometry?.scrollExtent ?? 0.0;
      if (passedCenter) {
        forwardExtent += extent;
      } else {
        reverseExtent += extent;
      }
      child = childAfter(child);
    }
    return (reverseExtent: reverseExtent, forwardExtent: forwardExtent);
  }

  @override
  void performLayout() {
    super.performLayout();
    if (axisDirection != AxisDirection.up || anchor != 0.0 || center == null) {
      return;
    }
    var split = _measureSplitExtents();
    var totalExtent = split.reverseExtent + split.forwardExtent;
    final viewportExtent = size.height;

    if (totalExtent < viewportExtent) {
      final locked = -split.reverseExtent;
      if ((offset.pixels - locked).abs() > precisionErrorTolerance) {
        offset.correctBy(locked - offset.pixels);
        super.performLayout();
        split = _measureSplitExtents();
        totalExtent = split.reverseExtent + split.forwardExtent;
      }
      if (totalExtent < viewportExtent) {
        final finalLocked = -split.reverseExtent;
        offset.applyContentDimensions(finalLocked, finalLocked);
        final shortfall = viewportExtent - totalExtent;
        var child = firstChild;
        while (child != null) {
          final pd = child.parentData! as SliverPhysicalParentData;
          pd.paintOffset = Offset(
            pd.paintOffset.dx,
            pd.paintOffset.dy - shortfall,
          );
          child = childAfter(child);
        }
        return;
      }
    }

    if (split.forwardExtent < viewportExtent) {
      final minExt = -split.reverseExtent;
      final trueMax = split.forwardExtent - viewportExtent;
      if (minExt <= trueMax) {
        final accepted = offset.applyContentDimensions(minExt, trueMax);
        if (!accepted) {
          super.performLayout();
          final nextSplit = _measureSplitExtents();
          final nextMin = -nextSplit.reverseExtent;
          final nextMax = nextSplit.forwardExtent - viewportExtent;
          if (nextSplit.forwardExtent < viewportExtent && nextMin <= nextMax) {
            offset.applyContentDimensions(nextMin, nextMax);
          }
        }
      }
    }

    // Hold the anchored item's top edge still by keeping
    // `pixels - itemHeight` constant. Inside the forward sliver the item's
    // layout offset is unaffected by items above it, so this stays exact even
    // while those items are still estimated and materialize at real heights.
    final anchorCtrl = _anchorController;
    final anchoredItem = anchorCtrl?.item;
    final targetK = anchorCtrl?.targetPixelsMinusHeight;
    if (anchoredItem != null && targetK != null && anchoredItem.attached) {
      final itemHeight = anchorCtrl!.readItemHeight?.call(anchoredItem);
      final minExt = -split.reverseExtent;
      final maxExt = split.forwardExtent - viewportExtent;
      if (itemHeight != null && minExt <= maxExt) {
        final clampedTarget = (targetK + itemHeight).clamp(minExt, maxExt);
        final delta = clampedTarget - offset.pixels;
        if (delta.abs() > 0.01) {
          offset.correctBy(delta);
          super.performLayout();
          final nextSplit = _measureSplitExtents();
          final nextMin = -nextSplit.reverseExtent;
          final nextMax = nextSplit.forwardExtent - viewportExtent;
          if (nextSplit.forwardExtent < viewportExtent && nextMin <= nextMax) {
            offset.applyContentDimensions(nextMin, nextMax);
          }
        }
      }
    }
  }
}

class _CachingSliverChildBuilderDelegate extends SliverChildBuilderDelegate {
  final int? Function(int index) sortKeyAt;
  final Map<int, double> measuredExtents;
  final double defaultItemExtent;

  _CachingSliverChildBuilderDelegate(
    super.builder, {
    required super.childCount,
    required this.sortKeyAt,
    required this.measuredExtents,
    required this.defaultItemExtent,
  });

  @override
  double? estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) {
    final count = childCount ?? 0;
    if (count == 0 || lastIndex >= count - 1) return trailingScrollOffset;
    var remaining = 0.0;
    for (var i = lastIndex + 1; i < count; i++) {
      final key = sortKeyAt(i);
      remaining +=
          (key != null ? measuredExtents[key] : null) ?? defaultItemExtent;
    }
    return trailingScrollOffset + remaining;
  }
}

class _MeasureExtent extends SingleChildRenderObjectWidget {
  final int sortKey;
  final Map<int, double> cache;

  const _MeasureExtent({
    required this.sortKey,
    required this.cache,
    required super.child,
  });

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureExtent(sortKey: sortKey, cache: cache);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMeasureExtent renderObject,
  ) {
    renderObject
      ..sortKey = sortKey
      ..cache = cache;
  }
}

class _RenderMeasureExtent extends RenderProxyBox {
  int sortKey;
  Map<int, double> cache;
  double? laidOutHeight;

  _RenderMeasureExtent({required this.sortKey, required this.cache});

  @override
  void performLayout() {
    super.performLayout();
    if (hasSize) {
      laidOutHeight = size.height;
      if (size.height > 0) {
        cache[sortKey] = size.height;
      }
    }
  }
}

class _VirtualConversationScrollbar extends StatefulWidget {
  const _VirtualConversationScrollbar({
    required this.slotId,
    required this.controller,
    required this.remainingOlderCount,
    required this.estimatedItemExtent,
    required this.visible,
    required this.rightInset,
    this.onUserDrag,
    required this.onDraggedNearTop,
    required this.child,
  });

  final String slotId;
  final ScrollController controller;
  final int remainingOlderCount;
  final double estimatedItemExtent;
  final bool visible;
  final double rightInset;
  final VoidCallback? onUserDrag;
  final ValueChanged<ScrollMetrics> onDraggedNearTop;
  final Widget child;

  @override
  State<_VirtualConversationScrollbar> createState() =>
      _VirtualConversationScrollbarState();
}

class _VirtualConversationScrollbarState
    extends State<_VirtualConversationScrollbar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade;
  final FocusNode _focusNode = FocusNode(
    skipTraversal: true,
    debugLabel: 'conversationScrollbar',
  );
  Timer? _hideTimer;
  bool _hovered = false;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _fade = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
      value: 0.0,
    );
    widget.controller.addListener(_onControllerTick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _fade.duration = FocusableInteractiveControl.transitionDuration(
      context,
      normal: const Duration(milliseconds: 180),
    );
  }

  @override
  void didUpdateWidget(covariant _VirtualConversationScrollbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerTick);
      widget.controller.addListener(_onControllerTick);
    }
    if (oldWidget.remainingOlderCount != widget.remainingOlderCount &&
        mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    widget.controller.removeListener(_onControllerTick);
    _focusNode.dispose();
    _fade.dispose();
    super.dispose();
  }

  void _onControllerTick() {
    if (!mounted) return;
    setState(() {});
  }

  void _pingVisibility() {
    _hideTimer?.cancel();
    if (_fade.value < 1.0) {
      _fade.forward();
    }
    if (!_hovered && !_dragging) {
      _hideTimer = Timer(const Duration(milliseconds: 800), () {
        if (mounted && !_hovered && !_dragging) {
          _fade.reverse();
        }
      });
    }
  }

  void _handleTrackTapUp(
    TapUpDetails details,
    double thumbLength,
    double traversable,
    double thumbTop,
    ({
      double virtualMinExtent,
      double virtualMaxExtent,
      double thumbFractionOffset,
      double thumbExtentFraction,
      bool scrollable,
    })
    geo,
  ) {
    if (!widget.controller.hasClients || traversable <= 0) return;
    widget.onUserDrag?.call();
    final position = widget.controller.positions.last;
    if (!position.hasContentDimensions) return;
    final range = geo.virtualMaxExtent - geo.virtualMinExtent;
    if (range <= 0) return;

    final tapY = details.localPosition.dy;
    final targetThumbTop = (tapY - thumbLength / 2).clamp(0.0, traversable);
    final targetFraction = (targetThumbTop / traversable).clamp(0.0, 1.0);
    // In reverse: true, fraction 0.0 is visual top (virtualMaxExtent) and
    // 1.0 is visual bottom (virtualMinExtent).
    final targetPixels = geo.virtualMaxExtent - targetFraction * range;
    final oldPixels = position.pixels;
    final nextPixels = targetPixels.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    position.jumpTo(nextPixels);
    _pingVisibility();
    if (nextPixels > oldPixels || tapY <= thumbTop || targetFraction <= 0.15) {
      widget.onDraggedNearTop(position);
    }
  }

  void _handleDragUpdate(
    DragUpdateDetails details,
    double traversable,
    ({
      double virtualMinExtent,
      double virtualMaxExtent,
      double thumbFractionOffset,
      double thumbExtentFraction,
      bool scrollable,
    })
    geo,
  ) {
    if (!widget.controller.hasClients || traversable <= 0) return;
    widget.onUserDrag?.call();
    final position = widget.controller.positions.last;
    if (!position.hasContentDimensions) return;
    final range = geo.virtualMaxExtent - geo.virtualMinExtent;
    if (range <= 0) return;
    // In reverse: true, dragging thumb downward (dy > 0) moves toward minScrollExtent.
    final deltaPixels = -(details.delta.dy / traversable) * range;
    final nextPixels = (position.pixels + deltaPixels).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    position.jumpTo(nextPixels);
    if (details.delta.dy < 0) {
      widget.onDraggedNearTop(position);
    }
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) {
          if (notification is ScrollUpdateNotification ||
              notification is OverscrollNotification) {
            _pingVisibility();
          } else if (notification is ScrollMetricsNotification) {
            if (mounted) setState(() {});
          }
        }
        return false;
      },
      child: Stack(
        children: [
          widget.child,
          if (widget.visible)
            Positioned(
              top: 4,
              bottom: 4,
              right: widget.rightInset,
              width: AppVisualTokens.minTargetSize,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (!widget.controller.hasClients) {
                    return const SizedBox.shrink();
                  }
                  final position = widget.controller.positions.last;
                  if (!position.hasContentDimensions) {
                    return const SizedBox.shrink();
                  }
                  final geo = computeVirtualScrollbarGeometry(
                    minScrollExtent: position.minScrollExtent,
                    maxScrollExtent: position.maxScrollExtent,
                    pixels: position.pixels,
                    viewportDimension: position.viewportDimension,
                    remainingOlderCount: widget.remainingOlderCount,
                    estimatedItemExtent: widget.estimatedItemExtent,
                  );
                  if (!geo.scrollable) return const SizedBox.shrink();

                  final trackLength = constraints.maxHeight;
                  final thumbLength = math
                      .max(28.0, trackLength * geo.thumbExtentFraction)
                      .clamp(0.0, trackLength);
                  final traversable = math.max(0.0, trackLength - thumbLength);
                  final thumbTop = traversable * geo.thumbFractionOffset;

                  return FocusableInteractiveControl(
                    key: ValueKey<String>(
                      'conversation.scrollbar.${widget.slotId}',
                    ),
                    focusNode: _focusNode,
                    button: false,
                    semanticLabel: '对话滚动条',
                    semanticHint: '点击轨道或拖动以滚动对话',
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radius2xs,
                    ),
                    onTap: null,
                    onTapUp: (details) => _handleTrackTapUp(
                      details,
                      thumbLength,
                      traversable,
                      thumbTop,
                      geo,
                    ),
                    onVerticalDragStart: (_) {
                      if (!_dragging) {
                        setState(() => _dragging = true);
                      }
                      _pingVisibility();
                    },
                    onVerticalDragUpdate: (details) =>
                        _handleDragUpdate(details, traversable, geo),
                    onVerticalDragEnd: (_) {
                      if (_dragging) {
                        setState(() => _dragging = false);
                      }
                      _pingVisibility();
                    },
                    onVerticalDragCancel: () {
                      if (_dragging) {
                        setState(() => _dragging = false);
                      }
                      _pingVisibility();
                    },
                    onHoverChanged: (hovered) {
                      _hovered = hovered;
                      _pingVisibility();
                    },
                    builder: (context, hovered, focused) {
                      final active = hovered || focused || _dragging;
                      final thumbWidth = active ? 8.0 : 6.0;
                      return FadeTransition(
                        opacity: _fade,
                        child: SizedBox(
                          width: AppVisualTokens.minTargetSize,
                          height: trackLength,
                          child: Stack(
                            children: [
                              Positioned(
                                top: thumbTop,
                                right: 2,
                                width: thumbWidth,
                                height: thumbLength,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: virtualScrollbarThumbColorFor(
                                      context.visualTokens,
                                      active: active,
                                    ),
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radius2xs,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _OlderHistoryBanner extends StatelessWidget {
  const _OlderHistoryBanner({required this.loading, this.onTap});

  final bool loading;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return SizedBox(
      height: 36,
      child: Center(
        child: loading
            ? AsyncLoadingIndicator(
                key: const Key('shell.conversation.loadingOlder'),
                label: '正在加载更早会话…',
                size: SaSpinnerSize.sm,
                dimension: 14,
                showLabel: true,
                labelStyle: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              )
            : SaButton.custom(
                key: const Key('shell.conversation.loadOlderButton'),
                variant: SaButtonVariant.ghost,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: onTap,
                child: Text(
                  '向上滚动或点击加载更早会话',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ),
      ),
    );
  }
}
