import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/platform/system_fonts.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/formatting.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Groups [tickets] into topological layers based on their `dependsOn` edges
/// within the provided list. Layer 0 contains tickets with no in-list
/// prerequisites; Layer k contains tickets whose prerequisites are in layers < k.
/// Any residual cycle is placed safely in a final layer.
List<List<TicketSummary>> computeDependencyLayers(List<TicketSummary> tickets) {
  if (tickets.isEmpty) return const [];
  final byId = <String, TicketSummary>{for (final t in tickets) t.id: t};
  final inDegree = <String, int>{};
  final children = <String, List<String>>{};

  for (final t in tickets) {
    final validDeps = t.dependsOn.where(byId.containsKey).toSet();
    inDegree[t.id] = validDeps.length;
    for (final dep in validDeps) {
      (children[dep] ??= []).add(t.id);
    }
  }

  final layers = <List<TicketSummary>>[];
  final placed = <String>{};
  var frontier = [
    for (final t in tickets)
      if ((inDegree[t.id] ?? 0) == 0) t,
  ];

  while (frontier.isNotEmpty) {
    layers.add(frontier);
    for (final t in frontier) {
      placed.add(t.id);
    }
    final next = <TicketSummary>[];
    for (final t in frontier) {
      for (final childId in children[t.id] ?? const <String>[]) {
        final rem = (inDegree[childId] ?? 1) - 1;
        inDegree[childId] = rem;
        if (rem == 0 && !placed.contains(childId)) {
          final child = byId[childId];
          if (child != null) next.add(child);
        }
      }
    }
    frontier = next;
  }

  final remaining = [
    for (final t in tickets)
      if (!placed.contains(t.id)) t,
  ];
  if (remaining.isNotEmpty) {
    layers.add(remaining);
  }
  return layers;
}

/// Topological Dependency Plan view (`依赖拓扑`) hosted inside Plans.
class BoardDependencyPlanView extends StatelessWidget {
  final List<TicketSummary> tickets;
  final List<TicketSummary> allTickets;
  final bool showTokens;
  final void Function(TicketSummary ticket) onOpenTicket;
  final void Function(TicketSummary ticket) onStartBacklog;

  const BoardDependencyPlanView({
    super.key,
    required this.tickets,
    required this.allTickets,
    required this.showTokens,
    required this.onOpenTicket,
    required this.onStartBacklog,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    if (tickets.isEmpty) {
      return Center(
        key: const Key('shell.board.depsView'),
        child: Text(
          '暂无工单',
          style: theme.typography.body.sm.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
      );
    }

    final allById = <String, TicketSummary>{
      for (final t in allTickets) t.id: t,
    };
    final layers = computeDependencyLayers(tickets);

    final dividerColor = context.visualTokens.hairline;

    return SingleChildScrollView(
      key: const Key('shell.board.depsView'),
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < layers.length; i++) ...[
            if (i > 0) Container(width: 1, color: dividerColor),
            _DependencyLayerColumn(
              stageIndex: i,
              tickets: layers[i],
              allById: allById,
              showTokens: showTokens,
              onOpenTicket: onOpenTicket,
              onStartBacklog: onStartBacklog,
            ),
          ],
        ],
      ),
    );
  }
}

class _DependencyLayerColumn extends StatelessWidget {
  final int stageIndex;
  final List<TicketSummary> tickets;
  final Map<String, TicketSummary> allById;
  final bool showTokens;
  final void Function(TicketSummary ticket) onOpenTicket;
  final void Function(TicketSummary ticket) onStartBacklog;

