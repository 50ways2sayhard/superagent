import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/chat_scroll_constants.dart';
import '../../../core/widgets/persistent_scroll_controller.dart';

/// Narrow snapshot describing a conversation slot's readiness and incremental
/// activity, decoupling [ChatScrollCoordinator] from concrete BLoC types.
class ChatSlotState {
  final String? slotId;
  final bool dataReady;
  final String? resetSlotId;
  final bool contentChanged;
  final bool isSending;
  final bool sendErrorAppeared;
  final int backgroundNonPersonAdded;
  final bool personMessageArrived;

  const ChatSlotState({
    required this.slotId,
    this.dataReady = true,
    this.resetSlotId,
    this.contentChanged = false,
    this.isSending = false,
    this.sendErrorAppeared = false,
    this.backgroundNonPersonAdded = 0,
    this.personMessageArrived = false,
  });
}

/// Describes a target message already present in a loaded virtualized list
/// (possibly scrolled outside the mounted sliver viewport).
typedef LoadedJumpTarget = ({
  int index,
  int totalCount,
  String? Function(int index) targetIdAt,
});

/// Persisted pagination anchor for a reverse-anchored conversation slot.
///
/// Items with `sortKey <= anchorSortKey` live in the upward `_centerKey` sliver;
/// items arriving after the anchor (`sortKey > anchorSortKey`) live in the
/// downward reverse sliver so background arrivals never displace a reading user.
class ChatPaginationAnchor {
  final int anchorSortKey;
  final int? ticketVisibleStart;

  const ChatPaginationAnchor({
    required this.anchorSortKey,
    this.ticketVisibleStart,
  });

  ChatPaginationAnchor copyWith({int? anchorSortKey, int? ticketVisibleStart}) {
    return ChatPaginationAnchor(
      anchorSortKey: anchorSortKey ?? this.anchorSortKey,
      ticketVisibleStart: ticketVisibleStart ?? this.ticketVisibleStart,
    );
  }
}

/// Coordinates per-slot scroll controllers, height caches, auto-scroll-on-send,
/// pagination anchors, unread notification pills, and message jump/highlight
/// state across conversation surfaces.
class ChatScrollCoordinator extends ChangeNotifier {
  final Map<String, BuildContext> _mountedTargets = {};
  final Map<String, PersistentScrollController> _scrollControllers = {};
  final Map<String, ChatPaginationAnchor> _paginationAnchors = {};
  final Map<String, ({double width, Map<int, double> extents})>
  _measuredExtentsBySlot = {};
  final ValueNotifier<String?> _highlightedMessageKey = ValueNotifier<String?>(
    null,
  );
  Timer? _highlightTimer;
  String? _pendingInitialBottomSlot;
  bool _pendingScrollToBottom = false;
  bool _isScrollingToBottom = false;
  int _scrollToBottomEpoch = 0;
  int _jumpEpoch = 0;
  String? _activeChatSlotId;
  bool _awayFromBottom = false;
  bool _hasUnreadBelow = false;
  int _unreadNewCount = 0;
  bool _unreadCheckScheduled = false;
  int _pendingUnreadCheckCount = 0;
  String? _pendingUnreadCheckSlotId;
  bool _disposed = false;

  String? get highlightedMessageKey => _highlightedMessageKey.value;
  ValueListenable<String?> get highlightedMessageKeyListenable =>
      _highlightedMessageKey;
  bool get showScrollToBottom => _awayFromBottom || _unreadNewCount > 0;
  bool get hasUnreadBelow => _hasUnreadBelow || _unreadNewCount > 0;
  int get unreadNewCount => _unreadNewCount;

  /// Distance from the visual bottom edge in reverse-anchored coordinates.
  static double distanceToBottom(ScrollMetrics m) =>
      m.pixels - m.minScrollExtent;

  /// True when the viewport fits on screen or is within [ChatScrollConstants.atBottomTolerance]
  /// of the visual bottom.
  static bool isAtBottom(ScrollMetrics m) =>
      m.maxScrollExtent <= m.minScrollExtent ||
      distanceToBottom(m) <= ChatScrollConstants.atBottomTolerance;

  PersistentScrollController controllerFor(String slotId) {
    return _scrollControllers.putIfAbsent(
      slotId,
      () => PersistentScrollController(
        storageId: slotId,
        debugLabel: slotId,
        reverseAnchored: true,
        defaultPinnedToBottom: true,
      ),
    );
  }

