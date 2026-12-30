import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../plans/state/plans_bloc.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/completion_popup.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/status_indicators.dart';

/// Compact, collapsible drawer strip directly above the Main Session composer
/// displaying up to [maxVisiblePlans] active plans so ongoing plans stay
/// reachable without visual noise as conversation messages scroll.
///
/// On narrow panes (`maxWidth < narrowPopoverBreakpoint`), collapses into a
/// single 36px summary pill that anchors an [FPopover] above the composer so
/// active plan titles never crush or overflow horizontally.
class ActivePlansComposerStrip extends StatefulWidget {
  static const int maxVisiblePlans = 3;
  static const double narrowPopoverBreakpoint = 480.0;

  final PlansState plans;
  final ValueChanged<String> onCitePlan;
  final ValueChanged<int> onOpenPlan;
  final VoidCallback onOpenAllPlans;
  final ValueChanged<int> onAcceptPlan;
  final ValueChanged<int> onExecutePlan;
  final ValueChanged<int> onStartBacklog;

  /// Optional external signal that dismisses the narrow-pane popover when
  /// triggered (e.g. when the composer opens its attach menu or mention popup).
  final Listenable? dismissPopoverSignal;

  const ActivePlansComposerStrip({
    super.key,
    required this.plans,
    required this.onCitePlan,
    required this.onOpenPlan,
    required this.onOpenAllPlans,
    required this.onAcceptPlan,
    required this.onExecutePlan,
    required this.onStartBacklog,
    this.dismissPopoverSignal,
  });

  @override
  State<ActivePlansComposerStrip> createState() =>
      _ActivePlansComposerStripState();
}

