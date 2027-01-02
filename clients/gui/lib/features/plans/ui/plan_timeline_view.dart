import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/ui_labels.dart';
import '../../../core/platform/system_fonts.dart';

/// Vertical timeline view for a Plan's status & lifecycle history.
///
/// Refined Linear/ChatGPT-style activity feed (DESIGN.md): ultra-fine 1px
/// hairline rail, soft circular icon-badge nodes (no harsh solid balls), and
/// frameless open rows rendered directly on the canvas.
class PlanTimelineView extends StatelessWidget {
  final List<PlanTimelineEntry> timeline;
  final List<PlanStepView> steps;
  final List<TicketSummary> tasks;

  const PlanTimelineView({
    super.key,
    required this.timeline,
    this.steps = const [],
    this.tasks = const [],
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    if (timeline.isEmpty) {
      return Center(
        key: const Key('plans.detail.timelineView'),
        child: Text(
          '暂无状态流转记录。',
          style: theme.typography.body.sm.copyWith(
            color: context.visualTokens.textTertiary,
          ),
        ),
      );
    }

    final stepByKey = <String, PlanStepView>{
      for (final s in steps) s.stepKey: s,
    };
    final stepByTicketId = <String, PlanStepView>{
      for (final s in steps)
        if (s.ticketId != null && s.ticketId!.isNotEmpty) s.ticketId!: s,
    };
    final taskById = <String, TicketSummary>{for (final t in tasks) t.id: t};

    final ordered = timeline.reversed.toList();
    return ListView.builder(
      key: const Key('plans.detail.timelineView'),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      itemCount: ordered.length,
      itemBuilder: (ctx, index) {
        final item = ordered[index];
        final isFirst = index == 0;
        final isLast = index == ordered.length - 1;
        final dataStepKey = item.data['stepKey']?.toString().trim();
        final ticketStep = item.ticketId != null
            ? stepByTicketId[item.ticketId!]
            : null;
        final stepKey = (dataStepKey != null && dataStepKey.isNotEmpty)
            ? dataStepKey
            : ticketStep?.stepKey;
        final matchedStep =
            (stepKey != null ? stepByKey[stepKey] : null) ?? ticketStep;
        final matchedTask = item.ticketId != null
            ? taskById[item.ticketId!]
            : null;
        final stepTitle = matchedStep?.title ?? matchedTask?.displayTitle;
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _TimelineRow(
              item: item,
              isFirst: isFirst,
              isLast: isLast,
              stepKey: stepKey,
              stepTitle: stepTitle,
            ),
          ),
        );
      },
    );
  }
}

/// Visual classification of one timeline entry into its node treatment.
typedef _NodeVisual = ({
  Color fill,
  Color ring,
  Color iconColor,
  IconData icon,
  bool milestone,
});

class _TimelineRow extends StatelessWidget {
  final PlanTimelineEntry item;
  final bool isFirst;
  final bool isLast;
  final String? stepKey;
  final String? stepTitle;

