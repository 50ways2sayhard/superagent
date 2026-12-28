import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'chat_scroll_constants.dart';

/// Semantic scroll bookmark persisted per scroll slot.
class ChatScrollBookmark {
  final double pixels;
  final bool pinnedToBottom;

  const ChatScrollBookmark({
    required this.pixels,
    required this.pinnedToBottom,
  });

  @override
  bool operator ==(Object other) =>
      other is ChatScrollBookmark &&
      other.pixels == pixels &&
      other.pinnedToBottom == pinnedToBottom;

  @override
  int get hashCode => Object.hash(pixels, pinnedToBottom);
}

class PersistentScrollController extends ScrollController {
  final Object storageId;
  final bool reverseAnchored;
  final bool defaultPinnedToBottom;
  ChatScrollBookmark _bookmark;
  PageStorageBucket? _bucket;
  WeakReference<ScrollPosition>? _lastDetachedPosition;

  PersistentScrollController({
    required this.storageId,
    this.reverseAnchored = false,
    this.defaultPinnedToBottom = false,
    super.debugLabel,
  }) : _bookmark = ChatScrollBookmark(
         pixels: 0.0,
         pinnedToBottom: defaultPinnedToBottom,
       ),
       super(keepScrollOffset: false) {
    addListener(_recordOffset);
  }

  ChatScrollBookmark get bookmark => _bookmark;
  bool get isPinnedToBottom => _bookmark.pinnedToBottom;

  void resetToBottom(BuildContext? context) {
    final next = ChatScrollBookmark(pixels: 0.0, pinnedToBottom: true);
    _bookmark = next;
    final bucket = context != null ? PageStorage.maybeOf(context) : _bucket;
    if (context != null) {
      bucket?.writeState(context, next, identifier: storageId);
    }
  }

  ChatScrollBookmark _readBookmark(
    PageStorageBucket? bucket,
    BuildContext storageContext,
  ) {
    final stored = bucket?.readState(storageContext, identifier: storageId);
    if (stored is ChatScrollBookmark) {
      _bookmark = stored;
      return stored;
    }
    if (stored is double) {
      final migrated = ChatScrollBookmark(
        pixels: stored,
        pinnedToBottom:
            reverseAnchored && stored <= ChatScrollConstants.atBottomTolerance,
      );
      _bookmark = migrated;
      return migrated;
    }
    return _bookmark;
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    final storageContext = context.storageContext;
    final bucket = PageStorage.maybeOf(storageContext);
    _bucket = bucket;
    final restored = _readBookmark(bucket, storageContext);
    // Only preserve `oldPosition` when `ScrollableState._updatePosition`
    // detaches and immediately recreates on the same controller while a scroll
    // or animation (e.g. `Scrollable.ensureVisible`) is actively in flight.
    // Otherwise pass `null` so switching slots or collapsing a scrolled list
    // never carries over stale pixels or ballistic motion.
    final lastDetached = _lastDetachedPosition?.target;
    final sameControllerPosition =
        oldPosition != null &&
            identical(oldPosition, lastDetached) &&
            oldPosition.isScrollingNotifier.value
        ? oldPosition
        : null;
    _lastDetachedPosition = null;
    return _PersistentScrollPosition(
      physics: physics,
      context: context,
      initialPixels: restored.pixels,
      reverseAnchored: reverseAnchored,
      initialPinnedToBottom: reverseAnchored && restored.pinnedToBottom,
      keepScrollOffset: false,
      oldPosition: sameControllerPosition,
      debugLabel: debugLabel,
    );
  }

  @override
  void detach(ScrollPosition position) {
    _recordFrom(position);
    _lastDetachedPosition = WeakReference<ScrollPosition>(position);
    scheduleMicrotask(() {
      if (identical(_lastDetachedPosition?.target, position)) {
        _lastDetachedPosition = null;
      }
    });
    super.detach(position);
  }

  @override
  void dispose() {
    _lastDetachedPosition = null;
    removeListener(_recordOffset);
    super.dispose();
  }

  void _recordOffset() {
    if (positions.isEmpty) return;
    _recordFrom(positions.last);
  }

  void _recordFrom(ScrollPosition position) {
    if (!position.hasPixels || !position.hasContentDimensions) return;
    final clampedPixels = position.pixels.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final pinned = reverseAnchored
        ? (position.maxScrollExtent <= position.minScrollExtent ||
              (clampedPixels - position.minScrollExtent) <=
                  ChatScrollConstants.atBottomTolerance)
        : false;
    final next = ChatScrollBookmark(
      pixels: clampedPixels,
      pinnedToBottom: pinned,
    );
    _bookmark = next;
    _bucket?.writeState(
      position.context.storageContext,
      next,
      identifier: storageId,
    );
  }
}

class _PersistentScrollPosition extends ScrollPositionWithSingleContext {
  final bool reverseAnchored;
  bool _pendingInitialSnapToBottom;

  _PersistentScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    required this.reverseAnchored,
    required bool initialPinnedToBottom,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  }) : _pendingInitialSnapToBottom = initialPinnedToBottom;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (!hasContentDimensions && hasPixels) {
      if (reverseAnchored && _pendingInitialSnapToBottom) {
        _pendingInitialSnapToBottom = false;
        if (pixels != minScrollExtent) {
          correctPixels(minScrollExtent);
          return false;
        }
      } else if (pixels < minScrollExtent || pixels > maxScrollExtent) {
        // Silently clamp out-of-range restored pixels before first-frame
        // `applyNewDimensions() -> goBallistic(0.0)` so macOS BouncingScrollPhysics
        // never triggers a rubber-band bounce on re-entry.
        correctPixels(pixels.clamp(minScrollExtent, maxScrollExtent));
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
