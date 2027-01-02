import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/widgets/accessible_hover_focus_popover.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/formatting.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';

/// Raw chronological conversation item fed into [buildMinimapTurns].
class MinimapRawEntry {
  final String id;
  final String targetId;
  final int entryIndex;
  final bool isPrompt;
  final String text;
  final String? secondaryReply;
  final String? speakerLabel;
  final int? at;
  final bool isError;

  const MinimapRawEntry({
    required this.id,
    required this.targetId,
    required this.entryIndex,
    required this.isPrompt,
    required this.text,
    this.secondaryReply,
    this.speakerLabel,
    this.at,
    this.isError = false,
  });
}

/// One grouped conversation turn rendered as a tick indicator on
/// [ConversationMinimap].
class MinimapTurn {
  final String id;
  final String targetId;
  final int entryIndex;
  final int totalEntries;
  final int turnNumber;
  final int totalTurns;
  final String promptPreview;
  final String? replyPreview;
  final String? timeLabel;
  final bool isError;
  final VoidCallback onTap;

  const MinimapTurn({
    required this.id,
    required this.targetId,
    required this.entryIndex,
    required this.totalEntries,
    required this.turnNumber,
    required this.totalTurns,
    required this.promptPreview,
    this.replyPreview,
    this.timeLabel,
    this.isError = false,
    required this.onTap,
  });

  double get entryFraction => totalEntries <= 1
      ? 1.0
      : (entryIndex / (totalEntries - 1)).clamp(0.0, 1.0);
}

bool _isWhitespaceCodeUnit(int cu) {
  if (cu == 0x20 || (cu >= 0x09 && cu <= 0x0D)) return true;
  if (cu < 0x85) return false;
  return cu == 0x0085 ||
      cu == 0x00A0 ||
      cu == 0x1680 ||
      (cu >= 0x2000 && cu <= 0x200A) ||
      cu == 0x2028 ||
      cu == 0x2029 ||
      cu == 0x202F ||
      cu == 0x205F ||
      cu == 0x3000 ||
      cu == 0xFEFF;
}

/// Collapses runs of whitespace in a bounded prefix of [raw] suitable for the
/// 2-line prompt / 3-line reply minimap preview card.
@visibleForTesting
String collapseMinimapWhitespace(String raw) {
  if (raw.isEmpty) return '';
  final len = raw.length;
  var start = 0;
  while (start < len && _isWhitespaceCodeUnit(raw.codeUnitAt(start))) {
    start++;
  }
  if (start == len) return '';
  var end = len;
  if (end - start > ConversationMinimap._maxPreviewSourceCodeUnits) {
    end = start + ConversationMinimap._maxPreviewSourceCodeUnits;
    // Avoid splitting a UTF-16 surrogate pair at the slice boundary.
    final lastCu = raw.codeUnitAt(end - 1);
    if (lastCu >= 0xD800 && lastCu <= 0xDBFF) {
      end--;
    }
  }
  final slice = (start == 0 && end == len) ? raw : raw.substring(start, end);
  return slice.replaceAll(ConversationMinimap._whitespaceRe, ' ').trim();
}

String _collapseWhitespace(String raw) => collapseMinimapWhitespace(raw);

/// Finds the smallest index in monotonically non-decreasing [turns] whose
/// [MinimapTurn.entryFraction] is closest to [frac], breaking ties in favor of
/// the lower index.
@visibleForTesting
int findNearestMinimapTurnIndex(List<MinimapTurn> turns, double frac) {
  final n = turns.length;
  if (n <= 1) return 0;

  var lo = 0;
  var hi = n;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (turns[mid].entryFraction < frac) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }

  if (hi == 0) return 0;

  final leftIdx = hi - 1;
  if (hi < n) {
    final leftDist = frac - turns[leftIdx].entryFraction;
    final rightDist = turns[hi].entryFraction - frac;
    if (rightDist < leftDist) {
      return hi;
    }
  }

  final targetFrac = turns[leftIdx].entryFraction;
  if (leftIdx == 0 || turns[leftIdx - 1].entryFraction < targetFrac) {
    return leftIdx;
  }
  var dupLo = 0;
  var dupHi = leftIdx;
  while (dupLo < dupHi) {
    final mid = (dupLo + dupHi) >> 1;
    if (turns[mid].entryFraction < targetFrac) {
      dupLo = mid + 1;
    } else {
      dupHi = mid;
    }
  }
  return dupLo;
}

