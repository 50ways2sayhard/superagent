import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/semantic_heading.dart';
import '../../../core/widgets/status_indicators.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../../shell/ui/ui_action_coordinator.dart';
import '../../tickets/ui/inspector/artifact_detail_dialog.dart';
import '../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Resolves synthetic pinned `plan_doc` and `summary` artifact bodies locally
/// from [plan.bodyMarkdown] and [plan.completionSummary] when `plans/detail`
/// was fetched with `includeArtifactBodies: false`, avoiding extra RPCs.
DeliverableView resolvePlanArtifactForDialog(
  PlanDetailView plan,
  DeliverableView deliverable,
) {
  if (deliverable.body != null) return deliverable;
  if (deliverable.kind == 'plan_doc' && deliverable.reportId == -plan.id) {
    if (plan.bodyMarkdown.trim().isNotEmpty) {
      return deliverable.copyWithBody(plan.bodyMarkdown, hasBody: true);
    }
  } else if (deliverable.kind == 'summary' &&
      deliverable.reportId == -(plan.id * 1000 + 1)) {
    final summary = plan.completionSummary;
    if (summary != null && summary.trim().isNotEmpty) {
      return deliverable.copyWithBody(summary, hasBody: true);
    }
  }
  return deliverable;
}

/// Inline collapsible side drawer (docked when available pane width >= 940px,
/// overlay sheet below 940px) displaying core deliverables, collapsible step
/// reports, and plan tasks inside the `执行` mode of `PlanDetailPane`.
class PlanExecutionDrawer extends StatefulWidget {
  final PlanDetailView plan;
  final bool isSheet;
  final bool embeddedInDock;
  final VoidCallback? onClose;
  final ValueChanged<String> onOpenTicket;
  final ValueChanged<TicketSummary> onStartBacklogTicket;

  const PlanExecutionDrawer({
    super.key,
    required this.plan,
    this.isSheet = false,
    this.embeddedInDock = false,
    this.onClose,
    required this.onOpenTicket,
    required this.onStartBacklogTicket,
  });

  @override
  State<PlanExecutionDrawer> createState() => _PlanExecutionDrawerState();
}

class _PlanExecutionDrawerState extends State<PlanExecutionDrawer> {
  bool _stepReportsExpanded = false;

