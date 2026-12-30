import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/fs_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/guarded_authoring_dialog.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/live_status_region.dart';
import '../../../core/widgets/semantic_heading.dart';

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
  });

  @override
  Widget build(BuildContext context) {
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

    return Column(
      key: const Key('shell.gitDiff.prBar'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: tokens.panel,
            border: Border(bottom: BorderSide(color: tokens.hairline)),
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Left status cluster: branch, uncommitted count, PR badge, CI pill
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        FLucideIcons.gitBranch,
                        size: 14,
                        color: tokens.textSecondary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        headerBranchLabel,
                        key: const Key('shell.gitDiff.branchName'),
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  if (isCrossBranchReadOnly) ...[
                    _StatusPill(
                      key: const Key('shell.gitDiff.readOnlyCompareBadge'),
                      icon: FLucideIcons.eye,
                      label: '只读审查（当前: $branch）',
                      bgColor: tokens.statusInfoSurface,
                      borderColor: tokens.statusInfoBorder,
                      fgColor: tokens.statusInfo,
                    ),
                    if (diffFileCount > 0)
                      _StatusPill(
                        key: const Key('shell.gitDiff.diffCountBadge'),
                        label: '$diffFileCount 个差异文件',
                        bgColor: tokens.hover,
                        borderColor: tokens.borderSubtle,
                        fgColor: tokens.textSecondary,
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
                    _StatusPill(
                      key: const Key('shell.gitDiff.diffCountBadge'),
                      label: '$diffFileCount 个差异文件',
                      bgColor: tokens.hover,
                      borderColor: tokens.borderSubtle,
                      fgColor: tokens.textSecondary,
                    ),
                  if (!isCrossBranchReadOnly && uncommittedCount > 0)
                    _StatusPill(
                      key: const Key('shell.gitDiff.uncommittedBadge'),
                      label: '$uncommittedCount 个未提交变更',
                      bgColor: tokens.hover,
                      borderColor: tokens.borderSubtle,
                      fgColor: tokens.textSecondary,
                    ),
                  if (pr != null) ...[
                    FocusableInteractiveControl(
                      key: const Key('shell.gitDiff.prBadge'),
                      semanticLabel: '打开 PR #${pr.number}',
                      onTap: onOpenPr,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusFull,
                      ),
                      child: _StatusPill(
                        label: pr.isDraft
                            ? 'PR #${pr.number} · 草稿'
                            : pr.isOpen
                            ? 'PR #${pr.number}'
                            : 'PR #${pr.number} · ${pr.state}',
                        bgColor: tokens.hover,
                        borderColor: tokens.borderSubtle,
                        fgColor: tokens.textPrimary,
                      ),
                    ),
                    _buildChecksPill(context, pr),
                    if (pr.hasMergeConflicts)
                      _StatusPill(
                        key: const Key('shell.gitDiff.conflictBadge'),
                        icon: FLucideIcons.triangleAlert,
                        label: '存在冲突',
                        bgColor: tokens.dangerSurface,
                        borderColor: tokens.alertBorder,
                        fgColor: tokens.dangerText,
                      ),
                    if (pr.changesRequested)
                      _StatusPill(
                        key: const Key('shell.gitDiff.changesRequestedBadge'),
                        icon: FLucideIcons.messageSquareWarning,
                        label: '需修改',
                        bgColor: tokens.statusWarningSurface,
                        borderColor: tokens.statusWarningBorder,
                        fgColor: tokens.statusWarning,
                      ),
                  ] else if (prLoading)
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: tokens.textTertiary,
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
                              AppVisualTokens.radiusFull,
                            ),
                            child: _StatusPill(
                              icon: FLucideIcons.listTodo,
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
                            icon: FLucideIcons.listTodo,
                            label: '$openTodoCount 项待办未完成',
                            bgColor: tokens.statusWarningSurface,
                            borderColor: tokens.statusWarningBorder,
                            fgColor: tokens.statusWarning,
                          ),
                ],
              ),
              // Right action buttons cluster
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (onAiReview != null)
                    _ActionBarButton(
                      key: const Key('shell.gitDiff.aiReviewButton'),
                      icon: FLucideIcons.sparkles,
                      label: 'AI 评审',
                      primary: false,
                      disabled: aiReviewDisabled || mutationBusy,
                      onTap: onAiReview!,
                    ),
                  if (hasExternalPr && onOpenExternalPr != null)
                    _ActionBarButton(
                      key: const Key('shell.gitDiff.openExternalPrButton'),
                      label: '打开 PR/MR',
                      primary: false,
                      disabled: false,
                      onTap: onOpenExternalPr!,
                    ),
                  if (effectiveCanMutate)
                    _ActionBarButton(
                      key: const Key('shell.gitDiff.commitPushButton'),
                      label: commitPushLabel,
                      primary: false,
                      disabled: commitPushDisabled,
                      onTap: onCommitOrPush,
                    ),
                  if (effectiveCanMutate &&
                      pr == null &&
                      ghReady &&
                      !isDetachedHead)
                    _ActionBarButton(
                      key: const Key('shell.gitDiff.createPrButton'),
                      label: '创建 PR',
                      primary: true,
                      disabled: mutationBusy,
                      onTap: onCreatePr,
                    ),
                  if (pr != null && pr.hasFailingChecks)
                    _ActionBarButton(
                      key: const Key('shell.gitDiff.fixChecksButton'),
                      label: '修复检查',
                      primary: false,
                      danger: true,
                      disabled: mutationBusy,
                      onTap: onFixChecks,
                    ),
                  if (pr != null)
                    _ActionBarButton(
                      key: const Key('shell.gitDiff.openPrButton'),
                      label: '打开 PR',
                      primary: false,
                      disabled: false,
                      onTap: onOpenPr,
                    ),
                  if (effectiveCanMutate && pr != null && pr.isOpen)
                    openTodoCount > 0
                        ? AppTooltip(
                            message: '还有 $openTodoCount 项待办未完成，全部完成后才可合并 PR',
                            child: _ActionBarButton(
                              key: const Key('shell.gitDiff.mergePrButton'),
                              label: '合并 PR',
                              primary: true,
                              disabled: true,
                              onTap: onMergePr,
                            ),
                          )
                        : _ActionBarButton(
                            key: const Key('shell.gitDiff.mergePrButton'),
                            label: '合并 PR',
                            primary: true,
                            disabled: mutationBusy || pr.hasMergeConflicts,
                            onTap: onMergePr,
                          ),
                ],
              ),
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
                Icon(FLucideIcons.info, size: 13, color: tokens.statusInfo),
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
                  FLucideIcons.circleAlert,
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
                      ? FLucideIcons.circleAlert
                      : FLucideIcons.checkCircle2,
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
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.xs,
                  onPress: onDismissFeedback,
                  child: Icon(
                    FLucideIcons.x,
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
        icon: FLucideIcons.circleX,
        label: '检查失败 (${pr.checksFailed}/${pr.checksTotal})',
        bgColor: tokens.dangerSurface,
        borderColor: tokens.alertBorder,
        fgColor: tokens.dangerText,
      );
    } else if (pr.hasPendingChecks) {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        icon: FLucideIcons.clock,
        label: '检查运行中 (${pr.checksPassed}/${pr.checksTotal})',
        bgColor: tokens.statusWarningSurface,
        borderColor: tokens.statusWarningBorder,
        fgColor: tokens.statusWarning,
      );
    } else if (pr.checksPassed == 0) {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        icon: FLucideIcons.minusCircle,
        label: '检查已跳过 (${pr.checksTotal})',
        bgColor: tokens.hover,
        borderColor: tokens.borderSubtle,
        fgColor: tokens.textSecondary,
      );
    } else {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        icon: FLucideIcons.checkCircle2,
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
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionBarButton extends StatelessWidget {
  final IconData? icon;
  final String label;
  final bool primary;
  final bool danger;
  final bool disabled;
  final VoidCallback onTap;

  const _ActionBarButton({
    super.key,
    this.icon,
    required this.label,
    required this.primary,
    this.danger = false,
    required this.disabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final bg = disabled
        ? tokens.actionDisabledBg
        : primary
        ? tokens.actionBg
        : danger
        ? tokens.dangerSurface
        : tokens.canvas;
    final fg = disabled
        ? tokens.actionDisabledFg
        : primary
        ? tokens.actionFg
        : danger
        ? tokens.dangerText
        : tokens.textPrimary;
    final border = primary
        ? Colors.transparent
        : danger
        ? tokens.alertBorder
        : tokens.borderSubtle;

    return FocusableInteractiveControl(
      semanticLabel: label,
      onTap: disabled ? null : onTap,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          border: Border.all(color: border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 12.5, color: fg),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: theme.typography.body.xs.copyWith(
                fontSize: 11.5,
                fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ),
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
          FTextField(
            key: const Key('shell.gitDiff.commitMessageField'),
            control: FTextFieldControl.managed(
              controller: _controller,
              onChange: (_) {
                setState(() {});
                _syncDirty();
              },
            ),
            label: const Text('提交说明'),
            hint: 'feat: 描述本次改动',
            maxLines: 3,
          ),
          const SizedBox(height: 10),
          FCheckbox(
            value: _stageAll,
            onChange: (v) {
              setState(() => _stageAll = v);
              _syncDirty();
            },
            label: Text('暂存全部安全变更（自动拦截敏感文件）', style: theme.typography.body.xs),
          ),
          const SizedBox(height: 8),
          FCheckbox(
            key: const Key('shell.gitDiff.pushAfterCommitCheckbox'),
            value: _pushAfterCommit,
            enabled: !widget.isDetachedHead,
            onChange: widget.isDetachedHead
                ? null
                : (v) {
                    setState(() => _pushAfterCommit = v);
                    _syncDirty();
                  },
            label: Text(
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
              FButton(
                variant: FButtonVariant.outline,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: widget.guard.requestClose,
                child: const Text('取消'),
              ),
              FButton(
                key: const Key('shell.gitDiff.confirmCommitButton'),
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: canSubmit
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
          FTextField(
            key: const Key('shell.gitDiff.prTitleField'),
            control: FTextFieldControl.managed(
              controller: _titleController,
              onChange: (_) {
                setState(() {});
                _syncDirty();
              },
            ),
            label: const Text('标题'),
            hint: '输入 PR 标题',
          ),
          const SizedBox(height: 10),
          FTextField(
            key: const Key('shell.gitDiff.prBodyField'),
            control: FTextFieldControl.managed(
              controller: _bodyController,
              onChange: (_) => _syncDirty(),
            ),
            label: const Text('说明'),
            hint: '简述本次改动内容...',
            maxLines: 4,
          ),
          const SizedBox(height: 10),
          FTextField(
            key: const Key('shell.gitDiff.prBaseField'),
            control: FTextFieldControl.managed(
              controller: _baseController,
              onChange: (_) => _syncDirty(),
            ),
            label: const Text('目标基线分支（可选）'),
            hint: '留空使用仓库默认分支',
          ),
          const SizedBox(height: 10),
          FCheckbox(
            value: _isDraft,
            onChange: (v) {
              setState(() => _isDraft = v);
              _syncDirty();
            },
            label: Text('创建为草稿 PR', style: theme.typography.body.xs),
          ),
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              FButton(
                variant: FButtonVariant.outline,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: widget.guard.requestClose,
                child: const Text('取消'),
              ),
              FButton(
                key: const Key('shell.gitDiff.confirmCreatePrButton'),
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: canSubmit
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
  return showFDialog<MergePrInput>(
    context: context,
    builder: (dialogCtx, style, animation) => StatefulBuilder(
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
          child: FDialog(
            style: style,
            animation: animation,
            constraints: responsiveDialogConstraints(
              dialogCtx,
              minWidth: 360,
              maxWidth: 440,
              maxHeight: 620,
            ),
            builder: (_, _) => SingleChildScrollView(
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
                        FButton(
                          variant: method == m
                              ? FButtonVariant.primary
                              : FButtonVariant.outline,
                          size: FButtonSizeVariant.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPress: () => setDialogState(() => method = m),
                          child: Text(prMergeMethodLabel(m)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  FCheckbox(
                    value: deleteBranch,
                    onChange: (v) => setDialogState(() => deleteBranch = v),
                    label: Text('合并后删除源分支', style: theme.typography.body.xs),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FButton(
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => Navigator.of(dialogCtx).pop(),
                        child: const Text('取消'),
                      ),
                      FButton(
                        key: const Key('shell.gitDiff.confirmMergePrButton'),
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => Navigator.of(dialogCtx)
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
