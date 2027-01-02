import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/platform/system_fonts.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/fs_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/accessible_popover.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/guarded_authoring_dialog.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/live_status_region.dart';
import '../../../core/widgets/semantic_heading.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/widgets/app_dialog.dart';

/// Contextual PR & Checks action bar rendered inside `GitDiffTab` below the
/// main toolbar, matching the approved Stitch review panel layout.
class GitPrActionBar extends StatelessWidget {
  final GitStatusView status;
  final PrStatusView? prStatus;
  final bool prLoading;
  final String? prError;
  final bool canMutate;
  final bool isDetachedHead;
  final bool isCrossBranchReadOnly;
  final String? compareSpecLabel;
  final String? externalPrUrl;
  final bool workingTreeDirty;
  final int openTodoCount;
  final bool mutationBusy;
  final String? mutationError;
  final String? mutationNotice;
  final VoidCallback onCommitOrPush;
  final VoidCallback onCreatePr;
  final VoidCallback onOpenPr;
  final VoidCallback? onOpenExternalPr;
  final VoidCallback? onOpenTodos;
  final VoidCallback? onAiReview;
  final bool aiReviewDisabled;
  final VoidCallback onFixChecks;
  final VoidCallback onMergePr;
  final VoidCallback onDismissFeedback;
  final int unresolvedReviewCount;
  final int totalReviewCount;
  final bool reviewDrawerOpen;
  final VoidCallback? onToggleReviewDrawer;
  final VoidCallback? onFixReviews;
  final bool autoFixEnabled;
  final ValueChanged<bool>? onToggleAutoFix;

