import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/formatting.dart';
import '../../../../core/widgets/status_indicators.dart';

String formatRemainingSnoozeShort(int? snoozedUntil) {
  if (snoozedUntil == null) return '';
  final diffMs = snoozedUntil - DateTime.now().millisecondsSinceEpoch;
  if (diffMs <= 0) return '即将恢复';
  final minutes = (diffMs / 60000).ceil();
  if (minutes < 60) return '${minutes}m后';
  final hours = (diffMs / 3600000).ceil();
  if (hours < 48) return '${hours}h后';
  final days = (diffMs / (24 * 3600000)).ceil();
  return '${days}d后';
}

/// Renders a pending-decision Plan inside the Work stage's `待你决定` / `已暂缓`
/// sections so the top-right attention pill matches every counted entity.
class WorkAttentionPlanCard extends StatelessWidget {
  final PlanSummary plan;
  final bool compact;
  final int pendingQuestionCount;
  final VoidCallback onTap;
  final ValueChanged<Duration>? onSnooze;
  final VoidCallback? onUnsnooze;

  const WorkAttentionPlanCard({
    super.key,
    required this.plan,
    this.compact = false,
    this.pendingQuestionCount = 0,
    required this.onTap,
    this.onSnooze,
    this.onUnsnooze,
  });

