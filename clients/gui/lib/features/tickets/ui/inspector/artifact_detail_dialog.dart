import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:url_launcher/url_launcher.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../shell/ui/ui_action_coordinator.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/formatting.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/markdown_message_body.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/utils/external_url.dart';
import '../../state/ticket_detail_bloc.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/widgets/app_dialog.dart';

String artifactFileBasename(String path) {
  final trimmed = path.trim();
  final idx = trimmed.lastIndexOf('/');
  if (idx >= 0 && idx < trimmed.length - 1) {
    return trimmed.substring(idx + 1);
  }
  return trimmed;
}

void openArtifactFileInDock(
  BuildContext context,
  DeliverableView deliverable,
  String filePath, {
  String? project,
}) {
  final width = MediaQuery.sizeOf(context).width;
  UiActionCoordinator.dispatch(
    context,
    UiActionEvent(
      actionId: 'artifact-file-${deliverable.reportId}-${filePath.hashCode}',
      kind: 'open_file',
      label: artifactFileBasename(filePath),
      at: deliverable.at,
      payload: {
        'path': filePath,
        if (project != null && project.trim().isNotEmpty)
          'project': project.trim(),
      },
    ),
    sizeClass: WindowSizeClass.fromWidth(width),
  );
}

void openArtifactPrInDiffPanel(
  BuildContext context,
  DeliverableView deliverable, {
  String? project,
}) {
  final width = MediaQuery.sizeOf(context).width;
  final targets = deliverable.diffTargets;
  UiActionCoordinator.dispatch(
    context,
    UiActionEvent(
      actionId: 'artifact-pr-diff-${deliverable.reportId}',
      kind: 'open_diff',
      label: targets.length > 1
          ? 'Diff (${targets.length} 个仓库)'
          : 'PR / Diff 面板',
      at: deliverable.at,
      payload: {
        if (project != null && project.trim().isNotEmpty)
          'project': project.trim(),
        if (targets.isNotEmpty) ...{
          'targets': targets.map((t) => t.toJson()).toList(),
          'rootPath': targets.first.repoPath,
        },
        if (deliverable.planId != null) 'planId': deliverable.planId,
        if (deliverable.hasSourceTicket) 'ticketId': deliverable.ticketId,
      },
    ),
    sizeClass: WindowSizeClass.fromWidth(width),
  );
}

void jumpToArtifactSource(BuildContext context, DeliverableView deliverable) {
  final width = MediaQuery.sizeOf(context).width;
  if (deliverable.hasSourceTicket) {
    UiActionCoordinator.dispatch(
      context,
      UiActionEvent(
        actionId: 'artifact-jump-ticket-${deliverable.reportId}',
        kind: 'open_ticket',
        label: deliverable.ticketTitle ?? deliverable.ticketId,
        at: deliverable.at,
        payload: {'ticketId': deliverable.ticketId, 'inspectorTab': 'tasks'},
      ),
      sizeClass: WindowSizeClass.fromWidth(width),
    );
    return;
  }
  if (deliverable.hasSourcePlan) {
    jumpToArtifactPlan(context, deliverable);
  }
}

void jumpToArtifactPlan(BuildContext context, DeliverableView deliverable) {
  if (!deliverable.hasSourcePlan) return;
  final width = MediaQuery.sizeOf(context).width;
  final slug = deliverable.resolvedPlanSlug;
  UiActionCoordinator.dispatch(
    context,
    UiActionEvent(
      actionId: 'artifact-jump-plan-${deliverable.reportId}',
      kind: 'open_plan',
      label: deliverable.planTitle ?? slug ?? 'Plan #${deliverable.planId}',
      at: deliverable.at,
      payload: {
        if (deliverable.planId != null) 'planId': deliverable.planId,
        if (slug != null && slug.isNotEmpty) 'slug': slug,
      },
    ),
    sizeClass: WindowSizeClass.fromWidth(width),
  );
}

IconData _deliverableIcon(DeliverableView d) {
  if (d.pr != null || d.kind == 'pr') return LucideIcons.gitPullRequest;
  if (d.kind == 'diff' || d.hasDiffTargets) return LucideIcons.fileDiff;
  if (d.kind == 'summary') return LucideIcons.sparkles;
  if (d.kind == 'file' ||
      (d.allFilePaths.isNotEmpty &&
          d.kind != 'document' &&
          d.kind != 'report' &&
          d.kind != 'plan_doc')) {
    return LucideIcons.fileCode;
  }
  if (d.kind == 'link') return LucideIcons.externalLink;
  return LucideIcons.fileText;
}