/// Groups chronological raw conversation entries into clean 1-dot-per-turn
/// [MinimapTurn] items (pairing each user prompt with its subsequent reply).
List<MinimapTurn> buildMinimapTurns({
  required List<MinimapRawEntry> rawEntries,
  required int totalEntries,
  required void Function(String targetId) onJump,
}) {
  if (rawEntries.isEmpty) return const [];

  final drafts = <_TurnDraft>[];
  for (final raw in rawEntries) {
    final cleanedText = _collapseWhitespace(raw.text);
    final cleanedSecondary = raw.secondaryReply != null
        ? _collapseWhitespace(raw.secondaryReply!)
        : null;

    if (raw.isPrompt) {
      drafts.add(
        _TurnDraft(
          id: raw.id,
          targetId: raw.targetId,
          entryIndex: raw.entryIndex,
          prompt: cleanedText.isEmpty
              ? (raw.speakerLabel ?? '消息')
              : cleanedText,
          reply: (cleanedSecondary != null && cleanedSecondary.isNotEmpty)
              ? cleanedSecondary
              : null,
          at: raw.at,
          isError: raw.isError,
        ),
      );
    } else if (drafts.isNotEmpty) {
      final current = drafts.last;
      if (cleanedText.isNotEmpty) {
        current.reply = cleanedText;
      }
      if (raw.isError) {
        current.isError = true;
      }
      current.at ??= raw.at;
    } else {
      drafts.add(
        _TurnDraft(
          id: raw.id,
          targetId: raw.targetId,
          entryIndex: raw.entryIndex,
          prompt: raw.speakerLabel?.trim().isNotEmpty == true
              ? raw.speakerLabel!.trim()
              : '系统消息',
          reply: cleanedText.isEmpty ? null : cleanedText,
          at: raw.at,
          isError: raw.isError,
        ),
      );
    }
  }

  final totalTurns = drafts.length;
  return [
    for (var i = 0; i < totalTurns; i++)
      MinimapTurn(
        id: drafts[i].id,
        targetId: drafts[i].targetId,
        entryIndex: drafts[i].entryIndex,
        totalEntries: totalEntries,
        turnNumber: i + 1,
        totalTurns: totalTurns,
        promptPreview: drafts[i].prompt,
        replyPreview: drafts[i].reply,
        timeLabel: formatMessageTime(drafts[i].at),
        isError: drafts[i].isError,
        onTap: () => onJump(drafts[i].targetId),
      ),
  ];
}

class _TurnDraft {
  final String id;
  final String targetId;
  final int entryIndex;
  final String prompt;
  String? reply;
  int? at;
  bool isError;

  _TurnDraft({
    required this.id,
    required this.targetId,
    required this.entryIndex,
    required this.prompt,
    this.reply,
    this.at,
    this.isError = false,
  });
}

/// Floating Antigravity-style conversation turn minimap: subtle vertical rail
/// of circular turn dots with active-turn tracking and a floating hover
/// preview card.
class ConversationMinimap extends StatefulWidget {
  static final RegExp _whitespaceRe = RegExp(r'\s+');
  static const int _maxPreviewSourceCodeUnits = 256;
  static const double _tickItemExtent = AppVisualTokens.minTargetSize;
  static const double _railVerticalPadding = 4.0;
  static const double _maxRailHeight = 420.0;

  /// Resolves the WCAG 2.2 SC 1.4.11 (>= 3.0:1) tick bar color for each
  /// interactive state using opaque [AppVisualTokens] scroll indicator tokens.
  static Color tickColorFor(
    AppVisualTokens tokens, {
    required bool active,
    required bool hovered,
    required bool focused,
  }) {
    if (focused || hovered) {
      return tokens.scrollIndicatorActive;
    }
    if (active) {
      return Color.lerp(
        tokens.scrollIndicatorIdle,
        tokens.scrollIndicatorActive,
        0.55,
      )!;
    }
    return tokens.scrollIndicatorIdle;
  }

  static const double maxPreviewCardWidth = 300.0;
  static const double minPreviewCardWidth = 120.0;

  /// Clamps the hover preview card width so it fits inside narrow viewports
  /// and split panes alongside the minimap rail and edge margins.
  static double previewCardWidthFor(double availableWidth) {
    if (availableWidth.isNaN || availableWidth <= 0) {
      return 0.0;
    }
    if (!availableWidth.isFinite) {
      return maxPreviewCardWidth;
    }
    final upper = availableWidth < maxPreviewCardWidth
        ? availableWidth
        : maxPreviewCardWidth;
    final lower = minPreviewCardWidth < upper ? minPreviewCardWidth : upper;
    return (availableWidth - 64.0).clamp(lower, upper);
  }

  final List<MinimapTurn> turns;
  final ScrollController? scrollController;
  final double? maxPreviewWidth;

  const ConversationMinimap({
    super.key,
    required this.turns,
    this.scrollController,
    this.maxPreviewWidth,
  });

  @override
  State<ConversationMinimap> createState() => _ConversationMinimapState();
}

