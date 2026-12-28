import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/formatting.dart';
import '../../../../core/widgets/role_avatar.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../../core/widgets/ticket_worker_chip.dart';
import '../../../conversation/ui/activity_widgets.dart';

/// Semantic Eta-inspired visual tokens for a ticket's current status.
typedef TicketStatusVisual = ({
  Color dotColor,
  IconData icon,
  String label,
  Color tagBg,
  Color tagFg,
  Key dotKey,
  bool isWorking,
});

TicketStatusVisual ticketStatusVisual(
  TicketSummary ticket, {
  required AppVisualTokens tokens,
}) {
  final phase = ticket.phase;
  final id = ticket.id;
  final tone = ticketStatusTone(ticket);
  final toneColors = statusToneColors(tone, tokens);

  if (phase == TicketPhase.personReview) {
    return (
      dotColor: toneColors.color,
      icon: FLucideIcons.circleDashedCheck,
      label: '待验收',
      tagBg: tokens.dangerSurface,
      tagFg: toneColors.text,
      dotKey: Key('shell.ticketTile.dot.person.$id'),
      isWorking: false,
    );
  }
  if (phase == TicketPhase.personFailed) {
    return (
      dotColor: toneColors.color,
      icon: FLucideIcons.circleAlert,
      label: '异常',
      tagBg: tokens.dangerSurface,
      tagFg: toneColors.text,
      dotKey: Key('shell.ticketTile.dot.person.$id'),
      isWorking: false,
    );
  }
  if (phase.needsPerson) {
    return (
      dotColor: toneColors.color,
      icon: FLucideIcons.bellRing,
      label: ticket.displayPhaseLabel,
      tagBg: tokens.dangerSurface,
      tagFg: toneColors.text,
      dotKey: Key('shell.ticketTile.dot.person.$id'),
      isWorking: false,
    );
  }
  if (phase == TicketPhase.working) {
    return (
      dotColor: toneColors.color,
      icon: FLucideIcons.play,
      label: '执行中',
      tagBg: tokens.statusSuccessSurface,
      tagFg: toneColors.text,
      dotKey: Key('shell.ticketTile.dot.working.$id'),
      isWorking: true,
    );
  }
  if (phase == TicketPhase.ended) {
    return (
      dotColor: toneColors.color,
      icon: FLucideIcons.check,
      label: '已结束',
      tagBg: tokens.statusSuccessSurface,
      tagFg: toneColors.text,
      dotKey: Key('shell.ticketTile.dot.ended.$id'),
      isWorking: false,
    );
  }
  if (phase == TicketPhase.archived) {
    return (
      dotColor: toneColors.color,
      icon: FLucideIcons.archive,
      label: '已归档',
      tagBg: tokens.softCard,
      tagFg: toneColors.text,
      dotKey: Key('shell.ticketTile.dot.archived.$id'),
      isWorking: false,
    );
  }
  if (ticket.isStopped) {
    return (
      dotColor: toneColors.color,
      icon: FLucideIcons.pause,
      label: '已停止',
      tagBg: tokens.softCard,
      tagFg: toneColors.text,
      dotKey: Key('shell.ticketTile.dot.queued.$id'),
      isWorking: false,
    );
  }
  if (ticket.isBacklog) {
    return (
      dotColor: toneColors.color,
      icon: FLucideIcons.clock,
      label: '积压',
      tagBg: tokens.softCard,
      tagFg: toneColors.text,
      dotKey: Key('shell.ticketTile.dot.queued.$id'),
      isWorking: false,
    );
  }
  if (phase == TicketPhase.workingQueued) {
    return (
      dotColor: toneColors.color,
      icon: FLucideIcons.clock,
      label: '排队中',
      tagBg: tokens.statusWarningSurface,
      tagFg: toneColors.text,
      dotKey: Key('shell.ticketTile.dot.queued.$id'),
      isWorking: false,
    );
  }
  return (
    dotColor: toneColors.color,
    icon: FLucideIcons.circleDot,
    label: '监听中',
    tagBg: tokens.softCard,
    tagFg: toneColors.text,
    dotKey: Key('shell.ticketTile.dot.queued.$id'),
    isWorking: false,
  );
}

class SectionLabel extends StatelessWidget {
  final String title;
  final int? count;
  final IconData? icon;
  final Color? iconColor;