  const GitPrActionBar({
    super.key,
    required this.status,
    required this.prStatus,
    required this.prLoading,
    this.prError,
    this.canMutate = true,
    this.isDetachedHead = false,
    this.isCrossBranchReadOnly = false,
    this.compareSpecLabel,
    this.externalPrUrl,
    this.workingTreeDirty = false,
    this.openTodoCount = 0,
    required this.mutationBusy,
    required this.mutationError,
    required this.mutationNotice,
    required this.onCommitOrPush,
    required this.onCreatePr,
    required this.onOpenPr,
    this.onOpenExternalPr,
    this.onOpenTodos,
    this.onAiReview,
    this.aiReviewDisabled = false,
    required this.onFixChecks,
    required this.onMergePr,
    required this.onDismissFeedback,
    this.unresolvedReviewCount = 0,
    this.totalReviewCount = 0,
    this.reviewDrawerOpen = false,
    this.onToggleReviewDrawer,
    this.onFixReviews,
    this.autoFixEnabled = false,
    this.onToggleAutoFix,
  });

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final tokens = context.visualTokens;
    final theme = context.theme;
    final branch =
        status.checkedOutBranch ?? status.branch ?? prStatus?.branch ?? 'HEAD';
    final trimmedCompareLabel = compareSpecLabel?.trim();
    final headerBranchLabel =
        isCrossBranchReadOnly &&
            trimmedCompareLabel != null &&
            trimmedCompareLabel.isNotEmpty
        ? trimmedCompareLabel
        : branch;
    final uncommittedCount = status.scope == 'working'
        ? status.files.length
        : (status.uncommittedCount ?? (workingTreeDirty ? 1 : 0));
    final isBranchDiffScope = status.isBranchDiffScope;
    final diffFileCount = status.files.length;
    final pr = isCrossBranchReadOnly ? null : prStatus?.pr;
    final ghReady = !isCrossBranchReadOnly && (prStatus?.ghReady ?? false);
    final trimmedExtPr = externalPrUrl?.trim();
    final hasExternalPr = trimmedExtPr != null && trimmedExtPr.isNotEmpty;
    final ghNotice = prStatus?.ghNotice?.trim();
    final showGhNotice =
        !isCrossBranchReadOnly &&
        !hasExternalPr &&
        ghNotice != null &&
        ghNotice.isNotEmpty;
    final trimmedPrError = prError?.trim();
    final showPrError =
        !isCrossBranchReadOnly &&
        trimmedPrError != null &&
        trimmedPrError.isNotEmpty;
    final commitPushLabel = uncommittedCount > 0
        ? (isDetachedHead ? '提交变更' : '提交并推送')
        : '推送';
    final commitPushDisabled =
        mutationBusy || (uncommittedCount == 0 && isDetachedHead);
    final effectiveCanMutate = canMutate && !isCrossBranchReadOnly;
    final prActionItems = <SaMenuEntry>[
      if (onAiReview != null)
        SaMenuItem(
          key: const Key('shell.gitDiff.aiReviewButton'),
          icon: const Icon(LucideIcons.sparkles, size: 14),
          label: 'AI 评审',
          enabled: !aiReviewDisabled && !mutationBusy,
          onSelected: onAiReview!,
        ),
      if (hasExternalPr && onOpenExternalPr != null)
        SaMenuItem(
          key: const Key('shell.gitDiff.openExternalPrButton'),
          icon: const Icon(LucideIcons.externalLink, size: 14),
          label: '打开 PR/MR',
          onSelected: onOpenExternalPr!,
        ),
      if (effectiveCanMutate)
        SaMenuItem(
          key: const Key('shell.gitDiff.commitPushButton'),
          icon: const Icon(LucideIcons.gitCommitHorizontal, size: 14),
          label: commitPushLabel,
          enabled: !commitPushDisabled,
          onSelected: onCommitOrPush,
        ),
      if (effectiveCanMutate && pr == null && ghReady && !isDetachedHead)
        SaMenuItem(
          key: const Key('shell.gitDiff.createPrButton'),
          icon: const Icon(LucideIcons.gitPullRequestCreate, size: 14),
          label: '创建 PR',
          enabled: !mutationBusy,
          onSelected: onCreatePr,
        ),
      if (pr != null && pr.hasFailingChecks)
        SaMenuItem(
          key: const Key('shell.gitDiff.fixChecksButton'),
          icon: const Icon(LucideIcons.wrench, size: 14),
          label: '修复检查',
          destructive: true,
          enabled: !mutationBusy,
          onSelected: onFixChecks,
        ),
      if (effectiveCanMutate &&
          pr != null &&
          unresolvedReviewCount > 0 &&
          onFixReviews != null)
        SaMenuItem(
          key: const Key('shell.gitDiff.fixReviewsButton'),
          icon: const Icon(LucideIcons.wandSparkles, size: 14),
          label: '修复评审 ($unresolvedReviewCount)',
          enabled: !mutationBusy,
          onSelected: onFixReviews!,
        ),
      if (pr != null)
        SaMenuItem(
          key: const Key('shell.gitDiff.openPrButton'),
          icon: const Icon(LucideIcons.externalLink, size: 14),
          label: '打开 PR',
          onSelected: onOpenPr,
        ),
      if (effectiveCanMutate && pr != null && pr.isOpen)
        SaMenuItem(
          key: const Key('shell.gitDiff.mergePrButton'),
          icon: const Icon(LucideIcons.gitMerge, size: 14),
          label: '合并 PR',
          subtitle: openTodoCount > 0 ? '还有 $openTodoCount 项待办未完成' : null,
          enabled: !mutationBusy && !pr.hasMergeConflicts && openTodoCount == 0,
          onSelected: onMergePr,
        ),
    ];