  const _DependencyLayerColumn({
    required this.stageIndex,
    required this.tickets,
    required this.allById,
    required this.showTokens,
    required this.onOpenTicket,
    required this.onStartBacklog,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final visualTokens = context.visualTokens;
    final stageAccent = stageIndex == 0
        ? visualTokens.statusInfo
        : visualTokens.statusWarning;
    final cardBg = visualTokens.elevated;
    final cardBorder = visualTokens.borderSubtle;
    final alertAccent = visualTokens.dangerText;
    final monoMuted = buildMonoTextStyle(
      fontSize: 11.5,
      height: 1.35,
      color: visualTokens.textTertiary,
    );
    final title = stageIndex == 0
        ? '阶段 1 · 无前置'
        : '阶段 ${stageIndex + 1} · 依赖上游';
    return SizedBox(
      key: Key('shell.board.deps.layer.$stageIndex'),
      width: 310,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: stageAccent,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusMicro,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.typography.body.sm.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: stageAccent,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  '${tickets.length}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: visualTokens.textTertiary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
              itemCount: tickets.length,
              itemBuilder: (context, idx) {
                final t = tickets[idx];
                final isAlert = t.phase.needsPerson;
                final bg = isAlert ? visualTokens.alertSurface : cardBg;
                final borderColor = isAlert
                    ? visualTokens.alertBorder
                    : cardBorder;
                final dividerColor = isAlert
                    ? visualTokens.alertDivider
                    : visualTokens.hairline;
                final statusColor = t.phase.needsPerson
                    ? alertAccent
                    : t.phase.isEnded
                    ? visualTokens.statusSuccess
                    : t.phase == TicketPhase.working
                    ? visualTokens.statusInfo
                    : visualTokens.textSecondary;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: FocusableInteractiveControl(
                    key: Key('shell.board.deps.card.${t.id}'),
                    onTap: () => onOpenTicket(t),
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusMd,
                    ),
                    semanticLabel: '${t.title}，${t.phase.label}',
                    child: Container(
                      decoration: BoxDecoration(
                        color: bg,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusMd,
                        ),
                        border: Border.all(color: borderColor),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 12, 14, 11),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  t.displayTitle,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.typography.body.sm.copyWith(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    height: 1.35,
                                    color: visualTokens.textPrimary,
                                  ),
                                ),
                                if (realProjectScope(t) != null ||
                                    (t.role != null && t.role!.isNotEmpty)) ...[
                                  const SizedBox(height: 7),
                                  Row(
                                    children: [
                                      Icon(
                                        LucideIcons.gitBranch,
                                        size: 12,
                                        color: visualTokens.textTertiary,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          [
                                            if (t.shortName.isNotEmpty)
                                              t.shortName
                                            else
                                              t.id,
                                            ?realProjectScope(t),
                                            if (t.role != null &&
                                                t.role!.isNotEmpty)
                                              t.role!,
                                          ].join(' · '),
                                          style: monoMuted,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                                if (t.dependsOn.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 4,
                                    runSpacing: 4,
                                    children: [
                                      for (final depId in t.dependsOn)
                                        _DepChip(
                                          prefix: '等待',
                                          ticketId: depId,
                                          target: allById[depId],
                                        ),
                                    ],
                                  ),
                                ],
                                if (t.blocks.isNotEmpty) ...[
                                  const SizedBox(height: 5),
                                  Wrap(
                                    spacing: 4,
                                    runSpacing: 4,
                                    children: [
                                      for (final childId in t.blocks)
                                        _DepChip(
                                          prefix: '阻塞',
                                          ticketId: childId,
                                          target: allById[childId],
                                          isBlocks: true,
                                        ),
                                    ],
                                  ),
                                ],
                                if (showTokens && t.usageSummary != null) ...[
                                  const SizedBox(height: 6),
                                  Row(
                                    key: Key('shell.board.tokens.${t.id}'),
                                    children: [
                                      Icon(
                                        LucideIcons.coins,
                                        size: 12,
                                        color: visualTokens.textTertiary,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          formatTicketUsagePill(
                                            t.usageSummary!,
                                          ),
                                          style: monoMuted,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          Container(height: 1, color: dividerColor),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    t.displayPhaseLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.typography.body.xs.copyWith(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                      color: statusColor,
                                    ),
                                  ),
                                ),
                                if (t.isBacklog) ...[
                                  const SizedBox(width: 8),
                                  SaButton.custom(
                                    key: Key('shell.board.start.${t.id}'),
                                    variant: SaButtonVariant.outline,
                                    size: SaButtonSize.xs,
                                    mainAxisSize: MainAxisSize.min,
                                    onPressed: () => onStartBacklog(t),
                                    child: const Text('立即开始'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _DepChip extends StatelessWidget {
  final String prefix;
  final String ticketId;
  final TicketSummary? target;
  final bool isBlocks;

  const _DepChip({
    required this.prefix,
    required this.ticketId,
    required this.target,
    this.isBlocks = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final done = target?.phase.isInactive == true;
    final label = target != null ? target!.displayTitle : ticketId;
    final shortLabel = label.length > 18 ? '${label.substring(0, 18)}…' : label;
    final fgColor = isBlocks
        ? tokens.textSecondary
        : (done ? tokens.statusSuccess : tokens.statusWarning);
    final bgColor = isBlocks
        ? tokens.softCard
        : (done ? tokens.statusSuccessSurface : tokens.statusWarningSurface);
    final borderColor = isBlocks
        ? tokens.borderSubtle
        : (done ? tokens.statusSuccessBorder : tokens.statusWarningBorder);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
        border: Border.all(color: borderColor),
      ),
      child: Text(
        '$prefix: $shortLabel',
        style: theme.typography.body.xs.copyWith(fontSize: 11, color: fgColor),
      ),
    );
  }
}