  /// Returns a per-slot measured-extents map that survives tab/section switches
  /// and automatically invalidates when the viewport width changes.
  Map<int, double> measuredExtentsFor(String slotId, double layoutWidth) {
    final existing = _measuredExtentsBySlot[slotId];
    if (existing != null && (existing.width - layoutWidth).abs() <= 1.0) {
      return existing.extents;
    }
    final fresh = <int, double>{};
    _measuredExtentsBySlot[slotId] = (width: layoutWidth, extents: fresh);
    return fresh;
  }

  void registerTarget(String targetId, BuildContext context) {
    _mountedTargets[targetId] = context;
  }

  void unregisterTarget(String targetId, BuildContext context) {
    if (identical(_mountedTargets[targetId], context)) {
      _mountedTargets.remove(targetId);
    }
  }

  BuildContext? _targetContext(String targetId) {
    final ctx = _mountedTargets[targetId];
    if (ctx == null || !ctx.mounted) return null;
    return ctx;
  }

  Widget wrapTarget(String targetId, Widget child) =>
      ScrollTargetAnchor(targetId: targetId, coordinator: this, child: child);

  ChatPaginationAnchor? paginationAnchorFor(
    BuildContext context,
    String slotId,
  ) {
    final cached = _paginationAnchors[slotId];
    if (cached != null) return cached;
    final stored = PageStorage.maybeOf(context)
        ?.readState(context, identifier: 'shell.scroll.anchor:$slotId');
    if (stored is ChatPaginationAnchor) {
      _paginationAnchors[slotId] = stored;
      return stored;
    }
    return null;
  }

  void setPaginationAnchor(
    BuildContext context,
    String slotId,
    ChatPaginationAnchor anchor,
  ) {
    _paginationAnchors[slotId] = anchor;
    PageStorage.maybeOf(
      context,
    )?.writeState(context, anchor, identifier: 'shell.scroll.anchor:$slotId');
  }

  void clearPaginationAnchor(BuildContext context, String slotId) {
    _paginationAnchors.remove(slotId);
    PageStorage.maybeOf(context)
        ?.writeState(context, null, identifier: 'shell.scroll.anchor:$slotId');
  }

  bool isSlotReadyForLoadMore(BuildContext context, String slotId) {
    return !_isScrollingToBottom &&
        _pendingInitialBottomSlot != slotId &&
        !_pendingScrollToBottom;
  }

  /// Reverse-anchored lists settle at the bottom on Frame 1 during layout,
  /// so no transient opacity mask is needed.
  bool isSlotVisuallySettled(BuildContext context, String slotId) => true;

  void _foldAnchorIfPinnedToBottom(BuildContext context, String slotId) {
    final controller = _scrollControllers[slotId];
    if (controller != null && controller.isPinnedToBottom) {
      clearPaginationAnchor(context, slotId);
    }
  }

  void scheduleInitialPlacement({
    required BuildContext Function() getContext,
    required bool Function() isMounted,
    required String? slotId,
    bool Function()? isDataReady,
  }) {
    _activeChatSlotId = slotId;
    if (slotId != null && isDataReady != null && !isDataReady()) {
      _pendingInitialBottomSlot = slotId;
    }
  }