class _ActivePlansComposerStripState extends State<ActivePlansComposerStrip>
    with SingleTickerProviderStateMixin {
  bool _expanded = true;
  late final FPopoverController _popoverController;
  final FocusNode _toggleFocusNode = FocusNode(debugLabel: 'activePlansToggle');
  bool _popoverOpen = false;
  bool _isNarrowLayout = false;

  @override
  void initState() {
    super.initState();
    _popoverController = FPopoverController(vsync: this);
    _popoverController.addListener(_onPopoverChanged);
    widget.dismissPopoverSignal?.addListener(_onDismissPopoverSignal);
  }

  @override
  void didUpdateWidget(covariant ActivePlansComposerStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dismissPopoverSignal != widget.dismissPopoverSignal) {
      oldWidget.dismissPopoverSignal?.removeListener(_onDismissPopoverSignal);
      widget.dismissPopoverSignal?.addListener(_onDismissPopoverSignal);
    }
  }

  @override
  void dispose() {
    widget.dismissPopoverSignal?.removeListener(_onDismissPopoverSignal);
    _popoverController.removeListener(_onPopoverChanged);
    _popoverController.dispose();
    _toggleFocusNode.dispose();
    super.dispose();
  }

  void _onPopoverChanged() {
    final open = _popoverController.status.isForwardOrCompleted;
    if (open != _popoverOpen && mounted) {
      setState(() => _popoverOpen = open);
    }
  }

  void _onDismissPopoverSignal() {
    if (_popoverController.status.isForwardOrCompleted) {
      unawaited(_popoverController.hide());
    }
  }

  void _hidePopover() {
    if (_popoverController.status.isForwardOrCompleted) {
      unawaited(_popoverController.hide());
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.plans.plans.where((p) => p.status.isActive).toList()
      ..sort((a, b) {
        final byTime = b.updatedAt.compareTo(a.updatedAt);
        if (byTime != 0) return byTime;
        return b.id.compareTo(a.id);
      });
    if (active.isEmpty) return const SizedBox.shrink();

    final visible = active
        .take(ActivePlansComposerStrip.maxVisiblePlans)
        .toList();
    final overflowCount = active.length - visible.length;
    final attentionCount = active
        .where(
          (p) =>
              p.status.needsPerson ||
              widget.plans.pendingHumanQuestionsFor(p.id) > 0,
        )
        .length;
    final tokens = context.visualTokens;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow =
            constraints.maxWidth <
            ActivePlansComposerStrip.narrowPopoverBreakpoint;
        _isNarrowLayout = isNarrow;
        if (!isNarrow && _popoverController.status.isForwardOrCompleted) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_isNarrowLayout) _hidePopover();
          });
        }
        final popoverWidth = (constraints.maxWidth - 28).clamp(0.0, 452.0);
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
          child: FPopover(
            control: FPopoverControl.managed(controller: _popoverController),
            childFocusNode: _toggleFocusNode,
            autofocus: true,
            popoverAnchor: Alignment.bottomCenter,
            childAnchor: Alignment.topCenter,
            spacing: const FPortalSpacing(8),
            hideRegion: FPopoverHideRegion.excludeChild,
            style: .delta(
              decoration: .value(
                BoxDecoration(
                  color: tokens.elevated,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
                  border: Border.all(color: tokens.borderSubtle),
                  boxShadow: tokens.popoverShadow,
                ),
              ),
            ),
            popoverBuilder: (popoverContext, controller) =>
                _buildPopoverContent(
                  popoverContext: popoverContext,
                  controller: controller,
                  popoverWidth: popoverWidth,
                  visible: visible,
                  overflowCount: overflowCount,
                ),
            child: isNarrow
                ? _buildNarrowSummaryPill(
                    context: context,
                    tokens: tokens,
                    activeCount: active.length,
                    attentionCount: attentionCount,
                  )
                : _buildWideInlineStrip(
                    context: context,
                    tokens: tokens,
                    activeCount: active.length,
                    attentionCount: attentionCount,
                    visible: visible,
                    overflowCount: overflowCount,
                  ),
          ),
        );
      },
    );
  }

  Widget _buildPopoverContent({
    required BuildContext popoverContext,
    required FPopoverController controller,
    required double popoverWidth,
    required List<PlanSummary> visible,
    required int overflowCount,
  }) {
    final popoverTokens = popoverContext.visualTokens;
    final popupColors = CompletionPopupColors.of(popoverContext);
    return SizedBox(
      key: const Key('shell.composer.activePlans.popover'),
      width: popoverWidth,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '进行中计划',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: popoverTokens.textPrimary,
                          height: 1.2,
                        ),
                      ),
                    ),
                    if (overflowCount > 0) ...[
                      const SizedBox(width: 8),
                      CompactInteractiveChip(
                        key: const Key('shell.composer.activePlans.more'),
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        semanticLabel: '查看全部进行中计划',
                        onTap: () {
                          unawaited(controller.hide());
                          widget.onOpenAllPlans();
                        },
                        builder: (context, hovered, _) => Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: hovered
                                ? popupColors.hoverFill
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusXs,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '查看全部',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: popoverTokens.textSecondary,
                                  height: 1.2,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                FLucideIcons.chevronRight,
                                size: 13,
                                color: popoverTokens.textTertiary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Container(
                key: const Key(
                  'shell.composer.activePlans.popoverHeaderDivider',
                ),
                height: 1,
                color: popupColors.divider,
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < visible.length; i++) ...[
                        if (i > 0)
                          Container(
                            key: Key(
                              'shell.composer.activePlans.popoverDivider.$i',
                            ),
                            height: 1,
                            color: popupColors.divider,
                          ),
                        _ActivePlanPopoverCard(
                          plan: visible[i],
                          mutating: widget.plans.mutating,
                          pendingQuestions: widget.plans
                              .pendingHumanQuestionsFor(visible[i].id),
                          onOpen: () {
                            unawaited(controller.hide());
                            widget.onOpenPlan(visible[i].id);
                          },
                          onCite: () {
                            unawaited(controller.hide());
                            widget.onCitePlan(visible[i].slug);
                          },
                          onAccept: () {
                            unawaited(controller.hide());
                            widget.onAcceptPlan(visible[i].id);
                          },
                          onExecute: () {
                            unawaited(controller.hide());
                            widget.onExecutePlan(visible[i].id);
                          },
                          onStartBacklog: () {
                            unawaited(controller.hide());
                            widget.onStartBacklog(visible[i].id);
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNarrowSummaryPill({
    required BuildContext context,
    required AppVisualTokens tokens,
    required int activeCount,
    required int attentionCount,
  }) {
    final pillRadius = BorderRadius.circular(AppVisualTokens.radiusFull);

    return KeyedSubtree(
      key: const Key('shell.composer.activePlans'),
      child: FocusableInteractiveControl(
        key: const Key('shell.composer.activePlans.toggle'),
        focusNode: _toggleFocusNode,
        button: true,
        expanded: _popoverOpen,
        semanticLabel: attentionCount > 0
            ? '进行中计划 · $activeCount，$attentionCount 待处理'
            : '进行中计划 · $activeCount',
        borderRadius: pillRadius,
        onTap: () => unawaited(_popoverController.toggle()),
        builder: (context, hovered, _) => AnimatedContainer(
          duration: FocusableInteractiveControl.transitionDuration(context),
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: hovered ? tokens.active : tokens.softCard,
            borderRadius: pillRadius,
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        '进行中计划 · $activeCount',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: tokens.textPrimary,
                          height: 1.2,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    if (attentionCount > 0) ...[
                      const SizedBox(width: 8),
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: tokens.statusAttention,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          '$attentionCount 待处理',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: tokens.textSecondary,
                            height: 1.2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              AnimatedRotation(
                turns: _popoverOpen ? 0.5 : 0.0,
                duration: FocusableInteractiveControl.transitionDuration(
                  context,
                ),
                child: Icon(
                  FLucideIcons.chevronUp,
                  size: 15,
                  color: tokens.textTertiary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWideInlineStrip({
    required BuildContext context,
    required AppVisualTokens tokens,
    required int activeCount,
    required int attentionCount,
    required List<PlanSummary> visible,
    required int overflowCount,
  }) {
    return Material(
      // Keep this Material as the nearest ancestor of rows so ink hover/ripple
      // stays clipped inside the rounded card corners.
      color: tokens.softCard,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
        side: BorderSide(color: tokens.hairline),
      ),
      child: Column(
        key: const Key('shell.composer.activePlans'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(6, 4, 6, _expanded ? 2 : 4),
            child: Row(
              children: [
                Expanded(
                  child: FocusableInteractiveControl(
                    key: const Key('shell.composer.activePlans.toggle'),
                    button: true,
                    expanded: _expanded,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                    onTap: () => setState(() => _expanded = !_expanded),
                    builder: (context, hovered, _) => Container(
                      decoration: BoxDecoration(
                        color: hovered ? tokens.active : Colors.transparent,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusSm,
                        ),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: Row(
                        children: [
                          AnimatedDisclosureChevron(
                            expanded: _expanded,
                            size: 13,
                            color: tokens.textTertiary,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '进行中计划',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: tokens.textSecondary,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '$activeCount',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: tokens.textTertiary,
                              height: 1.2,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          if (attentionCount > 0) ...[
                            const SizedBox(width: 8),
                            Container(
                              width: 5.5,
                              height: 5.5,
                              decoration: BoxDecoration(
                                color: tokens.statusAttention,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                '$attentionCount 待处理',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: tokens.textTertiary,
                                  height: 1.2,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                if (overflowCount > 0) ...[
                  const SizedBox(width: 6),
                  CompactInteractiveChip(
                    key: const Key('shell.composer.activePlans.more'),
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    semanticLabel: '还有 $overflowCount 个进行中计划 · 查看全部',
                    onTap: widget.onOpenAllPlans,
                    builder: (context, hovered, _) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: hovered ? tokens.active : Colors.transparent,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '还有 $overflowCount 个进行中计划 · 查看全部',
                            style: TextStyle(
                              fontSize: 11,
                              color: tokens.textTertiary,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            FLucideIcons.chevronRight,
                            size: 12,
                            color: tokens.textTertiary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          AnimatedDisclosure(
            expanded: _expanded,
            builder: (_) => Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < visible.length; i++) ...[
                    if (i > 0) const SizedBox(height: 2),
                    _ActivePlanRow(
                      plan: visible[i],
                      mutating: widget.plans.mutating,
                      pendingQuestions: widget.plans.pendingHumanQuestionsFor(
                        visible[i].id,
                      ),
                      onOpen: () => widget.onOpenPlan(visible[i].id),
                      onCite: () => widget.onCitePlan(visible[i].slug),
                      onAccept: () => widget.onAcceptPlan(visible[i].id),
                      onExecute: () => widget.onExecutePlan(visible[i].id),
                      onStartBacklog: () =>
                          widget.onStartBacklog(visible[i].id),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Two-line plan card rendered inside the narrow-pane [FPopover]:
/// line 1 gives the plan title full horizontal width; line 2 carries status,
/// progress, `@` cite button, and the inline action button.
class _ActivePlanPopoverCard extends StatelessWidget {
  final PlanSummary plan;
  final bool mutating;
  final int pendingQuestions;
  final VoidCallback onOpen;
  final VoidCallback onCite;
  final VoidCallback onAccept;
  final VoidCallback onExecute;
  final VoidCallback onStartBacklog;

  const _ActivePlanPopoverCard({
    required this.plan,
    required this.mutating,
    this.pendingQuestions = 0,
    required this.onOpen,
    required this.onCite,
    required this.onAccept,
    required this.onExecute,
    required this.onStartBacklog,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final popupColors = CompletionPopupColors.of(context);
    final tone = planSummaryStatusTone(plan);
    final statusColors = statusToneColors(tone, tokens);
    final progressText = plan.totalTaskCount > 0
        ? '${plan.completedTaskCount}/${plan.totalTaskCount}'
        : plan.stepCount > 0
        ? '${plan.stepCount}步'
        : null;

    Widget? actionWidget;
    if (plan.status == PlanStatus.pendingAcceptance) {
      actionWidget = _PlanInlineActionButton(
        key: Key('shell.composer.activePlan.accept.${plan.slug}'),
        label: '验收通过',
        disabled: mutating,
        onTap: onAccept,
      );
    } else if (plan.hasUnexpandedSteps) {
      actionWidget = _PlanInlineActionButton(
        key: Key('shell.composer.activePlan.execute.${plan.slug}'),
        label: plan.status.executionStarted ? '执行剩余步骤' : '批准并执行',
        disabled: mutating,
        onTap: onExecute,
      );
    } else if (plan.backlogTaskCount > 0) {
      actionWidget = _PlanInlineActionButton(
        key: Key('shell.composer.activePlan.startBacklog.${plan.slug}'),
        label: '启动 (${plan.backlogTaskCount})',
        disabled: mutating,
        onTap: onStartBacklog,
      );
    }

    return InkWell(
      key: Key('shell.composer.activePlan.${plan.slug}'),
      hoverColor: popupColors.hoverFill,
      onTap: onOpen,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                StatusIcon(
                  tone: tone,
                  live: plan.sessionActive,
                  size: 14,
                  slotSize: 16,
                  iconOverride: planSummaryStatusIcon(plan),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    plan.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: tokens.textPrimary,
                      height: 1.25,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 22),
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (pendingQuestions > 0) ...[
                          Flexible(
                            child: Container(
                              key: Key(
                                'shell.composer.activePlan.pendingQuestion.${plan.slug}',
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.dangerSurface,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusXs,
                                ),
                              ),
                              child: Text(
                                '待你回答',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  height: 1.2,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.dangerText,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: plan.status.label,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    color: statusColors.text,
                                    height: 1.2,
                                  ),
                                ),
                                if (progressText != null) ...[
                                  TextSpan(
                                    text: ' · $progressText',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: tokens.textTertiary,
                                      height: 1.2,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppIconButton.compact(
                          key: Key(
                            'shell.composer.activePlan.cite.${plan.slug}',
                          ),
                          semanticLabel: '在输入框引用 @plan:${plan.slug}',
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                          constraints: const BoxConstraints.tightFor(
                            width: 24,
                            height: 24,
                          ),
                          padding: EdgeInsets.zero,
                          onPress: onCite,
                          child: Icon(
                            FLucideIcons.atSign,
                            size: 13,
                            color: tokens.textTertiary,
                          ),
                        ),
                        const SizedBox(width: 4),
                        if (actionWidget != null)
                          actionWidget
                        else
                          SizedBox(
                            width: 18,
                            child: Center(
                              child: Icon(
                                FLucideIcons.chevronRight,
                                size: 13.5,
                                color: tokens.textTertiary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActivePlanRow extends StatelessWidget {
  final PlanSummary plan;
  final bool mutating;
  final int pendingQuestions;
  final VoidCallback onOpen;
  final VoidCallback onCite;
  final VoidCallback onAccept;
  final VoidCallback onExecute;
  final VoidCallback onStartBacklog;

  const _ActivePlanRow({
    required this.plan,
    required this.mutating,
    this.pendingQuestions = 0,
    required this.onOpen,
    required this.onCite,
    required this.onAccept,
    required this.onExecute,
    required this.onStartBacklog,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final tone = planSummaryStatusTone(plan);
    final statusColors = statusToneColors(tone, tokens);
    final progressText = plan.totalTaskCount > 0
        ? '${plan.completedTaskCount}/${plan.totalTaskCount}'
        : plan.stepCount > 0
        ? '${plan.stepCount}步'
        : null;
    final titleStyle = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w500,
      color: tokens.textPrimary,
      // Match the sidebar plan row: a 1.25 box rounds to 16px and pushes
      // PingFang's Han ink ~0.6px below the row centre next to the centred
      // status icon; a natural (1.0) box keeps it within ~0.1px.
      height: 1.0,
      leadingDistribution: TextLeadingDistribution.even,
    );

    Widget? actionWidget;
    if (plan.status == PlanStatus.pendingAcceptance) {
      actionWidget = _PlanInlineActionButton(
        key: Key('shell.composer.activePlan.accept.${plan.slug}'),
        label: '验收通过',
        disabled: mutating,
        onTap: onAccept,
      );
    } else if (plan.hasUnexpandedSteps) {
      actionWidget = _PlanInlineActionButton(
        key: Key('shell.composer.activePlan.execute.${plan.slug}'),
        label: plan.status.executionStarted ? '执行剩余步骤' : '批准并执行',
        disabled: mutating,
        onTap: onExecute,
      );
    } else if (plan.backlogTaskCount > 0) {
      actionWidget = _PlanInlineActionButton(
        key: Key('shell.composer.activePlan.startBacklog.${plan.slug}'),
        label: '启动 (${plan.backlogTaskCount})',
        disabled: mutating,
        onTap: onStartBacklog,
      );
    }

    return InkWell(
      key: Key('shell.composer.activePlan.${plan.slug}'),
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      hoverColor: tokens.active,
      onTap: onOpen,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              // Fixed-width status icon keeps all plan titles aligned on the left.
              StatusIcon(
                tone: tone,
                live: plan.sessionActive,
                size: 13,
                slotSize: 16,
                iconOverride: planSummaryStatusIcon(plan),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  plan.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: titleStyle,
                ),
              ),
              if (pendingQuestions > 0) ...[
                const SizedBox(width: 8),
                Container(
                  key: Key(
                    'shell.composer.activePlan.pendingQuestion.${plan.slug}',
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.dangerSurface,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                  ),
                  child: Text(
                    '待你回答',
                    style: TextStyle(
                      fontSize: 10.5,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                      color: tokens.dangerText,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 10),
              Text(
                plan.status.label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: statusColors.text,
                  height: 1.2,
                  leadingDistribution: TextLeadingDistribution.even,
                ),
              ),
              if (progressText != null) ...[
                Text(
                  ' · ',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: tokens.textTertiary,
                    height: 1.2,
                    leadingDistribution: TextLeadingDistribution.even,
                  ),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 28),
                  child: Text(
                    progressText,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: tokens.textTertiary,
                      height: 1.2,
                      leadingDistribution: TextLeadingDistribution.even,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 6),
              AppIconButton.compact(
                key: Key('shell.composer.activePlan.cite.${plan.slug}'),
                semanticLabel: '在输入框引用 @plan:${plan.slug}',
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                constraints: const BoxConstraints.tightFor(
                  width: 24,
                  height: 24,
                ),
                padding: EdgeInsets.zero,
                onPress: onCite,
                child: Icon(
                  FLucideIcons.atSign,
                  size: 13,
                  color: tokens.textTertiary,
                ),
              ),
              const SizedBox(width: 4),
              if (actionWidget != null)
                actionWidget
              else
                SizedBox(
                  width: 18,
                  child: Center(
                    child: Icon(
                      FLucideIcons.chevronRight,
                      size: 13.5,
                      color: tokens.textTertiary,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlanInlineActionButton extends StatefulWidget {
  final String label;
  final bool disabled;
  final VoidCallback onTap;

  const _PlanInlineActionButton({
    super.key,
    required this.label,
    required this.disabled,
    required this.onTap,
  });

  @override
  State<_PlanInlineActionButton> createState() =>
      _PlanInlineActionButtonState();
}

class _PlanInlineActionButtonState extends State<_PlanInlineActionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final baseBg = isDark ? tokens.elevated : tokens.canvas;
    final hoverBg = isDark ? tokens.borderSubtle : tokens.hover;

    return FocusableInteractiveControl(
      enabled: !widget.disabled,
      disabledMouseCursor: SystemMouseCursors.basic,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      semanticLabel: widget.label,
      onHoverChanged: (hovered) => setState(() => _hovered = hovered),
      onTap: widget.disabled ? null : widget.onTap,
      child: AnimatedContainer(
        duration: FocusableInteractiveControl.transitionDuration(context),
        constraints: const BoxConstraints(minHeight: 24),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: widget.disabled
              ? tokens.actionDisabledBg
              : _hovered
              ? hoverBg
              : baseBg,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          border: Border.all(
            color: !widget.disabled && _hovered
                ? tokens.borderFocus
                : tokens.borderSubtle,
            width: 1,
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          widget.label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: widget.disabled
                ? tokens.actionDisabledFg
                : tokens.textPrimary,
            height: 1.15,
          ),
        ),
      ),
    );
  }
}