String? _deliverableKindLabel(String? kind) => switch (kind) {
  'summary' => '结项总结',
  'plan_doc' => '计划文档',
  'document' => '文档',
  'report' => '报告',
  'handoff' => '过程交接',
  'file' => '文件',
  'link' => '链接',
  'pr' => 'PR',
  'diff' => '代码变更',
  _ => null,
};

(String, SaBadgeVariant)? _statusBadgeInfo(String status) => switch (status) {
  'waiting' => ('等待确认', SaBadgeVariant.outline),
  'blocked' => ('阻塞', SaBadgeVariant.outline),
  'failed' => ('失败', SaBadgeVariant.error),
  'dropped' => ('已丢弃', SaBadgeVariant.outline),
  _ => null,
};

/// Visual layout variant for [ArtifactListRow].
enum ArtifactListRowStyle {
  /// Default bordered card used inside the Right Dock Inspector.
  card,

  /// Single focal bordered row used for the pinned top artifact in Plan Output.
  pinned,

  /// Borderless hairline-separated row matching `.artifact-row` in Plan Output.
  hairline,
}

/// Compact clickable list item representing a deliverable/artifact.
/// Clicking opens [showArtifactDetailDialog] instead of expanding inline.
class ArtifactListRow extends StatelessWidget {
  final DeliverableView deliverable;
  final bool showTicketId;
  final bool muted;
  final bool matchedByBody;
  final ArtifactListRowStyle style;
  final ValueChanged<String>? onOpenFilePath;
  final VoidCallback? onJumpToSource;
  final VoidCallback onTap;

