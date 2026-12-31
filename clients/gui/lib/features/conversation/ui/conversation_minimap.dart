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

String _collapseWhitespace(String raw) =>
    raw.replaceAll(RegExp(r'\s+'), ' ').trim();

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

class _ConversationMinimapState extends State<ConversationMinimap> {
  final AccessiblePopoverGroup _popoverGroup = AccessiblePopoverGroup();
  int _activeIndex = 0;

  @override
  void initState() {
    super.initState();
    _activeIndex = widget.turns.isEmpty ? 0 : widget.turns.length - 1;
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
    if (_activeIndex > maxIdx) {
      _activeIndex = maxIdx;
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
          var bestDist = double.infinity;
          for (var i = 0; i < widget.turns.length; i++) {
            final dist = (widget.turns[i].entryFraction - frac).abs();
            if (dist < bestDist) {
              bestDist = dist;
              nextActive = i;
            }
          }
        }
      }
    }
    if (nextActive != _activeIndex) {
      setState(() => _activeIndex = nextActive);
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
    final theme = context.theme;

    return ConstrainedBox(
      key: const Key('shell.conversation.minimap'),
      constraints: const BoxConstraints(maxHeight: 420),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < widget.turns.length; i++)
                _buildDot(theme, i, widget.turns[i]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDot(AppThemeData theme, int index, MinimapTurn turn) {
    final tokens = context.visualTokens;
    final isActive = _activeIndex == index;

    return FocusableInteractiveControl(
      key: Key('shell.conversation.minimap.${turn.id}'),
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      enforceMinTargetSize: false,
      selected: isActive,
      semanticLabel: turn.promptPreview.isNotEmpty
          ? turn.promptPreview
          : '跳转到第 ${index + 1} 轮对话',
      onTap: () {
        _popoverGroup.hideAll();
        setState(() => _activeIndex = index);
        turn.onTap();
      },
      builder: (context, hovered, focused) {
        final isHighlighted = hovered || focused;
        final width = (isActive && isHighlighted)
            ? 20.0
            : (isActive || isHighlighted)
            ? 18.0
            : 10.0;
        final height = isHighlighted ? 3.0 : 2.5;
        final color = focused
            ? tokens.borderFocus
            : hovered
            ? Color.lerp(tokens.borderSubtle, tokens.borderFocus, 0.65)!
            : isActive
            ? Color.lerp(tokens.borderSubtle, tokens.borderFocus, 0.55)!
            : tokens.borderSubtle;
        final previewWidth = _resolvedPreviewWidth(context);
        return AccessibleHoverFocusPopover(
          group: _popoverGroup,
          triggerHovered: hovered,
          triggerFocused: focused,
          placement: AccessiblePopoverPlacement.left,
          spacing: 12,
          estimatedWidth: previewWidth,
          estimatedHeight: 136,
          overlayBuilder: (ctx) => _buildPreviewCard(ctx, turn, previewWidth),
          // Compact 10.5px pitch (4px vertical padding around a 2.5px bar =
          // 8px gap between adjacent ticks) with fixed slot height so hover
          // thickening never shifts neighboring ticks; keep 24px hit width.
          child: SizedBox(
            width: AppVisualTokens.minTargetSize,
            height: 10.5,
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