  const SectionLabel({
    super.key,
    required this.title,
    this.count,
    this.icon,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;

    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 10, 6, 8),
      child: Row(
        children: [
          Text(
            title,
            style: theme.typography.body.xs.copyWith(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: tokens.textSecondary,
              letterSpacing: 0.1,
            ),
          ),
          if (count != null) ...[
            const SizedBox(width: 4),
            Text(
              '($count)',
              style: theme.typography.body.xs.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: tokens.textTertiary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Compact circular status icon for a ticket, delegating to [StatusIcon] with
/// smooth rotation while work is running.
class TicketStatusIcon extends StatelessWidget {
  final TicketSummary ticket;
  final double size;

  const TicketStatusIcon({super.key, required this.ticket, this.size = 14});

  @override
  Widget build(BuildContext context) {
    final visual = ticketStatusVisual(ticket, tokens: context.visualTokens);
    return StatusIcon(
      tone: ticketStatusTone(ticket),
      live: visual.isWorking,
      size: size,
      slotSize: size,
      iconKey: visual.dotKey,
      colorOverride: visual.dotColor,
      iconOverride: ticketStatusIcon(ticket),
    );
  }
}

/// Compact rectangular soft-tinted status tag (Eta-style, no oval border).
class TicketStatusTag extends StatelessWidget {
  final TicketSummary ticket;
  final bool showIcon;

  const TicketStatusTag({
    super.key,
    required this.ticket,
    this.showIcon = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final visual = ticketStatusVisual(ticket, tokens: context.visualTokens);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: visual.tagBg,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showIcon) ...[
            Icon(visual.icon, size: 11, color: visual.tagFg),
            const SizedBox(width: 4),
          ],
          Text(
            visual.label,
            style: theme.typography.body.xs.copyWith(
              fontSize: 10.5,
              fontWeight: FontWeight.w500,
              color: visual.tagFg,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }
}

/// The yielding middle of the tile's meta row: name line, worker chip, plan
/// chip. The worker chip keeps its natural width, the name line takes what it
/// needs, and the plan chip gets the rest — so in a narrow pane the plan name
/// is the first to give way, down to its icon. A plain `Row` cannot express
/// this order: it would split the free space evenly between two flexible
/// children, truncating a short name while the plan chip still had room.
class _YieldingRow extends MultiChildRenderObjectWidget {
  const _YieldingRow({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderYieldingRow();
}

class _RenderYieldingRow extends RenderBox
    with
        ContainerRenderObjectMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        >,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        > {
  static const _workerGap = 5.0;
  static const _planGap = 6.0;

  /// The plan chip's icon and horizontal padding (`6 + 10.5 + 3 + 6 = 25.5`,
  /// rounded up to 27px so at least 1.5px remains for ellipsis without overflow).
  static const _planMinWidth = 27.0;

  @override
  void setupParentData(RenderBox child) {
    child.parentData = _YieldingRowParentData();
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _layout(constraints, dry: true);

  @override
  void performLayout() => size = _layout(constraints, dry: false);

  /// Children are always the name line, the worker chip and the plan chip; an
  /// absent one is passed as a zero-sized box.
  Size _layout(BoxConstraints constraints, {required bool dry}) {
    final maxWidth = constraints.maxWidth;
    final names = firstChild!;
    final worker = childAfter(names)!;
    final plan = childAfter(worker)!;

    Size measure(RenderBox child, BoxConstraints childConstraints) {
      if (dry) return child.getDryLayout(childConstraints);
      child.layout(childConstraints, parentUsesSize: true);
      return child.size;
    }

    final workerSize = measure(worker, BoxConstraints(maxWidth: maxWidth));
    final namesWanted = measure(
      names,
      BoxConstraints(maxWidth: maxWidth),
    ).width;
    final planWanted = measure(plan, BoxConstraints(maxWidth: maxWidth)).width;
    final gaps =
        (namesWanted > 0 && workerSize.width > 0 ? _workerGap : 0.0) +
        (planWanted > 0 && (namesWanted > 0 || workerSize.width > 0)
            ? _planGap
            : 0.0);
    final planWidth = math.min(
      planWanted,
      math.max(_planMinWidth, maxWidth - workerSize.width - gaps - namesWanted),
    );
    // The name line is given the whole room, not just its natural width, so
    // that the plan chip stays flush against the status tag when there is
    // spare room (as it was when an `Expanded` pushed it there).
    final namesRoom = math.max(
      0.0,
      maxWidth - workerSize.width - gaps - planWidth,
    );
    final namesSize = measure(names, BoxConstraints.tightFor(width: namesRoom));
    final planSize = measure(plan, BoxConstraints(maxWidth: planWidth));
    final height = math.max(
      namesSize.height,
      math.max(workerSize.height, planSize.height),
    );

    var x = 0.0;
    void place(RenderBox child, Size size, double gap) {
      if (size.width > 0 && x > 0) x += gap;
      if (!dry) {
        (child.parentData! as ContainerBoxParentData<RenderBox>).offset =
            Offset(x, (height - size.height) / 2);
      }
      x += size.width;
    }

    place(names, namesSize, 0);
    place(worker, workerSize, _workerGap);
    place(plan, planSize, _planGap);

    assert(
      maxWidth.isInfinite || x <= maxWidth + 0.01,
      'The tile meta row overflowed by ${x - maxWidth}px: the pane is narrower '
      'than its avatar, worker chip, status tag and the plan chip icon.',
    );
    return constraints.constrain(Size(x, height));
  }
}

class _YieldingRowParentData extends ContainerBoxParentData<RenderBox> {}

/// Echoes the plan a ticket belongs to, right in the task list.
///
/// The plan title lives in [PlansBloc] (already loaded for the whole shell), so
/// the chip resolves it lazily and renders nothing until that plan is known.
/// Tapping it opens the plan; the enclosing tile's tap must not fire.
class _PlanRefChip extends StatelessWidget {
  final String ticketId;
  final int planId;

  const _PlanRefChip({required this.ticketId, required this.planId});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final planMeta = context.select((PlansBloc? b) {
      final plan = b?.state.planById(planId);
      if (plan == null) return null;
      final label = plan.title.trim().isNotEmpty
          ? plan.title.trim()
          : plan.slug.trim();
      if (label.isEmpty) return null;
      return (label: label, statusLabel: plan.status.label);
    });
    if (planMeta == null) return const SizedBox.shrink();
    final label = planMeta.label;

    return AppTooltip(
      message: '计划：$label（${planMeta.statusLabel}）',
      child: FocusableInteractiveControl(
        key: Key('shell.ticketTile.plan.$ticketId'),
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        semanticLabel: '计划：$label',
        onTap: () {
          context.read<PlansBloc?>()?.add(PlanSelected(planId));
          context.read<ShellLayoutCubit?>()?.openWork(mode: 'plans');
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: tokens.softCard,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                FLucideIcons.listChecks,
                size: 10.5,
                color: tokens.textTertiary,
              ),
              const SizedBox(width: 3),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 11,
                    color: tokens.textSecondary,
                    height: 1.2,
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

/// Density variants for task tiles in the Right Inspector.
enum TicketTileDensity { full, compact }

String _formatRemainingSnoozeShort(int? snoozedUntil) {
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

String? _resolveTicketProgressPreview(
  TicketSummary ticket,
  List<TicketActivity> activities, {
  TicketActivity? latestActivity,
}) {
  final effectiveLatest = latestActivity ?? ticket.latestActivity;
  final effective = activities.isNotEmpty
      ? activities
      : (effectiveLatest != null
            ? [effectiveLatest]
            : const <TicketActivity>[]);
  if (effective.isNotEmpty) {
    final newest = effective.last;
    if (ticket.phase.isWorking &&
        newest.isThinking &&
        (newest.meta?.status == null || newest.isRunning)) {
      return '正在思考…';
    }
    for (var i = effective.length - 1; i >= 0; i--) {
      final act = effective[i];
      if (act.isThinking) continue;
      final formatted = formatActivityPreviewLine(
        act,
        ticketWorking: ticket.phase.isWorking,
      );
      if (formatted.isNotEmpty) return formatted;
    }
    final fallback = formatActivityPreviewLine(
      newest,
      ticketWorking: ticket.phase.isWorking,
    );
    if (fallback.isNotEmpty) return fallback;
  }
  final detail = ticket.statusDetail?.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (detail != null && detail.isNotEmpty) return detail;
  return null;
}

String? _resolveTicketActorLabel(TicketSummary ticket) {
  final role = ticket.role?.trim();
  if (role != null && role.isNotEmpty) return role;
  final workerProfile = ticket.worker?.profile.trim();
  if (workerProfile != null && workerProfile.isNotEmpty) return workerProfile;
  final shortName = ticket.shortName.trim();
  if (shortName.isNotEmpty &&
      !shortName.toUpperCase().contains(ticket.id.toUpperCase()) &&
      !ticket.id.toUpperCase().contains(shortName.toUpperCase())) {
    return shortName;
  }
  return null;
}

class TicketListTile extends StatelessWidget {
  final TicketSummary ticket;
  final String? roleAvatar;
  final List<TicketActivity> activities;
  final TicketActivity? latestActivity;
  final int? activityCount;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onArchive;
  final TicketTileDensity density;
  final ValueChanged<Duration>? onSnooze;
  final VoidCallback? onUnsnooze;
  final VoidCallback? onQuote;

  const TicketListTile({
    super.key,
    required this.ticket,
    this.roleAvatar,
    this.activities = const [],
    this.latestActivity,
    this.activityCount,
    required this.selected,
    required this.onTap,
    this.onArchive,
    this.density = TicketTileDensity.full,
    this.onSnooze,
    this.onUnsnooze,
    this.onQuote,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final visual = ticketStatusVisual(ticket, tokens: tokens);
    final projectScope = realProjectScope(ticket);
    final role = ticket.role?.trim();
    final hasRole = role != null && role.isNotEmpty;
    final worker = ticket.worker;
    final planId = ticket.planId;
    final showSnoozeActions =
        density == TicketTileDensity.full &&
        ticket.phase.needsPerson &&
        !ticket.isSnoozed &&
        onSnooze != null;
    final effectiveLatest = latestActivity ?? ticket.latestActivity;
    final latestAt = activities.isNotEmpty
        ? activities.last.at
        : (effectiveLatest?.at ?? ticket.updatedAt ?? ticket.createdAt);
    final elapsed = formatCompactElapsed(latestAt);
    final metaStyle = theme.typography.body.xs.copyWith(
      fontSize: 11.5,
      color: tokens.textSecondary,
      height: 1.25,
    );

    if (density == TicketTileDensity.compact) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Material(
            color: selected ? tokens.active : Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: Key('shell.ticketTile.${ticket.id}'),
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              hoverColor: tokens.hover,
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 34),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6.5,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      TicketStatusIcon(ticket: ticket, size: 13),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          ticket.displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 13,
                            fontWeight: selected
                                ? FontWeight.w500
                                : FontWeight.w400,
                            color: selected
                                ? tokens.textPrimary
                                : tokens.textSecondary,
                            height: 1.25,
                          ),
                        ),
                      ),
                      if (onUnsnooze != null) ...[
                        const SizedBox(width: 6),
                        if (ticket.snoozedUntil != null) ...[
                          Text(
                            _formatRemainingSnoozeShort(ticket.snoozedUntil),
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: tokens.textTertiary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        EditorialGhostAction(
                          key: Key('shell.ticketTile.unsnooze.${ticket.id}'),
                          label: '恢复提醒',
                          compact: true,
                          foregroundColor: tokens.textPrimary,
                          onTap: onUnsnooze,
                        ),
                      ] else ...[
                        if (elapsed != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            elapsed,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 12,
                              color: tokens.textTertiary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              height: 1.2,
                            ),
                          ),
                        ],
                        if (onArchive != null) ...[
                          const SizedBox(width: 4),
                          AppIconButton(
                            key: Key('shell.ticketTile.archive.${ticket.id}'),
                            semanticLabel: '归档',
                            variant: FButtonVariant.ghost,
                            size: FButtonSizeVariant.xs,
                            onPress: onArchive,
                            child: Icon(
                              FLucideIcons.archive,
                              size: 12,
                              color: tokens.textTertiary,
                            ),
                          ),
                        ],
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

    final preview = _resolveTicketProgressPreview(
      ticket,
      activities,
      latestActivity: effectiveLatest,
    );
    final actorLabel = _resolveTicketActorLabel(ticket);
    final activityCount = math.max(
      activities.length,
      math.max(ticket.activityCount, this.activityCount ?? 0),
    );
    final hasLeftFooter = hasRole || worker != null || planId != null;
    final hasRightFooter =
        activityCount > 0 || onQuote != null || showSnoozeActions;

    return EditorialCardSurface(
      variant: ticket.phase.needsPerson
          ? EditorialCardVariant.elevated
          : EditorialCardVariant.soft,
      selected: selected,
      radius: AppVisualTokens.radiusLg,
      margin: const EdgeInsets.only(bottom: 10),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: Key('shell.ticketTile.${ticket.id}'),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
            hoverColor: tokens.hover,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  EditorialMetaHeader(
                    leading: TicketStatusIcon(ticket: ticket, size: 13.5),
                    statusLabel: visual.label,
                    statusMuted: ticket.phase.isInactive,
                    elapsed: elapsed,
                    metaSegments: [if (projectScope != null) '#$projectScope'],
                    trailing: onArchive != null
                        ? AppIconButton(
                            key: Key('shell.ticketTile.archive.${ticket.id}'),
                            semanticLabel: '归档',
                            variant: FButtonVariant.ghost,
                            size: FButtonSizeVariant.xs,
                            onPress: onArchive,
                            child: Icon(
                              FLucideIcons.archive,
                              size: 13,
                              color: tokens.textTertiary,
                            ),
                          )
                        : null,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    ticket.displayTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.sm.copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: tokens.textPrimary,
                      height: 1.35,
                    ),
                  ),
                  if (preview != null) ...[
                    const SizedBox(height: 6),
                    Text.rich(
                      TextSpan(
                        children: [
                          if (actorLabel != null) ...[
                            TextSpan(
                              text: actorLabel,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: tokens.textPrimary,
                              ),
                            ),
                            TextSpan(
                              text: ticket.phase.isWorking
                                  ? ' · 进展 · '
                                  : ' · 说明 · ',
                              style: TextStyle(color: tokens.textTertiary),
                            ),
                          ],
                          TextSpan(
                            text: preview,
                            style: TextStyle(color: tokens.textSecondary),
                          ),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, height: 1.45),
                    ),
                  ],
                  if (hasLeftFooter || hasRightFooter) ...[
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final condensed = constraints.maxWidth < 260;
                        final forceTwoRowFooter =
                            hasLeftFooter &&
                            hasRightFooter &&
                            constraints.maxWidth <
                                ((worker != null || planId != null)
                                    ? 310.0
                                    : 245.0);

                        Widget buildLeftFooter() {
                          return _YieldingRow(
                            children: [
                              if (hasRole)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    KeyedSubtree(
                                      key: Key(
                                        'shell.ticketTile.role.${ticket.id}',
                                      ),
                                      child: RoleAvatar(
                                        roleName: role,
                                        avatar: roleAvatar,
                                        size: 14,
                                      ),
                                    ),
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: Text(
                                        role,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: metaStyle.copyWith(
                                          fontWeight: FontWeight.w500,
                                          color: tokens.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              else
                                const SizedBox.shrink(),
                              if (worker != null)
                                TicketWorkerChip(
                                  key: Key(
                                    'shell.ticketTile.worker.${ticket.id}',
                                  ),
                                  worker: worker,
                                )
                              else
                                const SizedBox.shrink(),
                              if (planId != null)
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 120,
                                  ),
                                  child: _PlanRefChip(
                                    ticketId: ticket.id,
                                    planId: planId,
                                  ),
                                )
                              else
                                const SizedBox.shrink(),
                            ],
                          );
                        }

                        Widget buildRightFooter() {
                          return Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (activityCount > 0) ...[
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 3,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        FLucideIcons.listTree,
                                        size: 12,
                                        color: tokens.textTertiary,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        condensed
                                            ? '$activityCount'
                                            : '$activityCount 条动态',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: tokens.textTertiary,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                              if (onQuote != null) ...[
                                if (activityCount > 0) const SizedBox(width: 4),
                                EditorialGhostAction(
                                  key: Key(
                                    'shell.ticketTile.quote.${ticket.id}',
                                  ),
                                  icon: FLucideIcons.quote,
                                  label: condensed ? '' : '引用',
                                  tooltip: '引用到主会话输入框',
                                  compact: true,
                                  onTap: onQuote,
                                ),
                              ],
                              if (showSnoozeActions) ...[
                                if (activities.isNotEmpty || onQuote != null)
                                  const SizedBox(width: 4),
                                EditorialSnoozeMenu(
                                  triggerKey: Key(
                                    'shell.ticketTile.snoozeTrigger.${ticket.id}',
                                  ),
                                  key4h: Key(
                                    'shell.ticketTile.snooze.4h.${ticket.id}',
                                  ),
                                  key1d: Key(
                                    'shell.ticketTile.snooze.1d.${ticket.id}',
                                  ),
                                  key3d: Key(
                                    'shell.ticketTile.snooze.3d.${ticket.id}',
                                  ),
                                  compact: true,
                                  onSnooze: onSnooze!,
                                ),
                              ],
                            ],
                          );
                        }

                        if (!hasLeftFooter) {
                          return Align(
                            alignment: Alignment.centerRight,
                            child: buildRightFooter(),
                          );
                        }
                        if (!hasRightFooter) {
                          return buildLeftFooter();
                        }
                        if (forceTwoRowFooter) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              buildLeftFooter(),
                              const SizedBox(height: 6),
                              Align(
                                alignment: Alignment.centerRight,
                                child: buildRightFooter(),
                              ),
                            ],
                          );
                        }
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(child: buildLeftFooter()),
                            const SizedBox(width: 8),
                            buildRightFooter(),
                          ],
                        );
                      },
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