  @override
  void didUpdateWidget(covariant PlanExecutionDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.plan.id != widget.plan.id) {
      _stepReportsExpanded = false;
    }
  }

  StatusTone _taskTone(TicketPhase phase) {
    if (phase.needsPerson) return StatusTone.attention;
    if (phase.isWorking) return StatusTone.live;
    if (phase.isEnded || phase.isArchived) return StatusTone.success;
    return StatusTone.muted;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final plan = widget.plan;
    final doneCount = plan.tasks
        .where((t) => t.phase.isEnded || t.phase.isArchived)
        .length;
    final totalCount = plan.tasks.isNotEmpty
        ? plan.tasks.length
        : plan.steps.length;

    void openFile(DeliverableView d, String filePath) {
      openArtifactFileInDock(context, d, filePath, project: plan.project);
    }

    return Container(
      key: const Key('plans.detail.executionDrawer'),
      decoration: widget.embeddedInDock
          ? BoxDecoration(color: tokens.canvas)
          : BoxDecoration(
              color: tokens.panel,
              border: Border(left: BorderSide(color: tokens.hairline)),
              boxShadow: widget.isSheet ? tokens.popoverShadow : null,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          if (!widget.embeddedInDock || totalCount > 0)
            Container(
              padding: EdgeInsets.fromLTRB(
                14,
                widget.embeddedInDock ? 8 : 10,
                10,
                widget.embeddedInDock ? 8 : 10,
              ),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: tokens.hairline)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SemanticHeading(
                      level: 2,
                      child: Text(
                        widget.embeddedInDock ? '计划进度' : '计划产出与任务',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.sm.copyWith(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                  ),
                  if (totalCount > 0)
                    Text(
                      '$doneCount/$totalCount',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11.5,
                        color: tokens.textTertiary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  if (widget.isSheet && widget.onClose != null) ...[
                    const SizedBox(width: 6),
                    AppIconButton(
                      key: const Key('plans.detail.executionDrawer.close'),
                      semanticLabel: '关闭计划产出与任务抽屉',
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      onPress: widget.onClose,
                      child: const Icon(LucideIcons.x, size: 14),
                    ),
                  ],
                ],
              ),
            ),
          // Scrollable body
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(12),
              children: [
                // Core Artifacts section
                if (plan.diffTargets.isNotEmpty) ...[
                  SaButton.custom(
                    key: const Key('plans.detail.openAllDiffs'),
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    leading: const Icon(LucideIcons.fileDiff, size: 13),
                    onPressed: () {
                      final width = MediaQuery.sizeOf(context).width;
                      UiActionCoordinator.dispatch(
                        context,
                        UiActionEvent(
                          actionId: 'plan-diff-${plan.id}',
                          kind: 'open_diff',
                          label: plan.diffTargets.length > 1
                              ? 'Diff (${plan.diffTargets.length} 个仓库)'
                              : 'Diff · ${plan.diffTargets.first.displayName}',
                          at: DateTime.now().millisecondsSinceEpoch,
                          payload: {
                            'targets': plan.diffTargets
                                .map((t) => t.toJson())
                                .toList(),
                            'rootPath': plan.diffTargets.first.repoPath,
                            'planId': plan.id,
                          },
                        ),
                        sizeClass: WindowSizeClass.fromWidth(width),
                      );
                    },
                    child: Text(
                      plan.diffTargets.length > 1
                          ? '查看全部变更 (${plan.diffTargets.length} 仓库)'
                          : '查看变更 · ${plan.diffTargets.first.displayName}',
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    '核心产物 (${plan.artifacts.length})',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.textTertiary,
                    ),
                  ),
                ),
                if (plan.artifacts.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      '暂无核心产出。',
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textTertiary,
                      ),
                    ),
                  )
                else
                  for (final d in plan.artifacts)
                    ArtifactListRow(
                      deliverable: d,
                      showTicketId: true,
                      onOpenFilePath: (p) => openFile(d, p),
                      onTap: () => showArtifactDetailDialog(
                        context,
                        resolvePlanArtifactForDialog(plan, d),
                        planId: plan.id,
                        onOpenFilePath: (p) => openFile(d, p),
                      ),
                    ),
                if (plan.stepReports.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  FocusableInteractiveControl(
                    key: const Key('plans.detail.artifacts.stepReportsToggle'),
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                    expanded: _stepReportsExpanded,
                    onTap: () => setState(
                      () => _stepReportsExpanded = !_stepReportsExpanded,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.softCard,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusSm,
                        ),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      child: Row(
                        children: [
                          AnimatedDisclosureChevron(
                            expanded: _stepReportsExpanded,
                            size: 13,
                            color: tokens.textTertiary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '步骤过程报告 (${plan.stepReports.length})',
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: tokens.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  AnimatedDisclosure(
                    expanded: _stepReportsExpanded,
                    builder: (_) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(height: 6),
                        for (final d in plan.stepReports)
                          ArtifactListRow(
                            deliverable: d,
                            showTicketId: true,
                            muted: true,
                            onOpenFilePath: (p) => openFile(d, p),
                            onTap: () => showArtifactDetailDialog(
                              context,
                              resolvePlanArtifactForDialog(plan, d),
                              planId: plan.id,
                              onOpenFilePath: (p) => openFile(d, p),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Divider(
                    height: 1,
                    thickness: 1,
                    color: tokens.hairline,
                  ),
                ),
                // Task list section
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Text(
                        '任务列表',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.textTertiary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '(${plan.tasks.length})',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          color: tokens.textTertiary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                if (plan.tasks.isEmpty)
                  Text(
                    '尚未生成关联任务，点击顶部「批准并执行」即可展开步骤。',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textTertiary,
                    ),
                  )
                else
                  for (final t in plan.tasks)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Material(
                        type: MaterialType.transparency,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusSm,
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: Key('plans.detail.task.${t.id}'),
                          onTap: () => widget.onOpenTicket(t.id),
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusSm,
                          ),
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: tokens.canvas,
                              borderRadius: BorderRadius.circular(
                                AppVisualTokens.radiusSm,
                              ),
                              border: Border.all(color: tokens.hairline),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    StatusDot(
                                      tone: _taskTone(t.phase),
                                      size: 7,
                                    ),
                                    const SizedBox(width: 7),
                                    Expanded(
                                      child: Text(
                                        t.displayTitle,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.typography.body.xs
                                            .copyWith(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                              color: tokens.textPrimary,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    const SizedBox(width: 14),
                                    StatusBadge(
                                      tone: _taskTone(t.phase),
                                      label: t.displayPhaseLabel,
                                    ),
                                    const Spacer(),
                                    if (t.role != null &&
                                        t.role!.trim().isNotEmpty)
                                      Flexible(
                                        child: Text(
                                          '@${t.role}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: buildMonoTextStyle(
                                            base: theme.typography.body.xs,
                                            fontSize: 11,
                                            color: tokens.textTertiary,
                                          ),
                                        ),
                                      ),
                                    if (t.isBacklog) ...[
                                      const SizedBox(width: 6),
                                      SaButton.custom(
                                        variant: SaButtonVariant.primary,
                                        size: SaButtonSize.xs,
                                        mainAxisSize: MainAxisSize.min,
                                        onPressed: () =>
                                            widget.onStartBacklogTicket(t),
                                        child: const Text('启动'),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
