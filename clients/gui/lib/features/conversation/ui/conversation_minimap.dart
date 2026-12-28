import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/formatting.dart';
import '../../../core/theme/app_visual_tokens.dart';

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

/// One grouped conversation turn rendered as a single circular dot on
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
  final List<MinimapTurn> turns;
  final ScrollController? scrollController;

  const ConversationMinimap({
    super.key,
    required this.turns,
    this.scrollController,
  });

  @override
  State<ConversationMinimap> createState() => _ConversationMinimapState();
}

class _ConversationMinimapState extends State<ConversationMinimap> {
  final OverlayPortalController _popoverController = OverlayPortalController();
  final Map<String, GlobalKey> _dotKeys = {};
  int? _hoveredIndex;
  Rect? _hoveredDotRect;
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
    if (_hoveredIndex != null && _hoveredIndex! >= widget.turns.length) {
      _clearHover();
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

  GlobalKey _keyForTurn(String id) =>
      _dotKeys.putIfAbsent(id, () => GlobalKey(debugLabel: 'minimap:$id'));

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

  void _setHover(int index, String turnId) {
    final renderBox =
        _keyForTurn(turnId).currentContext?.findRenderObject() as RenderBox?;
    Rect? rect;
    if (renderBox != null && renderBox.hasSize) {
      final offset = renderBox.localToGlobal(Offset.zero);
      rect = offset & renderBox.size;
    }
    setState(() {
      _hoveredIndex = index;
      _hoveredDotRect = rect;
    });
    if (!_popoverController.isShowing) {
      _popoverController.show();
    }
  }

  void _clearHover() {
    if (_hoveredIndex == null && !_popoverController.isShowing) return;
    if (_popoverController.isShowing) {
      _popoverController.hide();
    }
    if (mounted) {
      setState(() {
        _hoveredIndex = null;
        _hoveredDotRect = null;
      });
    }
  }

  Widget _buildPopoverOverlay(BuildContext context) {
    final idx = _hoveredIndex;
    final dotRect = _hoveredDotRect;
    if (idx == null ||
        idx < 0 ||
        idx >= widget.turns.length ||
        dotRect == null) {
      return const SizedBox.shrink();
    }
    final turn = widget.turns[idx];
    final theme = context.theme;
    final screenSize = MediaQuery.sizeOf(context);
    const cardWidth = 300.0;
    const estimatedHeight = 136.0;
    final maxLeft = (screenSize.width - cardWidth - 12.0).clamp(
      12.0,
      double.infinity,
    );
    final left = (dotRect.left - cardWidth - 12.0).clamp(12.0, maxLeft);
    final maxTop = (screenSize.height - estimatedHeight - 12.0).clamp(
      12.0,
      double.infinity,
    );
    final top = (dotRect.center.dy - 54.0).clamp(12.0, maxTop);
    final surface = context.visualTokens.elevated;

    return Positioned(
      left: left,
      top: top,
      child: IgnorePointer(
        child: Material(
          color: Colors.transparent,
          child: Container(
            key: const Key('shell.conversation.minimap.preview'),
            width: cardWidth,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(12),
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
                if (turn.replyPreview != null &&
                    turn.replyPreview!.isNotEmpty) ...[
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
                              '${turn.turnNumber} of ${turn.totalTurns}',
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
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.turns.length < 2) return const SizedBox.shrink();
    final theme = context.theme;

    return OverlayPortal(
      controller: _popoverController,
      overlayChildBuilder: _buildPopoverOverlay,
      child: ConstrainedBox(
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
      ),
    );
  }

  Widget _buildDot(FThemeData theme, int index, MinimapTurn turn) {
    final isHovered = _hoveredIndex == index;
    final isActive = _activeIndex == index;
    final diameter = isHovered
        ? 8.5
        : isActive
        ? 7.5
        : 6.0;
    final color = isHovered
        ? theme.colors.foreground.withValues(alpha: 0.92)
        : isActive
        ? theme.colors.foreground
        : theme.colors.mutedForeground.withValues(alpha: 0.42);

    final dotKeyId = '${turn.id}:$index';
    return FocusableInteractiveControl(
      key: Key('shell.conversation.minimap.${turn.id}'),
      shape: BoxShape.circle,
      selected: isActive,
      semanticLabel: turn.promptPreview.isNotEmpty
          ? turn.promptPreview
          : '跳转到第 ${index + 1} 轮对话',
      onHoverChanged: (hovered) {
        if (hovered) {
          _setHover(index, dotKeyId);
        } else if (_hoveredIndex == index) {
          _clearHover();
        }
      },
      onTap: () {
        _clearHover();
        setState(() => _activeIndex = index);
        turn.onTap();
      },
      child: SizedBox(
        key: _keyForTurn(dotKeyId),
        width: 18,
        height: 16,
        child: Center(
          child: AnimatedContainer(
            duration: FocusableInteractiveControl.transitionDuration(
              context,
              normal: const Duration(milliseconds: 120),
            ),
            curve: Curves.easeOut,
            width: diameter,
            height: diameter,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
      ),
    );
  }
}