class _ActiveIndexNotifier extends ChangeNotifier
    implements ValueListenable<int> {
  _ActiveIndexNotifier(this._value);

  int _value;

  @override
  int get value => _value;

  set value(int next) {
    if (_value == next) return;
    _value = next;
    notifyListeners();
  }

  /// Updates [value] without notifying listeners. Safe to call during
  /// `didUpdateWidget` where mounted [_MinimapTick] descendants re-read
  /// `activeIndexListenable.value` in their own `didUpdateWidget`/`build`.
  void setSilently(int next) {
    _value = next;
  }
}

class _ConversationMinimapState extends State<ConversationMinimap> {
  final AccessiblePopoverGroup _popoverGroup = AccessiblePopoverGroup();
  late final _ActiveIndexNotifier _activeIndexNotifier;

  @override
  void initState() {
    super.initState();
    _activeIndexNotifier = _ActiveIndexNotifier(
      widget.turns.isEmpty ? 0 : widget.turns.length - 1,
    );
    widget.scrollController?.addListener(_syncActiveIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncActiveIndex();
    });
  }

  @override
  void didUpdateWidget(covariant ConversationMinimap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController?.removeListener(_syncActiveIndex);
      widget.scrollController?.addListener(_syncActiveIndex);
    }
    final maxIdx = widget.turns.isEmpty ? 0 : widget.turns.length - 1;
    if (_activeIndexNotifier.value > maxIdx) {
      _activeIndexNotifier.setSilently(maxIdx);
    }
    if (oldWidget.turns.length != widget.turns.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncActiveIndex();
      });
    }
  }

  @override
  void dispose() {
    widget.scrollController?.removeListener(_syncActiveIndex);
    _activeIndexNotifier.dispose();
    super.dispose();
  }

  void _syncActiveIndex() {
    if (!mounted || widget.turns.isEmpty) return;
    final controller = widget.scrollController;
    int nextActive = widget.turns.length - 1;
    if (controller != null && controller.hasClients) {
      final position = controller.positions.last;
      if (position.hasContentDimensions) {
        final span = position.maxScrollExtent - position.minScrollExtent;
        if (span > 1.0) {
          final frac = position.axisDirection == AxisDirection.up
              ? ((position.maxScrollExtent - position.pixels) / span).clamp(
                  0.0,
                  1.0,
                )
              : ((position.pixels - position.minScrollExtent) / span).clamp(
                  0.0,
                  1.0,
                );
          nextActive = findNearestMinimapTurnIndex(widget.turns, frac);
        }
      }
    }
    if (nextActive != _activeIndexNotifier.value) {
      _activeIndexNotifier.value = nextActive;
    }
  }

  double _resolvedPreviewWidth(BuildContext context) {
    final viewportClamped = ConversationMinimap.previewCardWidthFor(
      MediaQuery.sizeOf(context).width,
    );
    final explicitMax = widget.maxPreviewWidth;
    if (explicitMax == null || !explicitMax.isFinite) {
      return viewportClamped;
    }
    final clampedExplicit = explicitMax <= 0
        ? 0.0
        : explicitMax.clamp(0.0, ConversationMinimap.maxPreviewCardWidth);
    return clampedExplicit < viewportClamped
        ? clampedExplicit
        : viewportClamped;
  }

  Widget _buildPreviewCard(
    BuildContext context,
    MinimapTurn turn,
    double cardWidth,
  ) {
    final theme = context.theme;
    final surface = context.visualTokens.elevated;

    return Material(
      color: Colors.transparent,
      child: Container(
        key: const Key('shell.conversation.minimap.preview'),
        width: cardWidth,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
          border: Border.all(color: context.visualTokens.borderSubtle),
          boxShadow: context.visualTokens.popoverShadow,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              turn.promptPreview,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w500,
                color: theme.colors.mutedForeground,
                height: 1.35,
              ),
            ),
            if (turn.replyPreview != null && turn.replyPreview!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                turn.replyPreview!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.sm.copyWith(
                  color: theme.colors.foreground,
                  height: 1.45,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          formatConversationTurnCounter(
                            turn.turnNumber,
                            turn.totalTurns,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      ),
                      if (turn.isError) ...[
                        const SizedBox(width: 6),
                        Text(
                          '· 异常',
                          maxLines: 1,
                          style: theme.typography.body.xs.copyWith(
                            color: theme.colors.destructive,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (turn.timeLabel != null) ...[
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      turn.timeLabel!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.turns.length < 2) return const SizedBox.shrink();
    final previewWidth = _resolvedPreviewWidth(context);
    final railHeight = math.min(
      ConversationMinimap._maxRailHeight,
      ConversationMinimap._railVerticalPadding * 2 +
          widget.turns.length * ConversationMinimap._tickItemExtent,
    );

    return SizedBox(
      key: const Key('shell.conversation.minimap'),
      width: AppVisualTokens.minTargetSize,
      height: railHeight,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        // Virtualize ticks to keep mount/layout cost O(viewport) on long
        // sessions. Trade-off: off-screen ticks outside the viewport and
        // cacheExtent are not eagerly present in the focus/semantics tree
        // until the minimap rail is scrolled.
        child: ListView.builder(
          primary: false,
          padding: const EdgeInsets.symmetric(
            vertical: ConversationMinimap._railVerticalPadding,
          ),
          itemExtent: ConversationMinimap._tickItemExtent,
          itemCount: widget.turns.length,
          itemBuilder: (context, index) => _MinimapTick(
            index: index,
            turn: widget.turns[index],
            activeIndexListenable: _activeIndexNotifier,
            popoverGroup: _popoverGroup,
            previewWidth: previewWidth,
            previewCardBuilder: _buildPreviewCard,
            onActivate: _handleTickActivate,
          ),
        ),
      ),
    );
  }

  void _handleTickActivate(int index, MinimapTurn turn) {
    _popoverGroup.hideAll();
    _activeIndexNotifier.value = index;
    turn.onTap();
  }
}

class _MinimapTick extends StatefulWidget {
  final int index;
  final MinimapTurn turn;
  final ValueListenable<int> activeIndexListenable;
  final AccessiblePopoverGroup popoverGroup;
  final double previewWidth;
  final Widget Function(
    BuildContext context,
    MinimapTurn turn,
    double cardWidth,
  )
  previewCardBuilder;
  final void Function(int index, MinimapTurn turn) onActivate;

  const _MinimapTick({
    required this.index,
    required this.turn,
    required this.activeIndexListenable,
    required this.popoverGroup,
    required this.previewWidth,
    required this.previewCardBuilder,
    required this.onActivate,
  });

  @override
  State<_MinimapTick> createState() => _MinimapTickState();
}

class _MinimapTickState extends State<_MinimapTick> {
  late bool _isActive;

  @override
  void initState() {
    super.initState();
    _isActive = widget.activeIndexListenable.value == widget.index;
    widget.activeIndexListenable.addListener(_handleActiveIndexChanged);
  }

  @override
  void didUpdateWidget(covariant _MinimapTick oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeIndexListenable != widget.activeIndexListenable) {
      oldWidget.activeIndexListenable.removeListener(_handleActiveIndexChanged);
      widget.activeIndexListenable.addListener(_handleActiveIndexChanged);
    }
    _isActive = widget.activeIndexListenable.value == widget.index;
  }

  @override
  void dispose() {
    widget.activeIndexListenable.removeListener(_handleActiveIndexChanged);
    super.dispose();
  }

  void _handleActiveIndexChanged() {
    final nextActive = widget.activeIndexListenable.value == widget.index;
    if (nextActive != _isActive) {
      setState(() => _isActive = nextActive);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final turn = widget.turn;
    final isActive = _isActive;

    return FocusableInteractiveControl(
      key: Key('shell.conversation.minimap.${turn.id}'),
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      selected: isActive,
      semanticLabel: turn.promptPreview.isNotEmpty
          ? turn.promptPreview
          : '跳转到第 ${widget.index + 1} 轮对话',
      onTap: () => widget.onActivate(widget.index, turn),
      builder: (context, hovered, focused) {
        final isHighlighted = hovered || focused;
        final width = (isActive && isHighlighted)
            ? 20.0
            : (isActive || isHighlighted)
            ? 18.0
            : 10.0;
        final height = isHighlighted ? 3.0 : 2.5;
        final color = ConversationMinimap.tickColorFor(
          tokens,
          active: isActive,
          hovered: hovered,
          focused: focused,
        );
        return AccessibleHoverFocusPopover(
          group: widget.popoverGroup,
          triggerHovered: hovered,
          triggerFocused: focused,
          placement: AccessiblePopoverPlacement.left,
          spacing: 12,
          estimatedWidth: widget.previewWidth,
          estimatedHeight: 136,
          overlayBuilder: (ctx) =>
              widget.previewCardBuilder(ctx, turn, widget.previewWidth),
          // Keep a full 24x24px hit slot (WCAG 2.2 SC 2.5.8) while painting a
          // slim right-aligned, vertically centered 2.5px/3.0px indicator bar.
          child: SizedBox(
            width: AppVisualTokens.minTargetSize,
            height: ConversationMinimap._tickItemExtent,
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: AnimatedContainer(
                duration: FocusableInteractiveControl.transitionDuration(
                  context,
                  normal: const Duration(milliseconds: 120),
                ),
                curve: Curves.easeOut,
                width: width,
                height: height,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(
                    AppVisualTokens.radiusMicro,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
