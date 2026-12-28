import 'dart:async';

import 'package:flutter/widgets.dart';

/// Semantic politeness/role mapping for [LiveStatusRegion].
///
/// Maps onto WCAG 2.2 SC 4.1.3 sufficient techniques:
/// - [status]: ARIA22 (status messages) and ARIA23 (progress updates).
/// - [alert]: ARIA19 (error and disconnect alerts).
enum LiveStatusKind {
  /// Advisory status or progress update (`role="status"`).
  status,

  /// Time-sensitive error or warning alert (`role="alert"`).
  alert,
}

/// Wraps dynamic status text in `Semantics(liveRegion: true, container: true)`
/// with optional deduplication and leading+trailing-edge throttling.
///
/// The visual [child] always renders immediately for sighted users, while the
/// semantic live-region label exposed to assistive technologies is deduplicated
/// and throttled by [minInterval] so rapid updates (such as streaming tool
/// counts) do not flood screen readers.
class LiveStatusRegion extends StatefulWidget {
  /// The status message text to expose to assistive technologies.
  final String label;

  /// The visual widget to render. Interactive controls (such as dismiss, undo,
  /// or retry buttons) should remain outside [LiveStatusRegion] so button
  /// chrome is not re-announced alongside status updates.
  final Widget child;

  /// Whether this live region represents an advisory status or an alert.
  final LiveStatusKind kind;

  /// Minimum interval between semantic label updates.
  ///
  /// Defaults to [Duration.zero] for immediate announcements (toasts, banners,
  /// stage transitions, retry notices). Set a positive duration (e.g. 2s) for
  /// rapid streaming progress text.
  final Duration minInterval;

  /// When `true` (default), updates whose [label] equals the currently
  /// announced label are ignored and do not schedule redundant updates.
  final bool deduplicate;

  /// Optional callback invoked when the initial label is mounted or when a new
  /// semantic label is committed after deduplication/throttling.
  final ValueChanged<String>? onAnnounced;

  const LiveStatusRegion({
    super.key,
    required this.label,
    required this.child,
    this.kind = LiveStatusKind.status,
    this.minInterval = Duration.zero,
    this.deduplicate = true,
    this.onAnnounced,
  });

  @override
  State<LiveStatusRegion> createState() => _LiveStatusRegionState();
}

class _LiveStatusRegionState extends State<LiveStatusRegion> {
  late String _announcedLabel;
  String? _pendingLabel;
  Timer? _throttleTimer;

  @override
  void initState() {
    super.initState();
    _announcedLabel = widget.label;
    widget.onAnnounced?.call(_announcedLabel);
    if (widget.minInterval > Duration.zero) {
      _startCooldown();
    }
  }

  @override
  void didUpdateWidget(covariant LiveStatusRegion oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.minInterval <= Duration.zero) {
      _cancelThrottleTimer();
      _pendingLabel = null;
      if (!widget.deduplicate || widget.label != _announcedLabel) {
        if (widget.label != _announcedLabel ||
            (!widget.deduplicate && widget.label != oldWidget.label)) {
          _announcedLabel = widget.label;
          widget.onAnnounced?.call(_announcedLabel);
        }
      }
      return;
    }

    if (widget.deduplicate && widget.label == _announcedLabel) {
      // Current state returned to what was already announced; drop any stale
      // coalesced intermediate value.
      _pendingLabel = null;
      return;
    }

    if (_throttleTimer == null) {
      // Idle outside any cooldown window: announce immediately (leading edge)
      // and begin a new cooldown window.
      _announcedLabel = widget.label;
      _pendingLabel = null;
      widget.onAnnounced?.call(_announcedLabel);
      _startCooldown();
    } else {
      // Inside active cooldown window: coalesce into the latest pending label
      // to be flushed once the cooldown expires (trailing edge).
      _pendingLabel = widget.label;
    }
  }

  void _startCooldown() {
    _cancelThrottleTimer();
    _throttleTimer = Timer(widget.minInterval, _onCooldownComplete);
  }

  void _onCooldownComplete() {
    _throttleTimer = null;
    if (!mounted) return;
    final next = _pendingLabel;
    _pendingLabel = null;
    if (next == null) return;
    if (widget.deduplicate && next == _announcedLabel) return;
    setState(() {
      _announcedLabel = next;
    });
    widget.onAnnounced?.call(_announcedLabel);
    if (widget.minInterval > Duration.zero) {
      _startCooldown();
    }
  }

  void _cancelThrottleTimer() {
    _throttleTimer?.cancel();
    _throttleTimer = null;
  }

  @override
  void dispose() {
    _cancelThrottleTimer();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      container: true,
      excludeSemantics: true,
      label: _announcedLabel,
      child: widget.child,
    );
  }
}