  const _TimelineRow({
    required this.item,
    required this.isFirst,
    required this.isLast,
    this.stepKey,
    this.stepTitle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final node = _nodeVisualFor(tokens, item);
    final label = planTimelineEventLabel(item.kind);
    final transition = planTimelineTransitionText(item.data);
    final metaSegments = planTimelineMetadataSegments(item.data);
    final to = item.data['to']?.toString();

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Ultra-fine 1px hairline rail with a 3px gap above/below the node.
          SizedBox(
            width: 24,
            child: Column(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: node.fill,
                    border: Border.all(color: node.ring),
                  ),
                  alignment: Alignment.center,
                  child: Icon(node.icon, size: 11, color: node.iconColor),
                ),
                if (!isLast)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Container(width: 1, color: tokens.hairline),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          // Frameless open activity row rendered directly on the canvas.
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 22),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                label,
                                style: theme.typography.body.sm.copyWith(
                                  fontSize: 13.5,
                                  fontWeight: node.milestone
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: tokens.textPrimary,
                                  height: 1.3,
                                ),
                              ),
                              if (stepKey != null && stepKey!.isNotEmpty)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.hover,
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusXs,
                                    ),
                                  ),
                                  child: Text(
                                    stepKey!,
                                    style: buildMonoTextStyle(
                                      base: theme.typography.body.xs,
                                      fontSize: 11.5,
                                      color: tokens.textSecondary,
                                      height: 1.3,
                                    ),
                                  ),
                                ),
                              if (transition != null)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _transitionFill(tokens, to),
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusFull,
                                    ),
                                  ),
                                  child: Text(
                                    transition,
                                    style: theme.typography.body.xs.copyWith(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: _transitionFg(tokens, to),
                                      height: 1.3,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          formatTimestampShort(item.at),
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11.5,
                            color: tokens.textTertiary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (stepTitle != null && stepTitle!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        stepTitle!,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 13,
                          color: tokens.textSecondary,
                          height: 1.4,
                        ),
                      ),
                    ),
                  if (metaSegments.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        children: [
                          for (final seg in metaSegments)
                            Text(
                              seg,
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 12,
                                color: tokens.textTertiary,
                                height: 1.35,
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static Color _transitionFill(AppVisualTokens tokens, String? to) {
    if (to == 'completed') {
      return tokens.statusSuccessSurface;
    }
    if (to == 'needs_attention' || to == 'cancelled') {
      return tokens.dangerSurface;
    }
    return tokens.hover;
  }

  static Color _transitionFg(AppVisualTokens tokens, String? to) {
    if (to == 'completed') return tokens.statusSuccess;
    if (to == 'needs_attention' || to == 'cancelled') {
      return tokens.dangerText;
    }
    return tokens.textSecondary;
  }

  static _NodeVisual _nodeVisualFor(
    AppVisualTokens tokens,
    PlanTimelineEntry item,
  ) {
    final to = item.data['to']?.toString();

    // Completed / accepted / ended: soft emerald tint.
    if (item.kind == 'plan.accepted' ||
        item.kind == 'ticket.ended' ||
        to == 'completed') {
      return (
        fill: tokens.statusSuccessSurface,
        ring: tokens.statusSuccessBorder,
        iconColor: tokens.statusSuccess,
        icon: LucideIcons.check,
        milestone: true,
      );
    }

    // Attention / cancelled / stopped: soft danger surface.
    if (item.kind == 'plan.cancelled' ||
        item.kind == 'ticket.stopped' ||
        to == 'needs_attention' ||
        to == 'cancelled') {
      return (
        fill: tokens.dangerSurface,
        ring: tokens.dangerBorder,
        iconColor: tokens.dangerText,
        icon: LucideIcons.circleAlert,
        milestone: true,
      );
    }

    // Task / execution milestones: crisp tokens.card badge.
    final milestoneIcons = switch (item.kind) {
      'plan.executed' => LucideIcons.sparkles,
      'ticket.created' => LucideIcons.plus,
      'ticket.started' => LucideIcons.play,
      'ticket.unblocked' => LucideIcons.play,
      'plan.created' => LucideIcons.plus,
      'plan.saved_by_role' => LucideIcons.fileText,
      _ => null,
    };
    if (milestoneIcons != null) {
      return (
        fill: tokens.card,
        ring: tokens.borderSubtle,
        iconColor: tokens.textPrimary,
        icon: milestoneIcons,
        milestone: true,
      );
    }

    // Routine status changes / updates / archived: quiet canvas badge.
    final routineIcon = switch (item.kind) {
      'plan.updated' => LucideIcons.pencil,
      'plan.archived' => LucideIcons.archive,
      'plan.unarchived' => LucideIcons.archive,
      'plan.status_changed' => LucideIcons.arrowRight,
      _ => LucideIcons.dot,
    };
    return (
      fill: tokens.canvas,
      ring: tokens.borderSubtle,
      iconColor: tokens.textSecondary,
      icon: routineIcon,
      milestone: false,
    );
  }
}

String planTimelineEventLabel(String kind) => switch (kind) {
  'plan.created' => '创建计划',
  'plan.saved_by_role' => '角色提交计划草案',
  'plan.updated' => '更新计划内容',
  'plan.status_changed' => '状态变更',
  'plan.executed' => '批准并展开执行',
  'plan.backlog_started' => '启动待执行任务',
  'plan.exported' => '导出 Markdown',
  'plan.accepted' => '验收通过',
  'plan.cancelled' => '取消计划',
  'plan.archived' => '归档计划',
  'plan.unarchived' => '取消归档',
  'plan.deleted' => '删除计划',
  'ticket.created' => '创建执行任务',
  'ticket.backlogged' => '加入待执行队列',
  'ticket.started' || 'ticket.unblocked' => '启动执行任务',
  'ticket.ended' => '任务结束',
  'ticket.stopped' => '停止任务',
  'role.recovered' => '重启恢复规划',
  'role.reported' => '角色汇报结果',
  _ => kind,
};

String _planTimelineStatusLabel(String raw) {
  final parsed = PlanStatus.fromWire(raw);
  return parsed == PlanStatus.unknown ? raw : parsed.label;
}

String? planTimelineTransitionText(Map<String, dynamic> data) {
  final to = data['to']?.toString();
  if (to == null || to.isEmpty) return null;
  final from = data['from']?.toString();
  if (from != null && from.isNotEmpty) {
    return '${_planTimelineStatusLabel(from)} → ${_planTimelineStatusLabel(to)}';
  }
  return '→ ${_planTimelineStatusLabel(to)}';
}

List<String> planTimelineMetadataSegments(Map<String, dynamic> data) {
  final segments = <String>[];
  final by = data['by']?.toString();
  if (by != null && by.isNotEmpty) {
    segments.add('操作人：@$by');
  }
  final role = data['role']?.toString();
  if (role != null && role.isNotEmpty) {
    segments.add('角色：@$role');
  }
  final version = data['version'];
  if (version != null) {
    segments.add('v$version');
  }
  final mode = data['mode']?.toString();
  if (mode != null && mode.isNotEmpty) {
    segments.add('模式：${mode == 'backlog' ? '仅生成任务' : '自动执行'}');
  }
  final createdCount = data['createdCount'];
  if (createdCount is num && createdCount > 0) {
    segments.add('创建 ${createdCount.toInt()} 个任务');
  }
  final startedCount = data['startedCount'];
  if (startedCount is num && startedCount > 0) {
    segments.add('启动 ${startedCount.toInt()} 个任务');
  }
  final backlogCount = data['backlogCount'];
  if (backlogCount is num && backlogCount > 0) {
    segments.add('待执行 ${backlogCount.toInt()} 个');
  }
  final project = data['project']?.toString();
  if (project != null && project.isNotEmpty) {
    segments.add('项目：$project');
  }
  final reason = data['reason']?.toString();
  if (reason != null && reason.isNotEmpty) {
    segments.add('原因：$reason');
  }
  return segments;
}
