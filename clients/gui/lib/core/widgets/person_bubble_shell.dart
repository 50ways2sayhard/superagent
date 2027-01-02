import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'formatting.dart';

/// Exposes pointer hover or descendant focus state from a bubble container to
/// nested header actions without disturbing key/element ancestry.
class BubbleHoverScope extends InheritedWidget {
  final bool hovered;

  const BubbleHoverScope({
    super.key,
    required this.hovered,
    required super.child,
  });

  static bool isHovered(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<BubbleHoverScope>()
            ?.hovered ??
        false;
  }

  @override
  bool updateShouldNotify(covariant BubbleHoverScope oldWidget) =>
      hovered != oldWidget.hovered;
}

/// Tracks pointer hover or descendant keyboard focus over an arbitrary bubble
/// widget and provides [BubbleHoverScope] to descendants.
class BubbleHoverTracker extends StatefulWidget {
  final Widget Function(BuildContext context, bool hovered) builder;

  const BubbleHoverTracker({super.key, required this.builder});

  @override
  State<BubbleHoverTracker> createState() => _BubbleHoverTrackerState();
}

class _BubbleHoverTrackerState extends State<BubbleHoverTracker> {
  late final FocusNode _focusNode = FocusNode(
    debugLabel: 'BubbleHoverTracker',
    skipTraversal: true,
    canRequestFocus: false,
  );
  bool _hovered = false;
  bool _hasFocus = false;

  bool get _revealed => _hovered || _hasFocus;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_syncFocus);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_syncFocus);
    _focusNode.dispose();
    super.dispose();
  }

  void _syncFocus() {
    _setHasFocus(_focusNode.hasFocus);
  }

  void _setHovered(bool next) {
    if (_hovered == next || !mounted) return;
    setState(() => _hovered = next);
  }

  void _setHasFocus(bool next) {
    if (_hasFocus == next || !mounted) return;
    setState(() => _hasFocus = next);
  }

  @override
  Widget build(BuildContext context) {
    final revealed = _revealed;
    return MouseRegion(
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: Focus(
        focusNode: _focusNode,
        skipTraversal: true,
        canRequestFocus: false,
        onFocusChange: _setHasFocus,
        child: BubbleHoverScope(
          hovered: revealed,
          child: widget.builder(context, revealed),
        ),
      ),
    );
  }
}

/// Gently fades secondary bubble actions in on hover or keyboard focus while
/// keeping them mounted in the tree for keyboard, accessibility, and widget
/// tests.
class HoverRevealActions extends StatelessWidget {
  final bool visible;
  final Widget child;
  final double restOpacity;

  const HoverRevealActions({
    super.key,
    required this.visible,
    required this.child,
    this.restOpacity = 0.0,
  });

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return AnimatedOpacity(
      opacity: visible ? 1.0 : restOpacity,
      duration: disableAnimations
          ? Duration.zero
          : const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      child: child,
    );
  }
}

/// Shared container for person-authored message bubbles: a right-aligned,
/// borderless ChatGPT-style pill with the meta row (time + hover actions)
/// below the bubble and an in-bubble reaction pill slot.
class PersonBubbleShell extends StatelessWidget {
  static final _borderRadius = BorderRadius.circular(SaTokens.radiusLg);

  /// Bubble content, laid out as a start-aligned, minimum-size column.
  final List<Widget> children;

  /// Key applied to the animated container (e.g. `shell.conversation.<id>`).
  final Key? bubbleKey;
  final bool highlighted;

  /// Optional meta line rendered below the bubble (actions + time),
  /// right-aligned under the pill.
  final Widget? meta;

  /// Optional identity avatar — only rendered for external sources when
  /// [showExternalHeader] is true; ordinary local user turns omit it.
  final Widget? avatar;

  /// Optional reaction pill rendered inside the bottom of the bubble.
  final Widget? reaction;

  /// Whether the compact external source header (source label + small
  /// avatar above the bubble) is shown. Local GUI/CLI user turns pass
  /// false so no redundant avatar or repeated username is rendered.
  final bool showExternalHeader;

  const PersonBubbleShell({
    super.key,
    required this.children,
    this.bubbleKey,
    this.highlighted = false,
    this.meta,
    this.avatar,
    this.reaction,
    this.showExternalHeader = false,
  });

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final borderRadius = _borderRadius;

    return BubbleHoverTracker(
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : 720.0;
          final userMax = (maxWidth * 0.72).clamp(220.0, 550.0);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showExternalHeader && avatar != null) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: FittedBox(fit: BoxFit.contain, child: avatar!),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
              ],
              Align(
                alignment: Alignment.centerRight,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: userMax),
                  child: AnimatedContainer(
                    key: bubbleKey,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    padding: EdgeInsets.fromLTRB(
                      14,
                      10,
                      14,
                      reaction != null ? 8 : 10,
                    ),
                    decoration: BoxDecoration(
                      color: sa.surfaceContainer,
                      borderRadius: borderRadius,
                    ),
                    foregroundDecoration: highlightOverlayDecoration(
                      context,
                      borderRadius: borderRadius,
                      highlighted: highlighted,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ...children,
                        if (reaction != null) ...[
                          const SizedBox(height: 6),
                          reaction!,
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              if (meta != null)
                Padding(padding: const EdgeInsets.only(top: 4), child: meta!),
            ],
          );
        },
      ),
    );
  }
}

/// Right-aligned header rendered above a person bubble: hover-revealed
/// actions, send time, then speaker name closest to the right-side avatar.
class PersonBubbleMeta extends StatelessWidget {
  final String speaker;
  final String? timeText;
  final Key? timeKey;
  final List<Widget> actions;

  /// Whether the speaker/source label is rendered. Local user turns hide it
  /// (redundant); external sources (GitHub, cron, webhook, plugins) show it.
  final bool showSpeaker;

  /// Optional compact source badge text (e.g. `飞书`, `Slack`) appended as
  /// `· $sourceLabel` when [showSpeaker] is true.
  final String? sourceLabel;

  /// Optional hover tooltip (e.g. `integrationId`) for [sourceLabel].
  final String? sourceTooltip;

  const PersonBubbleMeta({
    super.key,
    required this.speaker,
    this.timeText,
    this.timeKey,
    this.actions = const [],
    this.showSpeaker = false,
    this.sourceLabel,
    this.sourceTooltip,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final hovered = BubbleHoverScope.isHovered(context);
    final trimmedSourceLabel = sourceLabel?.trim();
    Widget? sourceLabelWidget;
    if (showSpeaker &&
        trimmedSourceLabel != null &&
        trimmedSourceLabel.isNotEmpty) {
      final text = Text(
        '· $trimmedSourceLabel',
        style: TextStyle(fontSize: 11.5, color: tokens.textTertiary),
      );
      final tip = sourceTooltip?.trim();
      sourceLabelWidget = (tip != null && tip.isNotEmpty)
          ? Tooltip(message: tip, child: text)
          : text;
    }
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (actions.isNotEmpty)
          HoverRevealActions(
            visible: hovered,
            child: Row(mainAxisSize: MainAxisSize.min, children: actions),
          ),
        if (timeText != null)
          Text(
            timeText!,
            key: timeKey,
            style: TextStyle(fontSize: 11.5, color: tokens.textTertiary),
          ),
        ?sourceLabelWidget,
        if (showSpeaker)
          Text(
            speaker,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: tokens.textTertiary,
            ),
          ),
      ],
    );
  }
}