  /// Syncs scroll placement and post-send auto-scroll across [ChatSlotState]
  /// transitions. Returns true when the active chat slot changed (e.g.
  /// switching tickets).
  bool syncSlot(
    BuildContext context, {
    required ChatSlotState prev,
    required ChatSlotState next,
    required bool Function() isMounted,
  }) {
    if (next.resetSlotId case final resetSlot?) {
      clearPaginationAnchor(context, resetSlot);
      _scrollControllers[resetSlot]?.resetToBottom(context);
      if (_pendingInitialBottomSlot == resetSlot) {
        _pendingInitialBottomSlot = null;
      }
    }
    final prevSlot = prev.slotId;
    final nextSlot = next.slotId;
    _activeChatSlotId = nextSlot;
    if (prevSlot != null && nextSlot == null) {
      _foldAnchorIfPinnedToBottom(context, prevSlot);
      cancelAutoScroll(context, notify: false);
      return false;
    }
    if (prevSlot != nextSlot) {
      if (prevSlot != null) {
        _foldAnchorIfPinnedToBottom(context, prevSlot);
      }
      _pendingInitialBottomSlot = null;
      _awayFromBottom = false;
      _hasUnreadBelow = false;
      _unreadNewCount = 0;
      _pendingUnreadCheckCount = 0;
      _pendingUnreadCheckSlotId = null;
      if (nextSlot != null) {
        _foldAnchorIfPinnedToBottom(context, nextSlot);
        if (!next.dataReady) {
          _pendingInitialBottomSlot = nextSlot;
        }
      }
    } else if (_pendingInitialBottomSlot != null &&
        _pendingInitialBottomSlot == nextSlot &&
        next.dataReady) {
      _pendingInitialBottomSlot = null;
    }

    if (!_pendingScrollToBottom) {
      if (nextSlot != null &&
          prevSlot == nextSlot &&
          next.contentChanged &&
          _pendingInitialBottomSlot == null) {
        if (next.backgroundNonPersonAdded > 0) {
          // Never yank the user's viewport away when background tasks reply in
          // main session. Only surface the "有 N 条新通知 ↓" pill once post-layout
          // scroll metrics confirm the new item(s) actually extend below the
          // visible viewport (never on a short chat where the new message is
          // already completely on screen).
          _scheduleUnreadBackgroundCheck(
            slotId: nextSlot,
            addedCount: next.backgroundNonPersonAdded,
            isMounted: isMounted,
          );
          return prevSlot != nextSlot;
        }
        if (next.personMessageArrived) {
          final hadUnread = _unreadNewCount > 0 || _hasUnreadBelow;
          _unreadNewCount = 0;
          _hasUnreadBelow = false;
          _pendingUnreadCheckCount = 0;
          _pendingUnreadCheckSlotId = null;
          if (hadUnread) {
            _notifyAfterFrame();
          }
        }
        if (next.personMessageArrived ||
            (_isNearBottom(nextSlot) && _unreadNewCount == 0)) {
          if (_awayFromBottom) {
            _awayFromBottom = false;
            _notifyAfterFrame();
          }
          _scheduleScrollToBottom(isMounted: isMounted, animate: false);
        } else if (_awayFromBottom) {
          _hasUnreadBelow = true;
          _notifyAfterFrame();
        }
      }
      return prevSlot != nextSlot;
    }
    final sendFinished = prev.isSending && !next.isSending;
    if (next.contentChanged || sendFinished) {
      if (sendFinished || (!next.isSending && next.contentChanged)) {
        _pendingScrollToBottom = false;
      }
      _scheduleScrollToBottom(
        isMounted: isMounted,
        animate: nextSlot == null || !_isNearBottom(nextSlot),
      );
    } else if (next.sendErrorAppeared && !next.isSending) {
      _pendingScrollToBottom = false;
    }
    return prevSlot != nextSlot;
  }

  bool _isNearBottom(String slotId) {
    final controller = _scrollControllers[slotId];
    if (controller == null || !controller.hasClients) return false;
    final position = controller.positions.last;
    if (!position.hasContentDimensions) return false;
    return isAtBottom(position);
  }

  void cancelAutoScroll(
    BuildContext context, {
    bool markSlotInitialized = false,
    bool notify = true,
  }) {
    _pendingScrollToBottom = false;
    _isScrollingToBottom = false;
    _pendingInitialBottomSlot = null;
    _scrollToBottomEpoch++;
    _jumpEpoch++;
  }

  bool handleUserScroll(
    BuildContext context,
    UserScrollNotification notification,
  ) {
    if (notification.depth == 0 &&
        notification.direction != ScrollDirection.idle) {
      cancelAutoScroll(context, markSlotInitialized: true);
    }
    return false;
  }