  const ArtifactListRow({
    super.key,
    required this.deliverable,
    this.showTicketId = false,
    this.muted = false,
    this.matchedByBody = false,
    this.style = ArtifactListRowStyle.card,
    this.onOpenFilePath,
    this.onJumpToSource,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final sa = context.saTokens;
    final d = deliverable;
    final files = d.allFilePaths;
    final statusBadge = d.status != 'ready' ? _statusBadgeInfo(d.status) : null;
    final kindLabel = !muted && d.pr == null
        ? _deliverableKindLabel(d.kind)
        : null;
    final subtitleParts = <String>[
      if (showTicketId && d.project != null && d.project!.isNotEmpty)
        d.project!,
      if (d.role != null && d.role!.isNotEmpty) d.role!,
      if (showTicketId) d.ticketTitle ?? d.ticketId,
      ?formatMessageTime(d.at),
    ];

    String? trailLabelText;
    Widget? trailBadge;
    if (d.pr != null) {
      trailLabelText = 'PR';
    } else if (d.hasDiffTargets) {
      trailLabelText = d.diffTargets.length > 1
          ? '${d.diffTargets.length} 仓库'
          : 'Diff';
    } else if (files.isNotEmpty) {
      trailLabelText = '${files.length} 文件';
    } else if (d.curated) {
      trailBadge = SaBadge.custom(
        variant: SaBadgeVariant.neutral,
        child: const Text('精选'),
      );
    } else if (kindLabel != null &&
        (d.kind == 'summary' ||
            d.kind == 'plan_doc' ||
            d.kind == 'document' ||
            d.kind == 'report')) {
      trailBadge = style == ArtifactListRowStyle.card
          ? SaBadge.custom(
              variant: SaBadgeVariant.outline,
              child: Text(kindLabel),
            )
          : Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: sa.surfaceContainer,
                borderRadius: BorderRadius.circular(SaTokens.radiusXs),
              ),
              child: Text(
                style == ArtifactListRowStyle.pinned
                    ? '$kindLabel ›'
                    : kindLabel,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: sa.onSurfaceVariant,
                  height: 1.2,
                ),
              ),
            );
    }
    final showFolderButton = files.isNotEmpty && onOpenFilePath != null;

    if (style != ArtifactListRowStyle.card) {
      final isPinned = style == ArtifactListRowStyle.pinned;
      final rowRadius = BorderRadius.circular(
        isPinned ? SaTokens.radiusDefault : SaTokens.radiusXs,
      );
      final compactContent = Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(_deliverableIcon(d), size: 14, color: sa.onSurfaceVariant),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  d.title ?? '产物 #${d.reportId}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: isPinned
                        ? FontWeight.w600
                        : (muted ? FontWeight.w400 : FontWeight.w500),
                    color: muted ? sa.onSurfaceVariant : sa.onSurface,
                    height: 1.3,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitleParts.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitleParts.join(' · '),
                    style: buildMonoTextStyle(
                      fontSize: 11,
                      color: sa.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          if (statusBadge != null) ...[
            const SizedBox(width: 6),
            SaBadge.custom(
              variant: statusBadge.$2,
              child: Text(statusBadge.$1),
            ),
          ],
          if (trailLabelText != null) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: sa.surfaceContainer,
                borderRadius: BorderRadius.circular(SaTokens.radiusXs),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    trailLabelText,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: sa.onSurfaceVariant,
                      height: 1.2,
                    ),
                  ),
                  if (d.hasDiffTargets) ...[
                    const SizedBox(width: 2),
                    AppIconButton(
                      key: Key(
                        'shell.inspector.deliverable.${d.reportId}.openDiff',
                      ),
                      semanticLabel: '查看代码变更',
                      tooltip: d.diffTargets.length > 1
                          ? '打开 ${d.diffTargets.length} 个仓库 Diff'
                          : '打开 ${d.diffTargets.first.displayName} Diff',
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      onPress: () => openArtifactPrInDiffPanel(
                        context,
                        d,
                        project: d.project,
                      ),
                      child: const Icon(LucideIcons.fileDiff, size: 12),
                    ),
                  ],
                  if (showFolderButton) ...[
                    const SizedBox(width: 2),
                    AppIconButton(
                      key: Key(
                        'shell.inspector.deliverable.${d.reportId}.openFile',
                      ),
                      semanticLabel: '打开关联文件',
                      tooltip: '在右侧面板打开 ${artifactFileBasename(files.first)}',
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      onPress: () => onOpenFilePath!(files.first),
                      child: const Icon(LucideIcons.folderOpen, size: 12),
                    ),
                  ],
                ],
              ),
            ),
          ] else if (trailBadge != null) ...[
            const SizedBox(width: 6),
            trailBadge,
          ],
          if (onJumpToSource != null) ...[
            const SizedBox(width: 4),
            AppIconButton(
              key: Key(
                'shell.inspector.deliverable.${d.reportId}.jumpToSource',
              ),
              semanticLabel: d.hasSourceTicket ? '跳转到原任务会话' : '跳转到所属计划',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: onJumpToSource,
              child: const Icon(LucideIcons.arrowUpRight, size: 12),
            ),
          ],
        ],
      );
      if (isPinned) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: FocusableInteractiveControl(
            key: Key('shell.inspector.deliverable.${d.reportId}'),
            borderRadius: rowRadius,
            onTap: onTap,
            builder: (_, hovered, _) => SaAnimatedSurface(
              baseColor: sa.surface,
              color: hovered ? sa.surfaceContainerLow : sa.surface,
              borderColor: hovered ? sa.outline : sa.outlineVariant,
              borderRadius: rowRadius,
              padding: const EdgeInsets.all(10),
              child: compactContent,
            ),
          ),
        );
      }
      return DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: sa.outlineVariant)),
        ),
        child: FocusableInteractiveControl(
          key: Key('shell.inspector.deliverable.${d.reportId}'),
          borderRadius: rowRadius,
          onTap: onTap,
          builder: (_, hovered, _) => SaAnimatedSurface.overlay(
            washColor: sa.hoverOverlay,
            active: hovered,
            borderRadius: rowRadius,
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
            child: compactContent,
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FocusableInteractiveControl(
        key: Key('shell.inspector.deliverable.${d.reportId}'),
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: muted
                ? context.visualTokens.elevatedSubtle
                : context.visualTokens.elevated,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
            border: Border.all(color: context.visualTokens.borderSubtle),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                _deliverableIcon(d),
                size: 15,
                color: theme.colors.mutedForeground,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            d.title ?? '产物 #${d.reportId}',
                            style: theme.typography.body.sm.copyWith(
                              fontWeight: muted
                                  ? FontWeight.w500
                                  : FontWeight.w600,
                              color: muted
                                  ? theme.colors.mutedForeground
                                  : null,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (matchedByBody) ...[
                          const SizedBox(width: 6),
                          Container(
                            key: Key(
                              'shell.inspector.deliverable.${d.reportId}.bodyMatch',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: context.visualTokens.statusInfoSurface,
                              borderRadius: BorderRadius.circular(
                                AppVisualTokens.radiusFull,
                              ),
                              border: Border.all(
                                color: context.visualTokens.statusInfoBorder,
                              ),
                            ),
                            child: Text(
                              '正文匹配',
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 10.5,
                                height: 1.2,
                                fontWeight: FontWeight.w500,
                                color: context.visualTokens.statusInfo,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (subtitleParts.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitleParts.join(' · '),
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11.5,
                          color: theme.colors.mutedForeground,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              if (statusBadge != null) ...[
                const SizedBox(width: 6),
                SaBadge.custom(
                  variant: statusBadge.$2,
                  child: Text(statusBadge.$1),
                ),
              ],
              if (trailLabelText != null) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: context.visualTokens.active,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusFull,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        trailLabelText,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                      if (d.hasDiffTargets) ...[
                        const SizedBox(width: 2),
                        AppIconButton(
                          key: Key(
                            'shell.inspector.deliverable.${d.reportId}.openDiff',
                          ),
                          semanticLabel: '查看代码变更',
                          tooltip: d.diffTargets.length > 1
                              ? '打开 ${d.diffTargets.length} 个仓库 Diff'
                              : '打开 ${d.diffTargets.first.displayName} Diff',
                          variant: SaButtonVariant.ghost,
                          size: SaButtonSize.xs,
                          onPress: () => openArtifactPrInDiffPanel(
                            context,
                            d,
                            project: d.project,
                          ),
                          child: const Icon(LucideIcons.fileDiff, size: 13),
                        ),
                      ],
                      if (showFolderButton) ...[
                        const SizedBox(width: 2),
                        AppIconButton(
                          key: Key(
                            'shell.inspector.deliverable.${d.reportId}.openFile',
                          ),
                          semanticLabel: '打开关联文件',
                          tooltip:
                              '在右侧面板打开 ${artifactFileBasename(files.first)}',
                          variant: SaButtonVariant.ghost,
                          size: SaButtonSize.xs,
                          onPress: () => onOpenFilePath!(files.first),
                          child: const Icon(LucideIcons.folderOpen, size: 13),
                        ),
                      ],
                    ],
                  ),
                ),
              ] else if (trailBadge != null) ...[
                const SizedBox(width: 8),
                trailBadge,
              ],
              if (onJumpToSource != null) ...[
                const SizedBox(width: 4),
                AppIconButton(
                  key: Key(
                    'shell.inspector.deliverable.${d.reportId}.jumpToSource',
                  ),
                  semanticLabel: d.hasSourceTicket ? '跳转到原任务会话' : '跳转到所属计划',
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  onPress: onJumpToSource,
                  child: const Icon(LucideIcons.arrowUpRight, size: 13),
                ),
              ],
              const SizedBox(width: 6),
              Icon(
                LucideIcons.chevronRight,
                size: 13,
                color: theme.colors.mutedForeground,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens a padded modal dialog showing the full Markdown body, PR, files, and links of [deliverable].
Future<void> showArtifactDetailDialog(
  BuildContext context,
  DeliverableView deliverable, {
  int? planId,
  ValueChanged<String>? onOpenFilePath,
  VoidCallback? onOpenPrPanel,
  Future<bool> Function(Uri uri)? onLaunchUrl,
  VoidCallback? onJumpToSource,
  VoidCallback? onJumpToPlan,
}) async {
  final toast = ActionToastScope.maybeOf(context);
  final detailBloc = context.read<TicketDetailBloc?>();
  final resolvedOpenPrPanel =
      onOpenPrPanel ??
      () {
        if (!context.mounted) return;
        openArtifactPrInDiffPanel(
          context,
          deliverable,
          project: deliverable.project,
        );
      };
  await showAppDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dialogCtx) => Semantics(
      role: SemanticsRole.dialog,
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: true,
      label: deliverable.title ?? '产物 #${deliverable.reportId}',
      child: SaDialog.custom(
        constraints: responsiveDialogConstraints(
          dialogCtx,
          minWidth: 480,
          maxWidth: 680,
        ),
        child: _ArtifactDetailDialogBody(
          deliverable: deliverable,
          planId: planId,
          detailBloc: detailBloc,
          toast: toast,
          onOpenFilePath: onOpenFilePath,
          onOpenPrPanel: resolvedOpenPrPanel,
          onLaunchUrl: onLaunchUrl,
          onJumpToSource: onJumpToSource,
          onJumpToPlan: onJumpToPlan,
        ),
      ),
    ),
  );
}

class _ArtifactDetailDialogBody extends StatefulWidget {
  final DeliverableView deliverable;
  final int? planId;
  final TicketDetailBloc? detailBloc;
  final ActionToastController? toast;
  final ValueChanged<String>? onOpenFilePath;
  final VoidCallback? onOpenPrPanel;
  final Future<bool> Function(Uri uri)? onLaunchUrl;
  final VoidCallback? onJumpToSource;
  final VoidCallback? onJumpToPlan;

  const _ArtifactDetailDialogBody({
    required this.deliverable,
    this.planId,
    required this.detailBloc,
    required this.toast,
    this.onOpenFilePath,
    this.onOpenPrPanel,
    this.onLaunchUrl,
    this.onJumpToSource,
    this.onJumpToPlan,
  });

  Future<void> _openPrUrl(String rawUrl) async {
    final uri = parseAllowedExternalUri(rawUrl);
    if (uri != null) {
      final launcher = onLaunchUrl;
      final ok = launcher != null
          ? await launcher(uri)
          : await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (ok) return;
    }
    await Clipboard.setData(ClipboardData(text: rawUrl));
    toast?.showInfo('已复制 PR 链接');
  }

  @override
  State<_ArtifactDetailDialogBody> createState() =>
      _ArtifactDetailDialogBodyState();
}

class _ArtifactDetailDialogBodyState extends State<_ArtifactDetailDialogBody> {
  bool _bodyRequestScheduled = false;

  @override
  void initState() {
    super.initState();
    final d = widget.deliverable;
    if (d.body == null && d.hasBody && widget.detailBloc != null) {
      widget.detailBloc!.add(
        DeliverableBodyRequested(
          d.reportId,
          expectedAt: d.at,
          planId: widget.planId,
        ),
      );
    }
  }

  void _ensureBodyRequested(DeliverableView d, TicketDetailState? state) {
    final bloc = widget.detailBloc;
    if (bloc == null || _bodyRequestScheduled) return;
    if (state?.loadingDeliverableBodyIds.contains(d.reportId) ?? false) return;
    _bodyRequestScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bodyRequestScheduled = false;
      if (!mounted) return;
      final current = bloc.state;
      if (current.hasCachedDeliverableBody(d.reportId, expectedAt: d.at) ||
          current.loadingDeliverableBodyIds.contains(d.reportId) ||
          current.deliverableBodyErrors.containsKey(d.reportId)) {
        return;
      }
      bloc.add(
        DeliverableBodyRequested(
          d.reportId,
          expectedAt: d.at,
          planId: widget.planId,
        ),
      );
    });
  }

  DeliverableView _resolveDeliverable(TicketDetailState? state) {
    final base = widget.deliverable;
    if (base.body != null || state == null) return base;
    if (state.hasCachedDeliverableBody(base.reportId, expectedAt: base.at)) {
      final cached = state.deliverableBodies[base.reportId]!;
      return base.copyWithBody(
        cached.trim().isNotEmpty ? cached : null,
        hasBody: cached.trim().isNotEmpty,
      );
    }
    return base;
  }

  @override
  Widget build(BuildContext context) {
    final bloc = widget.detailBloc;
    if (bloc == null) {
      return _buildContent(context, widget.deliverable, null);
    }
    return BlocBuilder<TicketDetailBloc, TicketDetailState>(
      bloc: bloc,
      builder: (context, state) {
        final resolved = _resolveDeliverable(state);
        return _buildContent(context, resolved, state);
      },
    );
  }

  Widget _buildContent(
    BuildContext context,
    DeliverableView d,
    TicketDetailState? state,
  ) {
    final theme = context.theme;
    final files = d.allFilePaths;
    final kindLabel = _deliverableKindLabel(d.kind);
    final statusBadge = d.status != 'ready' ? _statusBadgeInfo(d.status) : null;
    final bodyError = state?.deliverableBodyErrors[d.reportId];
    final bodyFetched =
        state?.hasCachedDeliverableBody(d.reportId, expectedAt: d.at) ?? false;
    final isLoadingBody =
        d.body == null &&
        d.hasBody &&
        widget.detailBloc != null &&
        bodyError == null &&
        !bodyFetched;
    if (isLoadingBody) {
      _ensureBodyRequested(d, state);
    }
    final copyable = (d.body != null && d.body!.trim().isNotEmpty)
        ? d.body!.trim()
        : (d.pr ?? (files.isNotEmpty ? files.join('\n') : d.links.join('\n')));

    return Padding(
      key: const Key('shell.artifactDialog'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: responsiveDialogMaxHeight(
            context,
            maxHeight: 620,
            reservedHeight: 38,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: context.visualTokens.hairline),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SemanticHeading(
                          level: 2,
                          child: Text(
                            d.title ?? '产物 #${d.reportId}',
                            style: theme.typography.body.md.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (d.curated)
                              SaBadge.custom(
                                variant: SaBadgeVariant.neutral,
                                child: const Text('精选产物'),
                              ),
                            if (kindLabel != null)
                              SaBadge.custom(
                                variant: SaBadgeVariant.outline,
                                child: Text(kindLabel),
                              ),
                            if (statusBadge != null)
                              SaBadge.custom(
                                variant: statusBadge.$2,
                                child: Text(statusBadge.$1),
                              ),
                            if (d.role != null && d.role!.isNotEmpty)
                              SaBadge.custom(
                                variant: SaBadgeVariant.neutral,
                                child: Text(d.role!),
                              ),
                            if (d.project != null && d.project!.isNotEmpty)
                              SaBadge.custom(
                                variant: SaBadgeVariant.outline,
                                child: Text(d.project!),
                              ),
                            SaBadge.custom(
                              variant: SaBadgeVariant.outline,
                              child: Text(d.ticketTitle ?? d.ticketId),
                            ),
                            if (formatMessageTime(d.at) case final time?)
                              Text(
                                time,
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11,
                                  color: theme.colors.mutedForeground,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  AppIconButton(
                    semanticLabel: '关闭',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: () => Navigator.of(context).pop(),
                    child: const Icon(LucideIcons.x, size: 15),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (isLoadingBody)
                      const Padding(
                        key: Key('shell.artifactDialog.loadingBody'),
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Center(
                          child: AsyncLoadingIndicator(label: '正在加载产物内容…'),
                        ),
                      )
                    else if (bodyError != null && d.body == null)
                      AsyncErrorCard(
                        key: const Key('shell.artifactDialog.bodyError'),
                        title: '加载产物内容失败',
                        message: bodyError,
                        retryButtonKey: const Key(
                          'shell.artifactDialog.bodyRetry',
                        ),
                        onRetry: () => widget.detailBloc?.add(
                          DeliverableBodyRequested(
                            d.reportId,
                            expectedAt: d.at,
                            planId: widget.planId,
                          ),
                        ),
                      )
                    else if (d.body != null && d.body!.trim().isNotEmpty)
                      MarkdownMessageBody(
                        data: d.body!,
                        style: theme.typography.body.sm.copyWith(height: 1.55),
                      )
                    else
                      Text(
                        '该条目仅包含关联文件、链接或 PR。',
                        style: theme.typography.body.xs.copyWith(
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                    if (d.pr != null ||
                        d.hasDiffTargets ||
                        files.isNotEmpty ||
                        d.links.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (d.hasDiffTargets && d.pr == null)
                            SaButton.custom(
                              key: const Key('shell.artifactDialog.openDiff'),
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              leading: const Icon(
                                LucideIcons.fileDiff,
                                size: 12,
                              ),
                              onPressed: () {
                                Navigator.of(context).pop();
                                if (widget.onOpenPrPanel != null) {
                                  widget.onOpenPrPanel!();
                                } else {
                                  openArtifactPrInDiffPanel(
                                    context,
                                    d,
                                    project: d.project,
                                  );
                                }
                              },
                              child: Text(
                                d.diffTargets.length > 1
                                    ? '查看 Diff (${d.diffTargets.length} 个仓库)'
                                    : '查看 Diff · ${d.diffTargets.first.displayName}',
                              ),
                            ),
                          if (d.pr != null) ...[
                            SaButton.custom(
                              key: const Key('shell.artifactDialog.openPr'),
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              leading: const Icon(
                                LucideIcons.gitPullRequest,
                                size: 12,
                              ),
                              trailing: const Icon(
                                LucideIcons.externalLink,
                                size: 11,
                              ),
                              onPressed: () => widget._openPrUrl(d.pr!),
                              child: Flexible(
                                child: Text(
                                  d.pr!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            SaButton.custom(
                              key: const Key(
                                'shell.artifactDialog.openPrPanel',
                              ),
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              leading: const Icon(
                                LucideIcons.gitCompareArrows,
                                size: 12,
                              ),
                              onPressed: () {
                                Navigator.of(context).pop();
                                if (widget.onOpenPrPanel != null) {
                                  widget.onOpenPrPanel!();
                                } else {
                                  openArtifactPrInDiffPanel(context, d);
                                }
                              },
                              child: const Text('PR / Diff 面板'),
                            ),
                            AppIconButton(
                              key: const Key('shell.artifactDialog.copyPr'),
                              semanticLabel: '复制 PR 链接',
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              onPress: () {
                                Clipboard.setData(ClipboardData(text: d.pr!));
                                widget.toast?.showInfo('已复制 PR 链接');
                              },
                              child: const Icon(LucideIcons.copy, size: 12),
                            ),
                          ],
                          for (var i = 0; i < files.length; i++)
                            SaButton.custom(
                              key: Key('shell.artifactDialog.openFile.$i'),
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              leading: const Icon(
                                LucideIcons.folderOpen,
                                size: 12,
                              ),
                              onPressed: () {
                                final path = files[i];
                                if (widget.onOpenFilePath != null) {
                                  Navigator.of(context).pop();
                                  widget.onOpenFilePath!(path);
                                } else {
                                  Clipboard.setData(ClipboardData(text: path));
                                  widget.toast?.showInfo('已复制文件路径');
                                }
                              },
                              child: Text(artifactFileBasename(files[i])),
                            ),
                          for (final link in d.links)
                            SaButton.custom(
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              leading: const Icon(
                                LucideIcons.externalLink,
                                size: 12,
                              ),
                              onPressed: () {
                                Clipboard.setData(ClipboardData(text: link));
                                widget.toast?.showInfo('已复制链接');
                              },
                              child: Flexible(
                                child: Text(
                                  link,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.only(top: 12),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: context.visualTokens.hairline),
                ),
              ),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (widget.onJumpToSource != null)
                    SaButton.custom(
                      key: const Key('shell.artifactDialog.jumpToSource'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.sm,
                      mainAxisSize: MainAxisSize.min,
                      leading: const Icon(LucideIcons.arrowUpRight, size: 13),
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onJumpToSource!();
                      },
                      child: Text(d.hasSourceTicket ? '查看原会话' : '查看所属计划'),
                    ),
                  if (widget.onJumpToPlan != null &&
                      d.hasSourceTicket &&
                      d.hasSourcePlan)
                    SaButton.custom(
                      key: const Key('shell.artifactDialog.jumpToPlan'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.sm,
                      mainAxisSize: MainAxisSize.min,
                      leading: const Icon(LucideIcons.layers, size: 13),
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onJumpToPlan!();
                      },
                      child: const Text('查看所属计划'),
                    ),
                  if (copyable.isNotEmpty)
                    SaButton.custom(
                      key: const Key('shell.artifactDialog.copy'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.sm,
                      mainAxisSize: MainAxisSize.min,
                      leading: const Icon(LucideIcons.copy, size: 13),
                      onPressed: isLoadingBody
                          ? null
                          : () {
                              Clipboard.setData(ClipboardData(text: copyable));
                              widget.toast?.showInfo('已复制产物内容');
                            },
                      child: const Text('复制内容'),
                    ),
                  SaButton.custom(
                    key: const Key('shell.artifactDialog.close'),
                    size: SaButtonSize.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
