import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/fs_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';

/// Contextual PR & Checks action bar rendered inside `GitDiffTab` below the
/// main toolbar, matching the approved Stitch review panel layout.
class GitPrActionBar extends StatelessWidget {
  final GitStatusView status;
  final PrStatusView? prStatus;
  final bool prLoading;
  final bool mutationBusy;
  final String? mutationError;
  final String? mutationNotice;
  final VoidCallback onCommitOrPush;
  final VoidCallback onCreatePr;
  final VoidCallback onOpenPr;
  final VoidCallback onFixChecks;
  final VoidCallback onMergePr;
  final VoidCallback onDismissFeedback;

  const GitPrActionBar({
    super.key,
    required this.status,
    required this.prStatus,
    required this.prLoading,
    required this.mutationBusy,
    required this.mutationError,
    required this.mutationNotice,
    required this.onCommitOrPush,
    required this.onCreatePr,
    required this.onOpenPr,
    required this.onFixChecks,
    required this.onMergePr,
    required this.onDismissFeedback,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final branch = status.branch ?? prStatus?.branch ?? 'HEAD';
    final uncommittedCount = status.files.length;
    final pr = prStatus?.pr;
    final ghReady = prStatus?.ghReady ?? false;
    final showGhNotice =
        prStatus != null &&
        !prStatus!.ghReady &&
        (prStatus!.ghNotice?.isNotEmpty ?? false);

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
                        branch,
                        key: const Key('shell.gitDiff.branchName'),
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  if (uncommittedCount > 0)
                    _StatusPill(
                      key: const Key('shell.gitDiff.uncommittedBadge'),
                      label: '$uncommittedCount uncommitted',
                      bgColor: tokens.hover,
                      borderColor: tokens.borderSubtle,
                      fgColor: tokens.textSecondary,
                    ),
                  if (pr != null) ...[
                    InkWell(
                      key: const Key('shell.gitDiff.prBadge'),
                      onTap: onOpenPr,
                      borderRadius: BorderRadius.circular(999),
                      child: _StatusPill(
                        label: pr.isDraft
                            ? 'PR #${pr.number} · Draft'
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
                        label: 'Conflicts',
                        bgColor: tokens.dangerSurface,
                        borderColor: tokens.dangerText.withValues(alpha: 0.35),
                        fgColor: tokens.dangerText,
                      ),
                    if (pr.changesRequested)
                      _StatusPill(
                        key: const Key('shell.gitDiff.changesRequestedBadge'),
                        icon: FLucideIcons.messageSquareWarning,
                        label: 'Changes Requested',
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
                ],
              ),
              // Right action buttons cluster
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _ActionBarButton(
                    key: const Key('shell.gitDiff.commitPushButton'),
                    label: uncommittedCount > 0 ? 'Commit & Push' : 'Push',
                    primary: false,
                    disabled: mutationBusy,
                    onTap: onCommitOrPush,
                  ),
                  if (pr == null && ghReady)
                    _ActionBarButton(
                      key: const Key('shell.gitDiff.createPrButton'),
                      label: 'Create PR',
                      primary: true,
                      disabled: mutationBusy,
                      onTap: onCreatePr,
                    ),
                  if (pr != null && pr.hasFailingChecks)
                    _ActionBarButton(
                      key: const Key('shell.gitDiff.fixChecksButton'),
                      label: 'Fix Checks',
                      primary: false,
                      danger: true,
                      disabled: mutationBusy,
                      onTap: onFixChecks,
                    ),
                  if (pr != null)
                    _ActionBarButton(
                      key: const Key('shell.gitDiff.openPrButton'),
                      label: 'Open PR',
                      primary: false,
                      disabled: false,
                      onTap: onOpenPr,
                    ),
                  if (pr != null && pr.isOpen)
                    _ActionBarButton(
                      key: const Key('shell.gitDiff.mergePrButton'),
                      label: 'Merge PR',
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
                    prStatus!.ghNotice!,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      color: tokens.textPrimary,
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
                      ? tokens.dangerText.withValues(alpha: 0.3)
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
                  child: Text(
                    mutationError ?? mutationNotice ?? '',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      color: mutationError != null
                          ? tokens.dangerText
                          : tokens.statusSuccess,
                    ),
                  ),
                ),
                AppIconButton(
                  semanticLabel: 'Dismiss notice',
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
        label: 'No Checks',
        bgColor: tokens.hover,
        borderColor: tokens.borderSubtle,
        fgColor: tokens.textSecondary,
      );
    } else if (pr.hasFailingChecks) {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        icon: FLucideIcons.circleX,
        label: 'Checks Failing (${pr.checksFailed}/${pr.checksTotal})',
        bgColor: tokens.dangerSurface,
        borderColor: tokens.dangerText.withValues(alpha: 0.35),
        fgColor: tokens.dangerText,
      );
    } else if (pr.hasPendingChecks) {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        icon: FLucideIcons.clock,
        label: 'Checks Running (${pr.checksPassed}/${pr.checksTotal})',
        bgColor: tokens.statusWarningSurface,
        borderColor: tokens.statusWarningBorder,
        fgColor: tokens.statusWarning,
      );
    } else {
      pill = _StatusPill(
        key: const Key('shell.gitDiff.checksPill'),
        icon: FLucideIcons.checkCircle2,
        label: 'Checks Passing (${pr.checksPassed}/${pr.checksTotal})',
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
        borderRadius: BorderRadius.circular(999),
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
  final String label;
  final bool primary;
  final bool danger;
  final bool disabled;
  final VoidCallback onTap;

  const _ActionBarButton({
    super.key,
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
        ? tokens.dangerText.withValues(alpha: 0.4)
        : tokens.borderSubtle;

    return InkWell(
      onTap: disabled ? null : onTap,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          border: Border.all(color: border),
        ),
        child: Text(
          label,
          style: theme.typography.body.xs.copyWith(
            fontSize: 11.5,
            fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
            color: fg,
          ),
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
}) {
  return showFDialog<CommitAndPushInput>(
    context: context,
    builder: (dialogCtx, style, animation) => FDialog(
      style: style,
      animation: animation,
      constraints: const BoxConstraints(minWidth: 360, maxWidth: 460),
      builder: (_, _) => _CommitAndPushDialogBody(
        branch: branch,
        uncommittedCount: uncommittedCount,
      ),
    ),
  );
}

class _CommitAndPushDialogBody extends StatefulWidget {
  final String branch;
  final int uncommittedCount;

  const _CommitAndPushDialogBody({
    required this.branch,
    required this.uncommittedCount,
  });

  @override
  State<_CommitAndPushDialogBody> createState() =>
      _CommitAndPushDialogBodyState();
}

class _CommitAndPushDialogBodyState extends State<_CommitAndPushDialogBody> {
  final TextEditingController _controller = TextEditingController();
  bool _stageAll = true;
  bool _pushAfterCommit = true;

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
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Commit & Push (${widget.branch})',
            style: theme.typography.body.md.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${widget.uncommittedCount} uncommitted change(s) in working tree.',
            style: theme.typography.body.xs.copyWith(
              color: tokens.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          FTextField(
            key: const Key('shell.gitDiff.commitMessageField'),
            control: FTextFieldControl.managed(
              controller: _controller,
              onChange: (_) => setState(() {}),
            ),
            label: const Text('Commit message'),
            hint: 'feat: describe your changes',
            maxLines: 3,
          ),
          const SizedBox(height: 10),
          FCheckbox(
            value: _stageAll,
            onChange: (v) => setState(() => _stageAll = v),
            label: Text(
              'Stage all changes (git add -A)',
              style: theme.typography.body.xs,
            ),
          ),
          const SizedBox(height: 8),
          FCheckbox(
            key: const Key('shell.gitDiff.pushAfterCommitCheckbox'),
            value: _pushAfterCommit,
            onChange: (v) => setState(() => _pushAfterCommit = v),
            label: Text(
              'Push branch "${widget.branch}" to origin (fast-forward only)',
              style: theme.typography.body.xs,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              FButton(
                variant: FButtonVariant.outline,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 8),
              FButton(
                key: const Key('shell.gitDiff.confirmCommitButton'),
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: canSubmit
                    ? () => Navigator.of(context).pop((
                        message: _controller.text.trim(),
                        stageAll: _stageAll,
                        push: _pushAfterCommit,
                      ))
                    : null,
                child: Text(
                  _pushAfterCommit ? 'Confirm Commit & Push' : 'Commit',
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
}) async {
  final confirmed = await showFDialog<bool>(
    context: context,
    builder: (dialogCtx, style, animation) => FDialog(
      style: style,
      animation: animation,
      constraints: const BoxConstraints(minWidth: 340, maxWidth: 420),
      builder: (_, _) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Push branch "$branch"?',
              style: dialogCtx.theme.typography.body.md.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'This will push local commits on "$branch" to origin (force-push is disabled).',
              style: dialogCtx.theme.typography.body.xs.copyWith(
                color: dialogCtx.visualTokens.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                FButton(
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => Navigator.of(dialogCtx).pop(false),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FButton(
                  key: const Key('shell.gitDiff.confirmPushButton'),
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => Navigator.of(dialogCtx).pop(true),
                  child: const Text('Confirm Push'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  return confirmed == true;
}

Future<bool> showRevertFileConfirmDialog(
  BuildContext context, {
  required String filePath,
}) async {
  final confirmed = await showFDialog<bool>(
    context: context,
    builder: (dialogCtx, style, animation) => FDialog(
      style: style,
      animation: animation,
      constraints: const BoxConstraints(minWidth: 340, maxWidth: 420),
      builder: (_, _) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Revert file changes?',
              style: dialogCtx.theme.typography.body.md.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Discard all local changes in "$filePath"? This action cannot be undone.',
              style: dialogCtx.theme.typography.body.xs.copyWith(
                color: dialogCtx.visualTokens.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                FButton(
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => Navigator.of(dialogCtx).pop(false),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FButton(
                  key: const Key('shell.gitDiff.confirmRevertButton'),
                  variant: FButtonVariant.destructive,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => Navigator.of(dialogCtx).pop(true),
                  child: const Text('Revert File'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  return confirmed == true;
}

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
  return showFDialog<CreatePrInput>(
    context: context,
    builder: (dialogCtx, style, animation) => FDialog(
      style: style,
      animation: animation,
      constraints: const BoxConstraints(minWidth: 380, maxWidth: 480),
      builder: (_, _) =>
          _CreatePrDialogBody(branch: branch, defaultBaseRef: defaultBaseRef),
    ),
  );
}

class _CreatePrDialogBody extends StatefulWidget {
  final String branch;
  final String? defaultBaseRef;

  const _CreatePrDialogBody({required this.branch, this.defaultBaseRef});

  @override
  State<_CreatePrDialogBody> createState() => _CreatePrDialogBodyState();
}

class _CreatePrDialogBodyState extends State<_CreatePrDialogBody> {
  late final TextEditingController _titleController = TextEditingController(
    text: widget.branch.replaceAll(RegExp(r'[-_/]+'), ' ').trim(),
  );
  final TextEditingController _bodyController = TextEditingController();
  late final TextEditingController _baseController = TextEditingController(
    text: widget.defaultBaseRef ?? '',
  );
  bool _isDraft = false;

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
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Create Pull Request',
            style: theme.typography.body.md.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          FTextField(
            key: const Key('shell.gitDiff.prTitleField'),
            control: FTextFieldControl.managed(
              controller: _titleController,
              onChange: (_) => setState(() {}),
            ),
            label: const Text('Title'),
            hint: 'Pull request title',
          ),
          const SizedBox(height: 10),
          FTextField(
            key: const Key('shell.gitDiff.prBodyField'),
            control: FTextFieldControl.managed(controller: _bodyController),
            label: const Text('Description'),
            hint: 'Summary of changes...',
            maxLines: 4,
          ),
          const SizedBox(height: 10),
          FTextField(
            key: const Key('shell.gitDiff.prBaseField'),
            control: FTextFieldControl.managed(controller: _baseController),
            label: const Text('Base branch (optional)'),
            hint: 'Default repository branch',
          ),
          const SizedBox(height: 10),
          FCheckbox(
            value: _isDraft,
            onChange: (v) => setState(() => _isDraft = v),
            label: Text(
              'Create as draft pull request',
              style: theme.typography.body.xs,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              FButton(
                variant: FButtonVariant.outline,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 8),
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
                child: const Text('Create PR'),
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
        return FDialog(
          style: style,
          animation: animation,
          constraints: const BoxConstraints(minWidth: 360, maxWidth: 440),
          builder: (_, _) => SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Merge PR #${pr.number}?',
                  style: theme.typography.body.md.copyWith(
                    fontWeight: FontWeight.w600,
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
                          ? 'Warning: ${pr.checksFailed} CI check(s) are currently failing.'
                          : 'Note: ${pr.checksPending} CI check(s) are still running.',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: tokens.statusWarning,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Text(
                  'Merge strategy',
                  style: theme.typography.body.xs.copyWith(
                    fontWeight: FontWeight.w500,
                    color: tokens.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final m in const ['squash', 'merge', 'rebase'])
                      FButton(
                        variant: method == m
                            ? FButtonVariant.primary
                            : FButtonVariant.outline,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => setDialogState(() => method = m),
                        child: Text(m),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                FCheckbox(
                  value: deleteBranch,
                  onChange: (v) => setDialogState(() => deleteBranch = v),
                  label: Text(
                    'Delete branch after merge',
                    style: theme.typography.body.xs,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FButton(
                      variant: FButtonVariant.outline,
                      size: FButtonSizeVariant.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => Navigator.of(dialogCtx).pop(),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FButton(
                      key: const Key('shell.gitDiff.confirmMergePrButton'),
                      size: FButtonSizeVariant.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => Navigator.of(dialogCtx)
                          .pop((method: method, deleteBranch: deleteBranch)),
                      child: const Text('Confirm Merge'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
