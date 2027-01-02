import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/platform/system_fonts.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/semantic_heading.dart';
import '../../../core/widgets/status_indicators.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../../shell/ui/ui_action_coordinator.dart';
import '../../tickets/ui/inspector/artifact_detail_dialog.dart';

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
  static const int _collapsedArtifactCount = 4;
  bool _stepReportsExpanded = false;
  bool _artifactsExpanded = false;

  @override
  void didUpdateWidget(covariant PlanExecutionDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.plan.id != widget.plan.id) {
      _stepReportsExpanded = false;
      _artifactsExpanded = false;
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
    final tokens = context.visualTokens;
    final sa = context.saTokens;
    final plan = widget.plan;
    final doneCount = plan.tasks
        .where((t) => t.phase.isEnded || t.phase.isArchived)
        .length;
    final totalCount = plan.tasks.isNotEmpty
        ? plan.tasks.length
        : plan.steps.length;
    final canCollapseArtifacts =
        plan.artifacts.length > _collapsedArtifactCount;
    final pinnedArtifact = plan.artifacts.isNotEmpty
        ? plan.artifacts.first
        : null;
    final secondaryArtifacts = plan.artifacts.length > 1
        ? (canCollapseArtifacts && !_artifactsExpanded
              ? plan.artifacts.sublist(1, _collapsedArtifactCount)
              : plan.artifacts.sublist(1))
        : const <DeliverableView>[];

    void openFile(DeliverableView d, String filePath) {
      openArtifactFileInDock(context, d, filePath, project: plan.project);
    }

    return Container(
      key: const Key('plans.detail.executionDrawer'),
      decoration: widget.embeddedInDock
          ? BoxDecoration(color: sa.surface)
          : BoxDecoration(
              color: sa.surfaceContainerLow,
              border: Border(left: BorderSide(color: sa.outlineVariant)),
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
                border: Border(bottom: BorderSide(color: sa.outlineVariant)),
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
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: sa.onSurface,
                        ),
                      ),
                    ),
                  ),
                  if (totalCount > 0)
                    Text(
                      '$doneCount/$totalCount',
                      style:
                          buildMonoTextStyle(
                            fontSize: 11.5,
                            color: sa.onSurfaceVariant,
                          ).copyWith(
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
              padding: const EdgeInsets.all(14),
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
                  const SizedBox(height: 12),
                ],
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '核心产物 (${plan.artifacts.length})',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: sa.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (canCollapseArtifacts)
                        FocusableInteractiveControl(
                          key: const Key('plans.detail.artifacts.expandToggle'),
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusXs,
                          ),
                          onTap: () => setState(
                            () => _artifactsExpanded = !_artifactsExpanded,
                          ),
                          builder: (_, hovered, _) => SaAnimatedSurface.overlay(
                            washColor: sa.hoverOverlay,
                            active: hovered,
                            borderRadius: BorderRadius.circular(
                              SaTokens.radiusXs,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            child: Text(
                              _artifactsExpanded
                                  ? '收起'
                                  : '展开全部 ${plan.artifacts.length} 项',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: hovered
                                    ? sa.onSurface
                                    : sa.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (pinnedArtifact == null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      '暂无核心产出。',
                      style: TextStyle(
                        fontSize: 12,
                        color: sa.onSurfaceVariant,
                      ),
                    ),
                  )
                else ...[
                  ArtifactListRow(
                    deliverable: pinnedArtifact,
                    showTicketId: true,
                    style: ArtifactListRowStyle.pinned,
                    onOpenFilePath: (p) => openFile(pinnedArtifact, p),
                    onTap: () => showArtifactDetailDialog(
                      context,
                      resolvePlanArtifactForDialog(plan, pinnedArtifact),
                      planId: plan.id,
                      onOpenFilePath: (p) => openFile(pinnedArtifact, p),
                    ),
                  ),
                  if (secondaryArtifacts.isNotEmpty)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: sa.outlineVariant),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final d in secondaryArtifacts)
                            ArtifactListRow(
                              deliverable: d,
                              showTicketId: true,
                              style: ArtifactListRowStyle.hairline,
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
                if (plan.stepReports.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  FocusableInteractiveControl(
                    key: const Key('plans.detail.artifacts.stepReportsToggle'),
                    borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                    expanded: _stepReportsExpanded,
                    onTap: () => setState(
                      () => _stepReportsExpanded = !_stepReportsExpanded,
                    ),
                    builder: (_, hovered, _) => SaAnimatedSurface.overlay(
                      washColor: sa.hoverOverlay,
                      active: hovered,
                      borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          AnimatedDisclosureChevron(
                            expanded: _stepReportsExpanded,
                            size: 13,
                            color: sa.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '步骤过程报告 (${plan.stepReports.length})',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: hovered
                                    ? sa.onSurface
                                    : sa.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  AnimatedDisclosure(
                    expanded: _stepReportsExpanded,
                    builder: (_) => DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: sa.outlineVariant),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final d in plan.stepReports)
                            ArtifactListRow(
                              deliverable: d,
                              showTicketId: true,
                              muted: true,
                              style: ArtifactListRowStyle.hairline,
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
                  ),
                ],
                const SizedBox(height: 18),
                // Task list section
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Text(
                        '任务列表',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: sa.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '(${plan.tasks.length})',
                        style:
                            buildMonoTextStyle(
                              fontSize: 11.5,
                              color: sa.onSurfaceVariant,
                            ).copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                      ),
                    ],
                  ),
                ),
                if (plan.tasks.isEmpty)
                  Text(
                    '尚未生成关联任务，点击顶部「批准并执行」即可展开步骤。',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: sa.onSurfaceVariant,
                    ),
                  )
                else
                  DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: sa.outlineVariant)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (idx, t) in plan.tasks.indexed)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              border: idx < plan.tasks.length - 1
                                  ? Border(
                                      bottom: BorderSide(
                                        color: sa.outlineVariant,
                                      ),
                                    )
                                  : null,
                            ),
                            child: FocusableInteractiveControl(
                              key: Key('plans.detail.task.${t.id}'),
                              borderRadius: BorderRadius.circular(
                                SaTokens.radiusXs,
                              ),
                              onTap: () => widget.onOpenTicket(t.id),
                              builder: (_, hovered, _) =>
                                  SaAnimatedSurface.overlay(
                                    washColor: sa.hoverOverlay,
                                    active: hovered,
                                    borderRadius: BorderRadius.circular(
                                      SaTokens.radiusXs,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                      vertical: 9,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.center,
                                          children: [
                                            StatusDot(
                                              tone: _taskTone(t.phase),
                                              size: 7,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                t.displayTitle,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w500,
                                                  color: sa.onSurface,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 5),
                                        Row(
                                          children: [
                                            const SizedBox(width: 15),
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
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: buildMonoTextStyle(
                                                    fontSize: 11,
                                                    color: sa.onSurfaceVariant,
                                                  ),
                                                ),
                                              ),
                                            if (t.isBacklog) ...[
                                              const SizedBox(width: 6),
                                              SaButton.custom(
                                                variant:
                                                    SaButtonVariant.primary,
                                                size: SaButtonSize.xs,
                                                mainAxisSize: MainAxisSize.min,
                                                onPressed: () => widget
                                                    .onStartBacklogTicket(t),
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
                      ],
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
