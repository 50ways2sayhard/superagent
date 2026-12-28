import 'package:material_ui/material_ui.dart';

/// Unified thresholds and timings for conversation list scrolling across
/// Main Session, Ticket Detail, Plan Conversation, and Right Panel surfaces.
abstract final class ChatScrollConstants {
  /// Distance from the bottom edge within which the viewport counts as
  /// pinned/settled at the latest message (auto-follow, unread clear,
  /// and semantic pinned-to-bottom bookmark).
  static const double atBottomTolerance = 24.0;

  /// Distance from the bottom edge past which the floating "回到底部" pill appears.
  static const double showScrollToBottomThreshold = 200.0;

  /// Alignment used by `Scrollable.ensureVisible` when jumping to a quoted or
  /// minimap target in `AxisDirection.up` (0.8 = 20% from the visual top).
  static const double jumpTargetAlignment = 0.8;

  /// Distance from the top edge within which upward scrolling triggers
  /// loading older conversation pages.
  static const double loadMoreThreshold = 200.0;

  /// Distance from the top edge past which the center stage header hairline appears.
  static const double headerHairlineThreshold = 4.0;

  /// Fallback extent estimate (px) for unmeasured items in virtualized sliver lists.
  static const double defaultItemExtent = 120.0;

  /// Maximum fling velocity (px/s) for desktop conversation scrolling so small
  /// trackpad gestures never fly across large sections of content.
  static const double desktopMaxFlingVelocity = 8000.0;

  /// Smooth jump-to-bottom animation duration when user clicks the pill or sends.
  static const Duration scrollToBottomDuration = Duration(milliseconds: 220);

  /// Target highlight scroll animation duration.
  static const Duration jumpEnsureVisibleDuration = Duration(milliseconds: 260);

  /// Duration a jumped-to message stays highlighted.
  static const Duration highlightDuration = Duration(milliseconds: 1200);
}

/// Desktop-tuned bouncing physics for macOS conversation lists.
///
/// Disables iOS touchscreen momentum stacking (`carriedMomentum`) and caps
/// `maxFlingVelocity` so consecutive small trackpad swipes or residual bounce
/// velocity never amplify into multi-page jumps, while preserving gentle
/// edge overscroll feedback.
class ConversationScrollPhysics extends BouncingScrollPhysics {
  const ConversationScrollPhysics({
    super.decelerationRate = ScrollDecelerationRate.fast,
    super.parent,
  });

  @override
  ConversationScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return ConversationScrollPhysics(
      decelerationRate: decelerationRate,
      parent: buildParent(ancestor),
    );
  }

  @override
  double carriedMomentum(double existingVelocity) => 0.0;

  @override
  double get maxFlingVelocity => ChatScrollConstants.desktopMaxFlingVelocity;
}

/// Returns the appropriate scroll physics for conversation lists on [platform].
ScrollPhysics conversationScrollPhysicsFor(TargetPlatform platform) {
  switch (platform) {
    case TargetPlatform.macOS:
      return const ConversationScrollPhysics(
        parent: RangeMaintainingScrollPhysics(),
      );
    case TargetPlatform.iOS:
      return const BouncingScrollPhysics(
        parent: RangeMaintainingScrollPhysics(),
      );
    case TargetPlatform.android:
    case TargetPlatform.fuchsia:
    case TargetPlatform.linux:
    case TargetPlatform.windows:
      return const ClampingScrollPhysics(
        parent: RangeMaintainingScrollPhysics(),
      );
  }
}