    return Column(
      key: const Key('shell.gitDiff.prBar'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: sa.surfaceContainerLow,
            border: Border(bottom: BorderSide(color: sa.outlineVariant)),
          ),
          child: Row(
            children: [
              // Left status cluster: branch, icon counts, PR badge, CI pill
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.gitBranch,
                          size: 13,
                          color: sa.onSurfaceVariant,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            headerBranchLabel,
                            key: const Key('shell.gitDiff.branchName'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: buildMonoTextStyle(
                              base: theme.typography.body.xs,
                              fontSize: 11.5,
                              color: sa.onSurface,
                            ).copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    if (isCrossBranchReadOnly) ...[
                      _StatusPill(
                        key: const Key('shell.gitDiff.readOnlyCompareBadge'),
                        icon: LucideIcons.eye,
                        label: '只读审查（当前: $branch）',
                        bgColor: tokens.statusInfoSurface,
                        borderColor: tokens.statusInfoBorder,
                        fgColor: tokens.statusInfo,
                      ),
                      if (diffFileCount > 0)
                        AppTooltip(
                          message: '$diffFileCount 个差异文件',
                          excludeFromSemantics: true,
                          child: Semantics(
                            label: '$diffFileCount 个差异文件',
                            excludeSemantics: true,
                            child: _StatusPill(
                              key: const Key('shell.gitDiff.diffCountBadge'),
                              icon: LucideIcons.fileDiff,
                              label: '$diffFileCount',
                              bgColor: sa.surface,
                              borderColor: sa.outlineVariant,
                              fgColor: sa.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (uncommittedCount > 0 || workingTreeDirty)
                        _StatusPill(
                          label: status.uncommittedCount != null
                              ? '工作区另有 $uncommittedCount 个未提交改动'
                              : '工作区另有未提交改动',
                          bgColor: tokens.statusWarningSurface,
                          borderColor: tokens.statusWarningBorder,
                          fgColor: tokens.statusWarning,
                        ),
                    ],
                    if (!isCrossBranchReadOnly &&
                        isBranchDiffScope &&
                        diffFileCount > 0)
                      AppTooltip(
                        message: '$diffFileCount 个差异文件',
                        excludeFromSemantics: true,
                        child: Semantics(
                          label: '$diffFileCount 个差异文件',
                          excludeSemantics: true,
                          child: _StatusPill(
                            key: const Key('shell.gitDiff.diffCountBadge'),
                            icon: LucideIcons.fileDiff,
                            label: '$diffFileCount',
                            bgColor: sa.surface,
                            borderColor: sa.outlineVariant,
                            fgColor: sa.onSurfaceVariant,
                          ),
                        ),
                      ),
                    if (!isCrossBranchReadOnly && uncommittedCount > 0)
                      AppTooltip(
                        message: '$uncommittedCount 个未提交变更',
                        excludeFromSemantics: true,
                        child: Semantics(
                          label: '$uncommittedCount 个未提交变更',
                          excludeSemantics: true,
                          child: _StatusPill(
                            key: const Key('shell.gitDiff.uncommittedBadge'),
                            icon: LucideIcons.filePenLine,
                            label: '$uncommittedCount',
                            bgColor: sa.surface,
                            borderColor: sa.outlineVariant,
                            fgColor: sa.onSurfaceVariant,
                          ),
                        ),
                      ),
                    if (pr != null) ...[
                      FocusableInteractiveControl(
                        key: const Key('shell.gitDiff.prBadge'),
                        semanticLabel: '打开 PR #${pr.number}',
                        onTap: onOpenPr,
                        borderRadius: BorderRadius.circular(
                          SaTokens.radiusFull,
                        ),
                        child: _StatusPill(
                          label: pr.isDraft
                              ? 'PR #${pr.number} · 草稿'
                              : pr.isOpen
                              ? 'PR #${pr.number}'
                              : 'PR #${pr.number} · ${pr.state}',
                          bgColor: sa.surface,
                          borderColor: sa.outlineVariant,
                          fgColor: sa.onSurface,
                        ),
                      ),
                      _buildChecksPill(context, pr),
                      if (pr.hasMergeConflicts)
                        _StatusPill(
                          key: const Key('shell.gitDiff.conflictBadge'),
                          icon: LucideIcons.triangleAlert,
                          label: '存在冲突',
                          bgColor: tokens.dangerSurface,
                          borderColor: tokens.alertBorder,
                          fgColor: tokens.dangerText,
                        ),
                      if (pr.changesRequested)
                        onToggleReviewDrawer != null
                            ? FocusableInteractiveControl(
                                key: const Key(
                                  'shell.gitDiff.changesRequestedBadge',
                                ),
                                semanticLabel: '查看 PR 评审意见',
                                onTap: onToggleReviewDrawer!,
                                borderRadius: BorderRadius.circular(
                                  SaTokens.radiusFull,
                                ),
                                child: _StatusPill(
                                  icon: LucideIcons.messageSquareWarning,
                                  label: '需修改',
                                  bgColor: tokens.statusWarningSurface,
                                  borderColor: tokens.statusWarningBorder,
                                  fgColor: tokens.statusWarning,
                                ),
                              )
                            : _StatusPill(
                                key: const Key(
                                  'shell.gitDiff.changesRequestedBadge',
                                ),
                                icon: LucideIcons.messageSquareWarning,
                                label: '需修改',
                                bgColor: tokens.statusWarningSurface,
                                borderColor: tokens.statusWarningBorder,
                                fgColor: tokens.statusWarning,
                              ),
                      if (onToggleReviewDrawer != null &&
                          (unresolvedReviewCount > 0 || totalReviewCount > 0))
                        FocusableInteractiveControl(
                          key: const Key('shell.gitDiff.unresolvedReviewsPill'),
                          semanticLabel: unresolvedReviewCount > 0
                              ? '查看 $unresolvedReviewCount 条未解决评审'
                              : '查看全部 $totalReviewCount 条 PR 评审',
                          onTap: onToggleReviewDrawer!,
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusFull,
                          ),
                          child: _StatusPill(
                            icon: unresolvedReviewCount > 0
                                ? LucideIcons.messageSquareWarning
                                : LucideIcons.messageSquare,
                            label: unresolvedReviewCount > 0
                                ? '$unresolvedReviewCount 条未解决评审'
                                : 'PR 评审 ($totalReviewCount)',
                            bgColor: unresolvedReviewCount > 0
                                ? tokens.statusWarningSurface
                                : (reviewDrawerOpen
                                      ? sa.surfaceContainerHigh
                                      : sa.surface),
                            borderColor: unresolvedReviewCount > 0
                                ? tokens.statusWarningBorder
                                : (reviewDrawerOpen
                                      ? tokens.borderFocus
                                      : sa.outlineVariant),
                            fgColor: unresolvedReviewCount > 0
                                ? tokens.statusWarning
                                : sa.onSurface,
                          ),
                        ),
                      if (effectiveCanMutate &&
                          onToggleAutoFix != null &&
                          pr.isOpen)
                        FocusableInteractiveControl(
                          key: const Key('shell.gitDiff.autoFixToggle'),
                          semanticLabel: autoFixEnabled
                              ? '关闭 PR 自动修复'
                              : '开启 PR 自动修复',
                          onTap: () => onToggleAutoFix!(!autoFixEnabled),
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusFull,
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: autoFixEnabled
                                  ? tokens.statusSuccessSurface
                                  : sa.surface,
                              borderRadius: BorderRadius.circular(
                                AppVisualTokens.radiusFull,
                              ),
                              border: Border.all(
                                color: autoFixEnabled
                                    ? tokens.statusSuccessBorder
                                    : sa.outlineVariant,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: autoFixEnabled
                                        ? tokens.statusSuccess
                                        : sa.outline,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  autoFixEnabled
                                      ? 'Auto-fix: 开'
                                      : 'Auto-fix: 关',
                                  style: theme.typography.body.xs.copyWith(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                    color: autoFixEnabled
                                        ? tokens.statusSuccess
                                        : sa.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ] else if (prLoading)
                      SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: sa.outline,
                        ),
                      ),
                    if (!isCrossBranchReadOnly && openTodoCount > 0)
                      onOpenTodos != null
                          ? FocusableInteractiveControl(
                              key: const Key(
                                'shell.gitDiff.unfinishedTodosBadge',
                              ),
                              semanticLabel: '查看 $openTodoCount 项未完成待办',
                              onTap: onOpenTodos!,
                              borderRadius: BorderRadius.circular(
                                SaTokens.radiusFull,
                              ),
                              child: _StatusPill(
                                icon: LucideIcons.listTodo,
                                label: '$openTodoCount 项待办未完成',
                                bgColor: tokens.statusWarningSurface,
                                borderColor: tokens.statusWarningBorder,
                                fgColor: tokens.statusWarning,
                              ),
                            )
                          : _StatusPill(
                              key: const Key(
                                'shell.gitDiff.unfinishedTodosBadge',
                              ),
                              icon: LucideIcons.listTodo,
                              label: '$openTodoCount 项待办未完成',
                              bgColor: tokens.statusWarningSurface,
                              borderColor: tokens.statusWarningBorder,
                              fgColor: tokens.statusWarning,
                            ),
                  ],
                ),
              ),
              if (prActionItems.isNotEmpty) ...[
                const SizedBox(width: 8),
                AccessiblePopoverMenu(
                  alignEnd: true,
                  popupGap: 4,
                  entriesBuilder: (_) => prActionItems,
                  triggerBuilder: (ctx, expanded, triggerFocusNode, toggle) =>
                      FocusableInteractiveControl(
                        key: const Key('shell.gitDiff.prActionsMenu'),
                        focusNode: triggerFocusNode,
                        expanded: expanded,
                        semanticLabel: 'Git 与 PR 操作',
                        onTap: toggle,
                        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                        builder: (ctx, hovered, _) => Container(
                          height: 24,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          decoration: BoxDecoration(
                            color: hovered
                                ? sa.surfaceContainerHigh
                                : sa.surface,
                            borderRadius: BorderRadius.circular(
                              SaTokens.radiusSm,
                            ),
                            border: Border.all(color: sa.outlineVariant),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '操作',
                                maxLines: 1,
                                softWrap: false,
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11,
                                  height: 1.0,
                                  fontWeight: FontWeight.w500,
                                  color: hovered
                                      ? sa.onSurface
                                      : sa.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 3),
                              Icon(
                                LucideIcons.chevronDown,
                                size: 12,
                                color: hovered
                                    ? sa.onSurface
                                    : sa.onSurfaceVariant,
                              ),
                            ],
                          ),
                        ),
                      ),
                ),
              ],
            ],
          ),
        ),
        if (showGhNotice)
          Container(
            key: const Key('shell.gitDiff.ghNoticeBanner'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: tokens.statusInfoSurface,
              border: Border(
                bottom: BorderSide(color: tokens.statusInfoBorder),
              ),
            ),
            child: Row(
              children: [
                Icon(LucideIcons.info, size: 13, color: tokens.statusInfo),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    ghNotice,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      color: tokens.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (showPrError)
          Container(
            key: const Key('shell.gitDiff.prErrorBanner'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: tokens.dangerSurface,
              border: Border(bottom: BorderSide(color: tokens.alertBorder)),
            ),
            child: Row(
              children: [
                Icon(
                  LucideIcons.circleAlert,
                  size: 13,
                  color: tokens.dangerText,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: LiveStatusRegion(
                    label: trimmedPrError,
                    kind: LiveStatusKind.alert,
                    child: Text(
                      trimmedPrError,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: tokens.dangerText,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (mutationError != null || mutationNotice != null)
          Container(
            key: const Key('shell.gitDiff.mutationBanner'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: mutationError != null
                  ? tokens.dangerSurface
                  : tokens.statusSuccessSurface,
              border: Border(
                bottom: BorderSide(
                  color: mutationError != null
                      ? tokens.alertBorder
                      : tokens.statusSuccessBorder,
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  mutationError != null
                      ? LucideIcons.circleAlert
                      : LucideIcons.checkCircle2,
                  size: 13,
                  color: mutationError != null
                      ? tokens.dangerText
                      : tokens.statusSuccess,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Builder(
                    builder: (_) {
                      final mutationMessage =
                          mutationError ?? mutationNotice ?? '';
                      return LiveStatusRegion(
                        label: mutationMessage,
                        kind: mutationError != null
                            ? LiveStatusKind.alert
                            : LiveStatusKind.status,
                        child: Text(
                          mutationMessage,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11,
                            color: mutationError != null
                                ? tokens.dangerText
                                : tokens.statusSuccess,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                AppIconButton(
                  semanticLabel: '关闭提示',
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  onPress: onDismissFeedback,
                  child: Icon(
                    LucideIcons.x,
                    size: 12,
                    color: mutationError != null
                        ? tokens.dangerText
                        : tokens.statusSuccess,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildChecksPill(BuildContext context, PullRequestInfoView pr) {
    final tokens = context.visualTokens;
    final tooltipLines = pr.checks
        .map((c) => '${c.name}: ${c.conclusion}')
        .join('\n');

    final Widget pill;
    if (pr.checksTotal == 0) {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        label: '暂无检查',
        bgColor: tokens.hover,
        borderColor: tokens.borderSubtle,
        fgColor: tokens.textSecondary,
      );
    } else if (pr.hasFailingChecks) {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        icon: LucideIcons.circleX,
        label: '检查失败 (${pr.checksFailed}/${pr.checksTotal})',
        bgColor: tokens.dangerSurface,
        borderColor: tokens.alertBorder,
        fgColor: tokens.dangerText,
      );
    } else if (pr.hasPendingChecks) {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        icon: LucideIcons.clock,
        label: '检查运行中 (${pr.checksPassed}/${pr.checksTotal})',
        bgColor: tokens.statusWarningSurface,
        borderColor: tokens.statusWarningBorder,
        fgColor: tokens.statusWarning,
      );
    } else if (pr.checksPassed == 0) {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        icon: LucideIcons.minusCircle,
        label: '检查已跳过 (${pr.checksTotal})',
        bgColor: tokens.hover,
        borderColor: tokens.borderSubtle,
        fgColor: tokens.textSecondary,
      );
    } else {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        icon: LucideIcons.checkCircle2,
        label: '检查通过 (${pr.checksPassed}/${pr.checksTotal})',
        bgColor: tokens.statusSuccessSurface,
        borderColor: tokens.statusSuccessBorder,
        fgColor: tokens.statusSuccess,
      );
    }

    if (tooltipLines.isEmpty) return pill;
    return AppTooltip(message: tooltipLines, child: pill);
  }
}

class _StatusPill extends StatelessWidget {
  final IconData? icon;
  final String label;
  final Color bgColor;
  final Color borderColor;
  final Color fgColor;

  const _StatusPill({
    super.key,
    this.icon,
    required this.label,
    required this.bgColor,
    required this.borderColor,
    required this.fgColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: fgColor),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: theme.typography.body.xs.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: fgColor,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// Dialog result for Commit & Push.
typedef CommitAndPushInput = ({String message, bool stageAll, bool push});

Future<CommitAndPushInput?> showCommitAndPushDialog(
  BuildContext context, {
  required String branch,
  required int uncommittedCount,
  bool isDetachedHead = false,
}) {
  return showGuardedAuthoringDialog<CommitAndPushInput>(
    context,
    minWidth: 360,
    maxWidth: 460,
    padding: const EdgeInsets.all(20),
    title: isDetachedHead ? '提交变更（$branch）' : '提交并推送（$branch）',
    builder: (_, guard) => _CommitAndPushDialogBody(
      guard: guard,
      branch: branch,
      uncommittedCount: uncommittedCount,
      isDetachedHead: isDetachedHead,
    ),
  );
}

class _CommitAndPushDialogBody extends StatefulWidget {
  final GuardedDialogController guard;
  final String branch;
  final int uncommittedCount;
  final bool isDetachedHead;

  const _CommitAndPushDialogBody({
    required this.guard,
    required this.branch,
    required this.uncommittedCount,
    required this.isDetachedHead,
  });

  @override
  State<_CommitAndPushDialogBody> createState() =>
      _CommitAndPushDialogBodyState();
}

class _CommitAndPushDialogBodyState extends State<_CommitAndPushDialogBody> {
  final TextEditingController _controller = TextEditingController();
  bool _stageAll = true;
  late final bool _initialPushAfterCommit = !widget.isDetachedHead;
  late bool _pushAfterCommit = _initialPushAfterCommit;

  bool get _isDirty =>
      _controller.text.isNotEmpty ||
      _stageAll != true ||
      _pushAfterCommit != _initialPushAfterCommit;

  void _syncDirty() => widget.guard.setDirty(_isDirty);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final canSubmit = _controller.text.trim().isNotEmpty;
    return SingleChildScrollView(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '工作区共有 ${widget.uncommittedCount} 个未提交变更。',
            style: theme.typography.body.xs.copyWith(
              color: tokens.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          SaTextField(
            key: const Key('shell.gitDiff.commitMessageField'),
            controller: _controller,
            onChanged: (_) {
              setState(() {});
              _syncDirty();
            },
            labelWidget: const Text('提交说明'),
            hint: 'feat: 描述本次改动',
            maxLines: 3,
          ),
          const SizedBox(height: 10),
          SaCheckbox(
            value: _stageAll,
            onChanged: (raw) {
              final v = raw ?? false;
              setState(() => _stageAll = v);
              _syncDirty();
            },
            labelWidget: Text(
              '暂存全部安全变更（自动拦截敏感文件）',
              style: theme.typography.body.xs,
            ),
          ),
          const SizedBox(height: 8),
          SaCheckbox(
            key: const Key('shell.gitDiff.pushAfterCommitCheckbox'),
            value: _pushAfterCommit,
            enabled: !widget.isDetachedHead,
            onChanged:
                (widget.isDetachedHead
                        ? null
                        : (v) {
                            setState(() => _pushAfterCommit = v);
                            _syncDirty();
                          }) ==
                    null
                ? null
                : (v) => (widget.isDetachedHead
                      ? null
                      : (v) {
                          setState(() => _pushAfterCommit = v);
                          _syncDirty();
                        })!(v ?? false),
            labelWidget: Text(
              widget.isDetachedHead
                  ? '游离 HEAD 状态不支持推送，请先切换分支'
                  : '提交后推送分支 "${widget.branch}" 到 origin（禁止强制推送）',
              style: theme.typography.body.xs,
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              SaButton.custom(
                variant: SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: widget.guard.requestClose,
                child: const Text('取消'),
              ),
              SaButton.custom(
                key: const Key('shell.gitDiff.confirmCommitButton'),
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: canSubmit
                    ? () => Navigator.of(context).pop((
                        message: _controller.text.trim(),
                        stageAll: _stageAll,
                        push: _pushAfterCommit && !widget.isDetachedHead,
                      ))
                    : null,
                child: Text(
                  _pushAfterCommit && !widget.isDetachedHead
                      ? '确认提交并推送'
                      : '确认提交',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<bool> showPushConfirmDialog(
  BuildContext context, {
  required String branch,
}) => showConfirmActionDialog(
  context,
  title: '确认推送分支 "$branch"？',
  description: '将把本地分支 "$branch" 的提交推送到 origin（已禁用强制推送）。',
  confirmLabel: '确认推送',
  confirmButtonKey: const Key('shell.gitDiff.confirmPushButton'),
);

Future<bool> showRevertFileConfirmDialog(
  BuildContext context, {
  required String filePath,
}) => showConfirmActionDialog(
  context,
  title: '还原文件改动？',
  description: '确定放弃 "$filePath" 中的所有本地改动？此操作不可撤销。',
  confirmLabel: '还原文件',
  destructive: true,
  confirmButtonKey: const Key('shell.gitDiff.confirmRevertButton'),
);

typedef CreatePrInput = ({
  String title,
  String body,
  String? baseRef,
  bool draft,
});

Future<CreatePrInput?> showCreatePrDialog(
  BuildContext context, {
  required String branch,
  String? defaultBaseRef,
}) {
  return showGuardedAuthoringDialog<CreatePrInput>(
    context,
    minWidth: 380,
    maxWidth: 480,
    padding: const EdgeInsets.all(20),
    title: '创建 Pull Request',
    builder: (_, guard) => _CreatePrDialogBody(
      guard: guard,
      branch: branch,
      defaultBaseRef: defaultBaseRef,
    ),
  );
}

class _CreatePrDialogBody extends StatefulWidget {
  final GuardedDialogController guard;
  final String branch;
  final String? defaultBaseRef;

  const _CreatePrDialogBody({
    required this.guard,
    required this.branch,
    this.defaultBaseRef,
  });

  @override
  State<_CreatePrDialogBody> createState() => _CreatePrDialogBodyState();
}

class _CreatePrDialogBodyState extends State<_CreatePrDialogBody> {
  late final String _initialTitle = widget.branch
      .replaceAll(RegExp(r'[-_/]+'), ' ')
      .trim();
  late final String _initialBase = widget.defaultBaseRef ?? '';
  late final TextEditingController _titleController = TextEditingController(
    text: _initialTitle,
  );
  final TextEditingController _bodyController = TextEditingController();
  late final TextEditingController _baseController = TextEditingController(
    text: _initialBase,
  );
  bool _isDraft = false;

  bool get _isDirty =>
      _titleController.text != _initialTitle ||
      _bodyController.text.isNotEmpty ||
      _baseController.text != _initialBase ||
      _isDraft;

  void _syncDirty() => widget.guard.setDirty(_isDirty);

  @override
  void dispose() {
    _titleController.dispose();
    _bodyController.dispose();
    _baseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final canSubmit = _titleController.text.trim().isNotEmpty;
    return SingleChildScrollView(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SaTextField(
            key: const Key('shell.gitDiff.prTitleField'),
            controller: _titleController,
            onChanged: (_) {
              setState(() {});
              _syncDirty();
            },
            labelWidget: const Text('标题'),
            hint: '输入 PR 标题',
          ),
          const SizedBox(height: 10),
          SaTextField(
            key: const Key('shell.gitDiff.prBodyField'),
            controller: _bodyController,
            onChanged: (_) => _syncDirty(),
            labelWidget: const Text('说明'),
            hint: '简述本次改动内容...',
            maxLines: 4,
          ),
          const SizedBox(height: 10),
          SaTextField(
            key: const Key('shell.gitDiff.prBaseField'),
            controller: _baseController,
            onChanged: (_) => _syncDirty(),
            labelWidget: const Text('目标基线分支（可选）'),
            hint: '留空使用仓库默认分支',
          ),
          const SizedBox(height: 10),
          SaCheckbox(
            value: _isDraft,
            onChanged: (raw) {
              final v = raw ?? false;
              setState(() => _isDraft = v);
              _syncDirty();
            },
            labelWidget: Text('创建为草稿 PR', style: theme.typography.body.xs),
          ),
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              SaButton.custom(
                variant: SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: widget.guard.requestClose,
                child: const Text('取消'),
              ),
              SaButton.custom(
                key: const Key('shell.gitDiff.confirmCreatePrButton'),
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: canSubmit
                    ? () => Navigator.of(context).pop((
                        title: _titleController.text.trim(),
                        body: _bodyController.text.trim(),
                        baseRef: _baseController.text.trim().isEmpty
                            ? null
                            : _baseController.text.trim(),
                        draft: _isDraft,
                      ))
                    : null,
                child: const Text('创建 PR'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

typedef MergePrInput = ({String method, bool deleteBranch});

Future<MergePrInput?> showMergePrConfirmDialog(
  BuildContext context, {
  required PullRequestInfoView pr,
}) async {
  var method = 'squash';
  var deleteBranch = false;
  return showAppDialog<MergePrInput>(
    context: context,
    builder: (dialogCtx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final tokens = ctx.visualTokens;
        final theme = ctx.theme;
        return Semantics(
          role: SemanticsRole.dialog,
          container: true,
          explicitChildNodes: true,
          scopesRoute: true,
          namesRoute: true,
          label: '确认合并 PR #${pr.number}？',
          child: SaDialog.custom(
            constraints: responsiveDialogConstraints(
              dialogCtx,
              minWidth: 360,
              maxWidth: 440,
              maxHeight: 620,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SemanticHeading(
                    level: 2,
                    child: Text(
                      '确认合并 PR #${pr.number}？',
                      style: theme.typography.body.md.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    pr.title,
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textPrimary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (pr.hasFailingChecks || pr.hasPendingChecks) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: tokens.statusWarningSurface,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        border: Border.all(color: tokens.statusWarningBorder),
                      ),
                      child: Text(
                        pr.hasFailingChecks
                            ? '注意：当前有 ${pr.checksFailed} 项 CI 检查失败。'
                            : '提示：当前有 ${pr.checksPending} 项 CI 检查仍在运行中。',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          color: tokens.statusWarning,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    '合并方式',
                    style: theme.typography.body.xs.copyWith(
                      fontWeight: FontWeight.w500,
                      color: tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final m in const ['squash', 'merge', 'rebase'])
                        SaButton.custom(
                          variant: method == m
                              ? SaButtonVariant.primary
                              : SaButtonVariant.outline,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: () => setDialogState(() => method = m),
                          child: Text(prMergeMethodLabel(m)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SaCheckbox(
                    value: deleteBranch,
                    onChanged: (raw) {
                      final v = raw ?? false;
                      setDialogState(() => deleteBranch = v);
                    },
                    labelWidget: Text(
                      '合并后删除源分支',
                      style: theme.typography.body.xs,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      SaButton.custom(
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () => Navigator.of(dialogCtx).pop(),
                        child: const Text('取消'),
                      ),
                      SaButton.custom(
                        key: const Key('shell.gitDiff.confirmMergePrButton'),
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () => Navigator.of(dialogCtx)
                            .pop((method: method, deleteBranch: deleteBranch)),
                        child: const Text('确认合并'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
