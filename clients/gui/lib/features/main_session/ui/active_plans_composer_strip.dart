import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../plans/state/plans_bloc.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/status_indicators.dart';

/// Compact horizontal scrollable pill strip directly above the Main Session
/// composer displaying up to [maxVisiblePlans] active plans (`.active-plans-strip`).
class ActivePlansComposerStrip extends StatelessWidget {
  static const int maxVisiblePlans = 3;
  static const double narrowPopoverBreakpoint = 480.0;

  final PlansState plans;
  final ValueChanged<String> onCitePlan;
  final ValueChanged<int> onOpenPlan;
  final VoidCallback onOpenAllPlans;
  final ValueChanged<int> onAcceptPlan;
  final ValueChanged<int> onExecutePlan;
  final ValueChanged<int> onStartBacklog;

  /// Optional external signal retained for caller compatibility.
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
  Widget build(BuildContext context) {
    final active = plans.plans.where((p) => p.status.isActive).toList()
      ..sort((a, b) {
        final byTime = b.updatedAt.compareTo(a.updatedAt);
        if (byTime != 0) return byTime;
        return b.id.compareTo(a.id);
      });
    if (active.isEmpty) return const SizedBox.shrink();

    final visible = active.take(maxVisiblePlans).toList();
    final overflowCount = active.length - visible.length;
    final sa = context.saTokens;
    final hPad = MediaQuery.sizeOf(context).width < 600 ? 14.0 : 24.0;

    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 4),
      child: Align(
        alignment: Alignment.center,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: AppVisualTokens.readingMaxWidth,
          ),
          child: SizedBox(
            key: const Key('shell.composer.activePlans'),
            width: double.infinity,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  for (var i = 0; i < visible.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    _ActivePlanRow(
                      plan: visible[i],
                      mutating: plans.mutating,
                      pendingQuestions: plans.pendingHumanQuestionsFor(
                        visible[i].id,
                      ),
                      onOpen: () => onOpenPlan(visible[i].id),
                      onCite: () => onCitePlan(visible[i].slug),
                      onAccept: () => onAcceptPlan(visible[i].id),
                      onExecute: () => onExecutePlan(visible[i].id),
                      onStartBacklog: () => onStartBacklog(visible[i].id),
                    ),
                  ],
                  if (overflowCount > 0) ...[
                    const SizedBox(width: 6),
                    CompactInteractiveChip(
                      key: const Key('shell.composer.activePlans.more'),
                      borderRadius: BorderRadius.circular(SaTokens.radiusFull),
                      semanticLabel: '还有 $overflowCount 个进行中计划 · 查看全部',
                      onTap: onOpenAllPlans,
                      builder: (_, hovered, _) => SaAnimatedSurface.overlay(
                        washColor: sa.hoverOverlay,
                        active: hovered,
                        borderRadius: BorderRadius.circular(
                          SaTokens.radiusFull,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '还有 $overflowCount 个进行中计划 · 查看全部',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: hovered
                                    ? sa.onSurface
                                    : sa.onSurfaceVariant,
                                height: 1.2,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              LucideIcons.chevronRight,
                              size: 12,
                              color: sa.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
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
    final sa = context.saTokens;
    final tone = planSummaryStatusTone(plan);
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

    final radius = BorderRadius.circular(AppVisualTokens.radiusLg);
    return Material(
      color: sa.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: sa.outlineVariant),
      ),
      child: FocusableInteractiveControl(
        key: Key('shell.composer.activePlan.${plan.slug}'),
        borderRadius: radius,
        excludeSemantics: false,
        onTap: onOpen,
        builder: (context, hovered, _) => DecoratedBox(
          decoration: BoxDecoration(
            color: hovered ? sa.surfaceContainer : Colors.transparent,
            borderRadius: radius,
          ),
          child: AppTooltip(
            message: '${plan.title} · ${plan.status.label}',
            excludeFromSemantics: true,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 28),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StatusDot(tone: tone, size: 7),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 120),
                      child: Text(
                        plan.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: sa.onSurface,
                          height: 1.15,
                          leadingDistribution: TextLeadingDistribution.even,
                        ),
                      ),
                    ),
                    if (pendingQuestions > 0) ...[
                      const SizedBox(width: 6),
                      Container(
                        key: Key(
                          'shell.composer.activePlan.pendingQuestion.${plan.slug}',
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: sa.badgeErrorBg,
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusXs,
                          ),
                        ),
                        child: Text(
                          '待你回答',
                          style: TextStyle(
                            fontSize: 10,
                            height: 1.2,
                            fontWeight: FontWeight.w600,
                            color: sa.badgeErrorFg,
                          ),
                        ),
                      ),
                    ],
                    if (progressText != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        progressText,
                        style: TextStyle(
                          fontSize: 11,
                          color: sa.onSurfaceVariant,
                          height: 1.15,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                    const SizedBox(width: 4),
                    AppIconButton.compact(
                      key: Key('shell.composer.activePlan.cite.${plan.slug}'),
                      semanticLabel: '在输入框引用 @plan:${plan.slug}',
                      borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                      constraints: const BoxConstraints.tightFor(
                        width: 24,
                        height: 24,
                      ),
                      padding: EdgeInsets.zero,
                      onPress: onCite,
                      child: Icon(
                        LucideIcons.atSign,
                        size: 12,
                        color: sa.onSurfaceVariant,
                      ),
                    ),
                    if (actionWidget != null) ...[
                      const SizedBox(width: 4),
                      actionWidget,
                    ],
                  ],
                ),
              ),
            ),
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