  void _scheduleUnreadBackgroundCheck({
    required String slotId,
    required int addedCount,
    required bool Function() isMounted,
  }) {
    if (_pendingUnreadCheckSlotId != slotId) {
      _pendingUnreadCheckSlotId = slotId;
      _pendingUnreadCheckCount = 0;
    }
    _pendingUnreadCheckCount += addedCount;
    if (_unreadCheckScheduled) return;
    _unreadCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _unreadCheckScheduled = false;
      final pendingCount = _pendingUnreadCheckCount;
      final pendingSlot = _pendingUnreadCheckSlotId;
      _pendingUnreadCheckCount = 0;
      _pendingUnreadCheckSlotId = null;
      if (_disposed || !isMounted() || pendingCount <= 0) return;
      if (pendingSlot == null || pendingSlot != _activeChatSlotId) return;
      final controller = _scrollControllers[pendingSlot];
      if (controller == null || !controller.hasClients) return;
      final position = controller.positions.last;
      if (!position.hasContentDimensions) return;
      final hasOverflow = position.maxScrollExtent > position.minScrollExtent;
      final distance = distanceToBottom(position);
      if (!hasOverflow || distance <= ChatScrollConstants.atBottomTolerance) {
        if (_unreadNewCount > 0 || _hasUnreadBelow) {
          _unreadNewCount = 0;
          _hasUnreadBelow = false;
          notifyListeners();
        }
        return;
      }
      _unreadNewCount += pendingCount;
      _hasUnreadBelow = true;
      notifyListeners();
    });
  }

  void _notifyAfterFrame() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) notifyListeners();
      });
    } else {
      if (!_disposed) notifyListeners();
    }
  }

  bool isActiveChatScrollMetrics(ScrollMetricsNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    final activeSlot = _activeChatSlotId;
    if (activeSlot == null) return false;
    final activeController = _scrollControllers[activeSlot];
    if (activeController == null) return false;
    final scrollable = Scrollable.maybeOf(notification.context);
    return scrollable != null &&
        identical(scrollable.widget.controller, activeController);
  }

  void _applyScrollMetrics(
    ScrollMetrics m, {
    required bool allowClearWhenNearBottom,
  }) {
    final distance = distanceToBottom(m);
    final hasOverflow = m.maxScrollExtent > m.minScrollExtent;
    final away =
        !_isScrollingToBottom &&
        !_pendingScrollToBottom &&
        hasOverflow &&
        distance > ChatScrollConstants.showScrollToBottomThreshold;
    final nearBottom =
        !hasOverflow || distance <= ChatScrollConstants.atBottomTolerance;
    final clearUnread =
        ((allowClearWhenNearBottom && nearBottom) || !hasOverflow) &&
        (_hasUnreadBelow || _unreadNewCount > 0);
    if (away != _awayFromBottom || clearUnread) {
      _awayFromBottom = away;
      if (clearUnread) {
        _hasUnreadBelow = false;
        _unreadNewCount = 0;
      }
      _notifyAfterFrame();
    }
  }

  bool handleScrollNotification(
    BuildContext context,
    ScrollNotification notification,
  ) {
    if (notification.depth != 0) return false;
    final isScrollMotion =
        notification is ScrollUpdateNotification ||
        notification is ScrollEndNotification;
    _applyScrollMetrics(
      notification.metrics,
      allowClearWhenNearBottom: isScrollMotion,
    );
    return false;
  }

  bool handleScrollMetricsNotification(ScrollMetricsNotification notification) {
    if (!isActiveChatScrollMetrics(notification)) return false;
    _applyScrollMetrics(notification.metrics, allowClearWhenNearBottom: true);
    return false;
  }

  void scrollToBottomNow({required bool Function() isMounted}) {
    _awayFromBottom = false;
    _hasUnreadBelow = false;
    _unreadNewCount = 0;
    _pendingUnreadCheckCount = 0;
    _pendingUnreadCheckSlotId = null;
    if (!_disposed) notifyListeners();
    _scheduleScrollToBottom(isMounted: isMounted, animate: true);
  }

  void onMessageSent(
    BuildContext context, {
    required bool Function() isMounted,
  }) {
    final activeSlot = _activeChatSlotId;
    final shouldAnimate = activeSlot == null || !_isNearBottom(activeSlot);
    _pendingInitialBottomSlot = null;
    _pendingScrollToBottom = true;
    _awayFromBottom = false;
    _hasUnreadBelow = false;
    _unreadNewCount = 0;
    _pendingUnreadCheckCount = 0;
    _pendingUnreadCheckSlotId = null;
    _scheduleScrollToBottom(isMounted: isMounted, animate: shouldAnimate);
  }

  /// Activates an independent chat slot (plan conversation / task dialog)
  /// without going through the workbench [didUpdate] path.
  void bindStandaloneSlot(
    BuildContext context, {
    required String slotId,
    required bool Function() isMounted,
    bool dataReady = true,
  }) {
    final prevSlot = _activeChatSlotId;
    _activeChatSlotId = slotId;
    if (prevSlot == slotId) {
      if (dataReady && _pendingInitialBottomSlot == slotId) {
        _pendingInitialBottomSlot = null;
      }
      return;
    }
    if (prevSlot != null) {
      _foldAnchorIfPinnedToBottom(context, prevSlot);
    }
    _pendingInitialBottomSlot = dataReady ? null : slotId;
    _awayFromBottom = false;
    _hasUnreadBelow = false;
    _unreadNewCount = 0;
    _pendingUnreadCheckCount = 0;
    _pendingUnreadCheckSlotId = null;
    _foldAnchorIfPinnedToBottom(context, slotId);
  }

  /// Mirrors the near-bottom / unread behavior of [didUpdate] for standalone
  /// conversation lists whose content is a simple chronological item count.
  void noteStandaloneContentChanged({
    required String slotId,
    required int previousCount,
    required int nextCount,
    required bool Function() isMounted,
    bool forceFollow = false,
  }) {
    if (_activeChatSlotId != slotId || nextCount <= previousCount) return;
    noteStandaloneActivityChanged(
      slotId: slotId,
      isMounted: isMounted,
      forceFollow: forceFollow,
    );
  }

  /// Follows live activity / footer changes for standalone conversation lists
  /// without requiring a monotonically increasing integer count.
  void noteStandaloneActivityChanged({
    required String slotId,
    required bool Function() isMounted,
    bool forceFollow = false,
  }) {
    if (_activeChatSlotId != slotId) return;
    if (forceFollow || _pendingScrollToBottom) {
      _pendingScrollToBottom = false;
      _awayFromBottom = false;
      _hasUnreadBelow = false;
      _unreadNewCount = 0;
      _pendingUnreadCheckCount = 0;
      _pendingUnreadCheckSlotId = null;
      _scheduleScrollToBottom(isMounted: isMounted);
      return;
    }
    if (_isNearBottom(slotId) && _unreadNewCount == 0) {
      _scheduleScrollToBottom(isMounted: isMounted, animate: false);
    } else if (_awayFromBottom) {
      _hasUnreadBelow = true;
      _notifyAfterFrame();
    }
  }

  void _highlightAndScrollTarget(String targetId, BuildContext targetContext) {
    unawaited(
      Scrollable.ensureVisible(
        targetContext,
        duration: ChatScrollConstants.jumpEnsureVisibleDuration,
        curve: Curves.easeOutCubic,
        alignment: ChatScrollConstants.jumpTargetAlignment,
      ),
    );
    _highlightTimer?.cancel();
    if (!_disposed) {
      _highlightedMessageKey.value = targetId;
    }
    _highlightTimer = Timer(ChatScrollConstants.highlightDuration, () {
      if (_disposed) return;
      _highlightedMessageKey.value = null;
    });
  }

  void jumpToMessage(
    BuildContext context,
    String targetId, {
    bool Function()? isMounted,
    String? slotId,
    LoadedJumpTarget? Function(String targetId)? resolveLoadedTarget,
    Future<bool> Function()? loadOlderBatch,
  }) {
    cancelAutoScroll(context, markSlotInitialized: true);
    final mountedCheck = isMounted ?? () => context.mounted;
    final targetContext = _targetContext(targetId);
    if (targetContext != null) {
      _highlightAndScrollTarget(targetId, targetContext);
      return;
    }
    final resolvedSlotId = slotId ?? _activeChatSlotId;
    final loaded = resolveLoadedTarget?.call(targetId);
    if (loaded != null && resolveLoadedTarget != null) {
      final toast = ActionToastScope.maybeOf(context);
      unawaited(
        _seekAndHighlightLoadedTarget(
          targetId,
          slotId: resolvedSlotId,
          resolveLoadedTarget: resolveLoadedTarget,
          isMounted: mountedCheck,
          toast: toast,
        ),
      );
      return;
    }
    if (loadOlderBatch != null) {
      final toast = ActionToastScope.maybeOf(context);
      unawaited(
        _loadOlderUntilTarget(
          targetId,
          toast: toast,
          slotId: resolvedSlotId,
          resolveLoadedTarget: resolveLoadedTarget,
          isMounted: mountedCheck,
          loadOlderBatch: loadOlderBatch,
        ),
      );
      return;
    }
    ActionToastScope.maybeOf(context)?.showInfo('未在当前记录中找到被引用的消息');
  }

  Future<void> _waitForNextFrame() async {
    final frameDone = Completer<void>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!frameDone.isCompleted) frameDone.complete();
    });
    WidgetsBinding.instance.scheduleFrame();
    await frameDone.future;
  }

  Future<void> _seekAndHighlightLoadedTarget(
    String targetId, {
    required String? slotId,
    required LoadedJumpTarget? Function(String targetId) resolveLoadedTarget,
    required bool Function() isMounted,
    required ActionToastController? toast,
  }) async {
    final epoch = ++_jumpEpoch;
    final controller = slotId != null ? _scrollControllers[slotId] : null;
    if (controller == null || !controller.hasClients) {
      if (!_disposed && isMounted() && epoch == _jumpEpoch) {
        toast?.showInfo('未在当前记录中找到被引用的消息');
      }
      return;
    }
    var position = controller.positions.last;
    if (!position.hasContentDimensions) {
      await _waitForNextFrame();
      if (_disposed || !isMounted() || epoch != _jumpEpoch) return;
      if (!controller.hasClients) return;
      position = controller.positions.last;
      if (!position.hasContentDimensions) return;
    }

    var loaded = resolveLoadedTarget(targetId);
    if (loaded == null) {
      if (!_disposed && isMounted() && epoch == _jumpEpoch) {
        toast?.showInfo('未在当前记录中找到被引用的消息');
      }
      return;
    }

    // In reverse: true coordinates, minScrollExtent is newest (totalCount - 1)
    // and maxScrollExtent is oldest (index 0).
    var low = position.minScrollExtent;
    var high = position.maxScrollExtent;
    final initialFrac = loaded.totalCount <= 1
        ? 0.0
        : ((loaded.totalCount - 1 - loaded.index) / (loaded.totalCount - 1))
              .clamp(0.0, 1.0);
    final initialPixels = (low + (high - low) * initialFrac).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    position.jumpTo(initialPixels);

    for (var pass = 0; pass < 18; pass++) {
      await _waitForNextFrame();
      if (_disposed || !isMounted() || epoch != _jumpEpoch) return;
      final ctx = _targetContext(targetId);
      if (ctx != null && ctx.mounted) {
        _highlightAndScrollTarget(targetId, ctx);
        return;
      }
      loaded = resolveLoadedTarget(targetId);
      if (loaded == null || !controller.hasClients) break;
      position = controller.positions.last;
      if (!position.hasContentDimensions) break;

      final minExt = position.minScrollExtent;
      final maxExt = position.maxScrollExtent;
      low = low.clamp(minExt, maxExt);
      high = high.clamp(minExt, maxExt);
      if (high < low) {
        low = minExt;
        high = maxExt;
      }

      int? minMountedIdx;
      int? maxMountedIdx;
      for (var i = 0; i < loaded.totalCount; i++) {
        final id = loaded.targetIdAt(i);
        if (id == null) continue;
        final c = _targetContext(id);
        if (c != null) {
          minMountedIdx ??= i;
          maxMountedIdx = i;
        }
      }

      double nextPixels;
      if (maxMountedIdx != null && maxMountedIdx < loaded.index) {
        // Target is NEWER (closer to minScrollExtent): decrease pixels.
        high = math.min(high, position.pixels);
        if (high <= low + 1.0) low = minExt;
        final span = high - low;
        nextPixels = span > position.viewportDimension
            ? low + span * 0.5
            : position.pixels - position.viewportDimension * 0.75;
      } else if (minMountedIdx != null && minMountedIdx > loaded.index) {
        // Target is OLDER (closer to maxScrollExtent): increase pixels.
        low = math.max(low, position.pixels);
        if (high <= low + 1.0) high = maxExt;
        final span = high - low;
        nextPixels = span > position.viewportDimension
            ? low + span * 0.5
            : position.pixels + position.viewportDimension * 0.75;
      } else {
        break;
      }

      final clamped = nextPixels.clamp(minExt, maxExt);
      if ((clamped - position.pixels).abs() < 1.0) break;
      position.jumpTo(clamped);
    }

    if (_disposed || !isMounted() || epoch != _jumpEpoch) return;
    final finalCtx = _targetContext(targetId);
    if (finalCtx != null && finalCtx.mounted) {
      _highlightAndScrollTarget(targetId, finalCtx);
      return;
    }
    toast?.showInfo('未在当前记录中找到被引用的消息');
  }

  Future<void> _loadOlderUntilTarget(
    String targetId, {
    required ActionToastController? toast,
    required String? slotId,
    required LoadedJumpTarget? Function(String targetId)? resolveLoadedTarget,
    required bool Function() isMounted,
    required Future<bool> Function() loadOlderBatch,
  }) async {
    for (var attempt = 0; attempt < 5; attempt++) {
      final loaded = await loadOlderBatch();
      if (_disposed || !isMounted()) return;
      await _waitForNextFrame();
      if (_disposed || !isMounted()) return;
      final targetContext = _targetContext(targetId);
      if (targetContext != null && targetContext.mounted) {
        _highlightAndScrollTarget(targetId, targetContext);
        return;
      }
      if (resolveLoadedTarget != null &&
          resolveLoadedTarget(targetId) != null) {
        await _seekAndHighlightLoadedTarget(
          targetId,
          slotId: slotId,
          resolveLoadedTarget: resolveLoadedTarget,
          isMounted: isMounted,
          toast: toast,
        );
        return;
      }
      if (!loaded) break;
    }
    if (!_disposed && isMounted()) {
      toast?.showInfo('未在当前记录中找到被引用的消息');
    }
  }

  void _scheduleScrollToBottom({
    required bool Function() isMounted,
    bool animate = true,
  }) {
    final epoch = ++_scrollToBottomEpoch;
    _isScrollingToBottom = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !isMounted() || epoch != _scrollToBottomEpoch) {
        if (epoch == _scrollToBottomEpoch) {
          _isScrollingToBottom = false;
        }
        return;
      }
      unawaited(
        _runScrollToBottom(
          isMounted: isMounted,
          epoch: epoch,
          animate: animate,
        ),
      );
    });
  }

  Future<void> _runScrollToBottom({
    required bool Function() isMounted,
    required int epoch,
    required bool animate,
  }) async {
    _isScrollingToBottom = true;
    try {
      for (var pass = 0; pass < 4; pass++) {
        if (_disposed || !isMounted() || epoch != _scrollToBottomEpoch) return;
        final slotId = _activeChatSlotId;
        if (slotId == null) return;
        final controller = _scrollControllers[slotId];
        if (controller == null || !controller.hasClients) return;
        final position = controller.positions.last;
        if (!position.hasContentDimensions) return;
        // In reverse: true coordinates, minScrollExtent is the visual bottom.
        final target = position.minScrollExtent;
        if ((position.pixels - target).abs() <= 1.0) return;
        if (animate && pass == 0) {
          try {
            await position.animateTo(
              target,
              duration: ChatScrollConstants.scrollToBottomDuration,
              curve: Curves.easeOutCubic,
            );
          } catch (_) {
            return;
          }
          if (_disposed || !isMounted() || epoch != _scrollToBottomEpoch) {
            return;
          }
          await _waitForNextFrame();
          continue;
        } else {
          position.jumpTo(target);
          if (_disposed || !isMounted() || epoch != _scrollToBottomEpoch) {
            return;
          }
        }
        await _waitForNextFrame();
      }
    } finally {
      if (epoch == _scrollToBottomEpoch) {
        _isScrollingToBottom = false;
        if (_awayFromBottom) {
          _awayFromBottom = false;
          _notifyAfterFrame();
        }
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _highlightTimer?.cancel();
    _highlightedMessageKey.dispose();
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    _scrollControllers.clear();
    _measuredExtentsBySlot.clear();
    _mountedTargets.clear();
    super.dispose();
  }
}

/// Registers a mounted conversation bubble's [BuildContext] with
/// [ChatScrollCoordinator] so jump-to-message can call
/// `Scrollable.ensureVisible` without attaching a [GlobalKey] to every bubble.
class ScrollTargetAnchor extends StatefulWidget {
  final String targetId;
  final ChatScrollCoordinator coordinator;
  final Widget child;

  const ScrollTargetAnchor({
    super.key,
    required this.targetId,
    required this.coordinator,
    required this.child,
  });

  @override
  State<ScrollTargetAnchor> createState() => _ScrollTargetAnchorState();
}

class _ScrollTargetAnchorState extends State<ScrollTargetAnchor> {
  @override
  void initState() {
    super.initState();
    widget.coordinator.registerTarget(widget.targetId, context);
  }

  @override
  void didUpdateWidget(covariant ScrollTargetAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coordinator != widget.coordinator ||
        oldWidget.targetId != widget.targetId) {
      oldWidget.coordinator.unregisterTarget(oldWidget.targetId, context);
      widget.coordinator.registerTarget(widget.targetId, context);
    }
  }

  @override
  void dispose() {
    widget.coordinator.unregisterTarget(widget.targetId, context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