  String? _buildPreview() {
    final reapproval = plan.pendingReapprovalReason?.trim();
    if (reapproval != null && reapproval.isNotEmpty) {
      return reapproval;
    }
    if (pendingQuestionCount > 0) {
      return '有 $pendingQuestionCount 个待回答的问题';
    }
    final summary = plan.summary.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (summary.isNotEmpty) {
      return summary;
    }
    if (plan.totalTaskCount > 0) {
      return '已完成 ${plan.completedTaskCount}/${plan.totalTaskCount} 个任务';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final project = plan.project?.trim();
    final title = plan.title.trim().isNotEmpty ? plan.title.trim() : plan.slug;
    final elapsed = formatCompactElapsed(
      plan.updatedAt > 0
          ? plan.updatedAt
          : (plan.createdAt > 0 ? plan.createdAt : null),
    );
    final statusLabel = plan.status.needsPerson
        ? '计划 · ${plan.status.label}'
        : '计划 · 待回答';

    if (compact) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: _CompactPlanCardSurface(
          normalColor: tokens.card,
          hoverColor: tokens.hover,
          borderColor: tokens.borderSubtle,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: FocusableInteractiveControl(
                  key: Key('shell.planAttentionTile.${plan.id}'),
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                  semanticLabel: '$statusLabel：$title',
                  onTap: onTap,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      const StatusIcon(
                        tone: StatusTone.attention,
                        size: 13,
                        slotSize: 13,
                        iconOverride: LucideIcons.listChecks,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: tokens.textSecondary,
                            height: 1.25,
                          ),
                        ),
                      ),
                      if (onUnsnooze != null && plan.snoozedUntil != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          formatRemainingSnoozeShort(plan.snoozedUntil),
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11,
                            color: tokens.textTertiary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (onUnsnooze != null) ...[
                const SizedBox(width: 6),
                EditorialGhostAction(
                  key: Key('shell.planAttentionTile.unsnooze.${plan.id}'),
                  label: '恢复提醒',
                  compact: true,
                  foregroundColor: tokens.textPrimary,
                  onTap: onUnsnooze,
                ),
              ],
            ],
          ),
        ),
      );
    }

    final sa = context.saTokens;
    final monoMeta = buildMonoTextStyle(
      fontSize: 11,
      height: 1.3,
      color: sa.onSurfaceVariant,
    );
    final preview = _buildPreview();
    return FocusableInteractiveControl(
      key: Key('shell.planAttentionTile.${plan.id}'),
      borderRadius: BorderRadius.circular(SaTokens.radiusSm),
      semanticLabel: '$statusLabel：$title',
      onTap: onTap,
      builder: (context, hovered, focused) => SaAnimatedSurface(
        baseColor: sa.surface,
        color: sa.surface,
        borderColor: (hovered || focused) ? sa.outline : sa.outlineVariant,
        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Flexible(
                  child: SaBadge(
                    label: statusLabel,
                    variant: SaBadgeVariant.warning,
                    mono: true,
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
                      plan.slug.isNotEmpty ? plan.slug : 'PLAN-${plan.id}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoMeta.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: SaTypography.weightMedium,
                color: sa.onSurface,
                height: 18 / 13,
              ),
            ),
            if (preview != null) ...[
              const SizedBox(height: 4),
              Text(
                preview,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: sa.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    [
                      if (project != null && project.isNotEmpty) '@$project',
                      if (plan.totalTaskCount > 0)
                        '${plan.completedTaskCount}/${plan.totalTaskCount}',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: monoMeta.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (onSnooze != null) ...[
                  const SizedBox(width: 6),
                  EditorialSnoozeMenu(
                    triggerKey: Key(
                      'shell.planAttentionTile.snoozeTrigger.${plan.id}',
                    ),
                    key4h: Key('shell.planAttentionTile.snooze.4h.${plan.id}'),
                    key1d: Key('shell.planAttentionTile.snooze.1d.${plan.id}'),
                    key3d: Key('shell.planAttentionTile.snooze.3d.${plan.id}'),
                    compact: true,
                    onSnooze: onSnooze!,
                  ),
                ],
                if (elapsed != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    elapsed,
                    style: monoMeta.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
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
}

/// Renders a standalone pending Question or Control Proposal from the main
/// session conversation inside the Work stage's `待你决定` column so every
/// item counted by `shell.header.needsPersonPill` is visible and actionable.
class WorkAttentionConversationCard extends StatelessWidget {
  final Key cardKey;
  final String statusLabel;
  final String title;
  final String? preview;
  final String? project;
  final IconData icon;
  final VoidCallback onTap;

  const WorkAttentionConversationCard({
    super.key,
    required this.cardKey,
    required this.statusLabel,
    required this.title,
    this.preview,
    this.project,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final monoMeta = buildMonoTextStyle(
      fontSize: 11,
      height: 1.3,
      color: sa.onSurfaceVariant,
    );
    return FocusableInteractiveControl(
      key: cardKey,
      borderRadius: BorderRadius.circular(SaTokens.radiusSm),
      semanticLabel: '$statusLabel：$title',
      onTap: onTap,
      builder: (context, hovered, focused) => SaAnimatedSurface(
        baseColor: sa.surface,
        color: sa.surface,
        borderColor: (hovered || focused) ? sa.outline : sa.outlineVariant,
        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Flexible(
                  child: SaBadge(
                    label: statusLabel,
                    variant: SaBadgeVariant.warning,
                    mono: true,
                  ),
                ),
                if (project != null && project!.trim().isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Text(
                        '@${project!.trim()}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: monoMeta,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: SaTypography.weightMedium,
                color: sa.onSurface,
                height: 18 / 13,
              ),
            ),
            if (preview != null && preview!.trim().isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                preview!.trim(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: sa.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              '前往主会话处理 →',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: SaTypography.weightMedium,
                color: sa.tertiary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Renders explicit overflow banners inside Work whenever active search or
/// project-scope filtering hides unsnoozed pending-decision items.
class WorkAttentionOverflowBanners extends StatelessWidget {
  final int hiddenSearchAttentionCount;
  final int hiddenOtherProjectAttentionCount;
  final VoidCallback onClearSearch;
  final VoidCallback onClearProjectScope;

  const WorkAttentionOverflowBanners({
    super.key,
    required this.hiddenSearchAttentionCount,
    required this.hiddenOtherProjectAttentionCount,
    required this.onClearSearch,
    required this.onClearProjectScope,
  });

  @override
  Widget build(BuildContext context) {
    if (hiddenSearchAttentionCount <= 0 &&
        hiddenOtherProjectAttentionCount <= 0) {
      return const SizedBox.shrink();
    }
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hiddenSearchAttentionCount > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: FocusableInteractiveControl(
                key: const Key('shell.work.hiddenSearchAttentionBanner'),
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                semanticLabel:
                    '当前有 $hiddenSearchAttentionCount 项待你决定被搜索隐藏，点击清除搜索',
                onTap: onClearSearch,
                // live-region-static
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.dangerSurface,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                    border: Border.all(color: tokens.alertBorder),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.bellRing,
                        size: 13,
                        color: tokens.dangerText,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '当前有 $hiddenSearchAttentionCount 项待你决定被搜索隐藏',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: tokens.dangerText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '清除搜索',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: tokens.dangerText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (hiddenOtherProjectAttentionCount > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: FocusableInteractiveControl(
                key: const Key('shell.work.hiddenOtherProjectAttentionBanner'),
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                semanticLabel:
                    '其他项目还有 $hiddenOtherProjectAttentionCount 项待你决定，点击查看全部项目',
                onTap: onClearProjectScope,
                // live-region-static
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.dangerSurface,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                    border: Border.all(color: tokens.alertBorder),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.bellRing,
                        size: 13,
                        color: tokens.dangerText,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '其他项目还有 $hiddenOtherProjectAttentionCount 项待你决定',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: tokens.dangerText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '查看全部项目',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: tokens.dangerText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CompactPlanCardSurface extends StatefulWidget {
  final Color normalColor;
  final Color hoverColor;
  final Color borderColor;
  final Widget child;

  const _CompactPlanCardSurface({
    required this.normalColor,
    required this.hoverColor,
    required this.borderColor,
    required this.child,
  });

  @override
  State<_CompactPlanCardSurface> createState() =>
      _CompactPlanCardSurfaceState();
}

class _CompactPlanCardSurfaceState extends State<_CompactPlanCardSurface> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      opaque: false,
      onEnter: (_) {
        if (!_hovered && mounted) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered && mounted) setState(() => _hovered = false);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: _hovered ? widget.hoverColor : widget.normalColor,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          border: Border.all(color: widget.borderColor),
        ),
        child: widget.child,
      ),
    );
  }
}
