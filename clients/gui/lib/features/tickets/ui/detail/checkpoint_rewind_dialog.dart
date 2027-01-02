import 'dart:math' as math;

import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/live_status_region.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../git_diff/state/diff_parser.dart';
import '../../state/ticket_detail_bloc.dart';
import '../shared/ticket_actions.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/widgets/app_dialog.dart';

/// Opens a Forui two-pane modal listing automatic private Git ref checkpoints
/// for [ticket], previewing the file diff against the current working tree, and
/// allowing the user to restore any checkpoint (with an automatic pre-rewind
/// safety checkpoint).
Future<void> showCheckpointRewindDialog(
  BuildContext context, {
  required TicketSummary ticket,
  String? initialCheckpointId,
}) async {
  final bloc = context.read<TicketDetailBloc>();
  bloc.add(TicketCheckpointsRequested(ticketId: ticket.id));
  await showAppDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) => BlocProvider<TicketDetailBloc>.value(
      value: bloc,
      child: Semantics(
        role: SemanticsRole.dialog,
        container: true,
        explicitChildNodes: true,
        scopesRoute: true,
        namesRoute: true,
        label: '检查点回退 · ${ticket.id}',
        child: SaDialog.custom(
          constraints: responsiveDialogConstraints(
            dialogContext,
            minWidth: 280,
            maxWidth: 840,
            maxHeight: 740,
          ),
          child: _CheckpointRewindDialogBody(
            ticket: ticket,
            initialCheckpointId: initialCheckpointId,
            onBranchCreated: (childTicketId) {
              if (context.mounted) {
                openTicketInRightPanel(context, childTicketId);
              }
            },
          ),
        ),
      ),
    ),
  );
}

class _CheckpointRewindDialogBody extends StatefulWidget {
  final TicketSummary ticket;
  final String? initialCheckpointId;
  final ValueChanged<String>? onBranchCreated;

  const _CheckpointRewindDialogBody({
    required this.ticket,
    this.initialCheckpointId,
    this.onBranchCreated,
  });

  @override
  State<_CheckpointRewindDialogBody> createState() =>
      _CheckpointRewindDialogBodyState();
}

class _CheckpointRewindDialogBodyState
    extends State<_CheckpointRewindDialogBody> {
  String? _selectedCheckpointId;
  String? _selectedFilePath;
  String? _pendingFrameDiffId;

  String _formatFullTimestamp(int epochMs) {
    if (epochMs <= 0) return '-';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  String _formatShortTime(int epochMs) {
    if (epochMs <= 0) return '-';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(dt.hour)}:${two(dt.minute)}';
  }

  String _checkpointTitle(TicketCheckpointView cp, int index, int totalCount) {
    final snippet = cp.promptSnippet?.trim();
    if (snippet != null && snippet.isNotEmpty) return snippet;
    if (cp.isPreRewind) return '回退前备份';
    if (index == totalCount - 1) return '初始工作区状态';
    return '轮次前检查点';
  }

  String _checkpointSubtitle(TicketCheckpointView cp) {
    if (cp.isPreRewind) return '自动安全备份';
    final count = cp.changedFileCount;
    if (count != null) {
      return count == 0 ? '本轮无文件变更' : '本轮变更 $count 个文件';
    }
    if (cp.filesChanged == true) return '本轮有文件变更';
    if (cp.filesChanged == false) return '本轮无文件变更';
    return cp.id;
  }

  TicketCheckpointView? _resolveSelectedCheckpoint(
    List<TicketCheckpointView> checkpoints,
  ) {
    if (checkpoints.isEmpty) return null;
    if (_selectedCheckpointId != null) {
      for (final cp in checkpoints) {
        if (cp.id == _selectedCheckpointId) return cp;
      }
    }
    if (widget.initialCheckpointId != null) {
      for (final cp in checkpoints) {
        if (cp.id == widget.initialCheckpointId) return cp;
      }
    }
    return checkpoints.first;
  }

  CheckpointDiffFile? _resolveSelectedFile(TicketCheckpointDiff? diff) {
    if (diff == null || diff.files.isEmpty) return null;
    if (_selectedFilePath != null) {
      for (final f in diff.files) {
        if (f.path == _selectedFilePath) return f;
      }
    }
    return diff.files.first;
  }

  void _ensureDiffRequested(
    TicketDetailState detail,
    TicketSummary activeTicket,
    TicketCheckpointView? selected,
  ) {
    if (selected == null || !detail.checkpointsIsGitWorkspace) return;
    if (detail.loadingCheckpoints) return;
    if (detail.checkpointDiffs.containsKey(selected.id)) return;
    if (detail.loadingCheckpointDiffIds.contains(selected.id)) return;
    if (detail.checkpointDiffErrors.containsKey(selected.id)) return;
    if (_pendingFrameDiffId == selected.id) return;

    final targetId = selected.id;
    _pendingFrameDiffId = targetId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pendingFrameDiffId == targetId) {
        _pendingFrameDiffId = null;
      }
      if (!mounted) return;
      context.read<TicketDetailBloc>().add(
        TicketCheckpointDiffRequested(
          ticketId: activeTicket.id,
          checkpointId: targetId,
        ),
      );
    });
  }

  void _selectCheckpoint(String ticketId, String checkpointId) {
    setState(() {
      _selectedCheckpointId = checkpointId;
      _selectedFilePath = null;
      _pendingFrameDiffId = null;
    });
    context.read<TicketDetailBloc>().add(
      TicketCheckpointDiffRequested(
        ticketId: ticketId,
        checkpointId: checkpointId,
      ),
    );
  }

  Future<void> _confirmAndRewind(
    BuildContext context, {
    required TicketCheckpointView checkpoint,
    required bool hasUncommittedChanges,
  }) async {
    final bloc = context.read<TicketDetailBloc>();
    final nav = Navigator.of(context);
    final ts = _formatFullTimestamp(checkpoint.createdAt);
    final desc = hasUncommittedChanges
        ? '当前工作区存在未提交改动。系统会在恢复前自动创建一个回退前安全检查点，然后把工作区文件恢复到 $ts 的状态（不会修改 Git 分支提交历史与暂存区，恢复后请重新检查 git status）。'
        : '系统会在恢复前自动创建一个回退前安全检查点，然后把工作区文件恢复到 $ts 的状态（不会修改 Git 分支提交历史与暂存区，恢复后请重新检查 git status）。';
    final confirmed = await showConfirmActionDialog(
      context,
      title: '确定恢复到该检查点？',
      description: desc,
      confirmLabel: '确认恢复',
      destructive: true,
      confirmButtonKey: const Key('shell.rewindDialog.confirmRestore'),
    );
    if (!confirmed) return;
    bloc.add(
      TicketRewindRequested(
        ticketId: widget.ticket.id,
        checkpointId: checkpoint.id,
      ),
    );
    if (nav.mounted) nav.pop();
  }

  Future<void> _branchFromCheckpoint(
    BuildContext context, {
    required TicketCheckpointView checkpoint,
  }) async {
    final bloc = context.read<TicketDetailBloc>();
    final nav = Navigator.of(context);
    try {
      final result = await bloc.branchTicketNow(
        ticketId: widget.ticket.id,
        checkpointId: checkpoint.id,
      );
      if (nav.mounted) nav.pop();
      widget.onBranchCreated?.call(result.ticket.id);
    } catch (_) {
      // Failure state and toast are surfaced via TicketDetailBloc.
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return BlocBuilder<TicketDetailBloc, TicketDetailState>(
      buildWhen: (prev, curr) =>
          prev.ticket?.id != curr.ticket?.id ||
          prev.ticket?.phase != curr.ticket?.phase ||
          prev.loadingCheckpoints != curr.loadingCheckpoints ||
          prev.checkpointsError != curr.checkpointsError ||
          prev.checkpointsIsGitWorkspace != curr.checkpointsIsGitWorkspace ||
          prev.checkpointsHasUncommittedChanges !=
              curr.checkpointsHasUncommittedChanges ||
          prev.checkpoints != curr.checkpoints ||
          prev.rewinding != curr.rewinding ||
          prev.branching != curr.branching ||
          prev.checkpointDiffs != curr.checkpointDiffs ||
          prev.loadingCheckpointDiffIds != curr.loadingCheckpointDiffIds ||
          prev.checkpointDiffErrors != curr.checkpointDiffErrors,
      builder: (context, detail) {
        final activeTicket = detail.ticket ?? widget.ticket;
        final isWorking = activeTicket.phase.isWorking;
        final selected = _resolveSelectedCheckpoint(detail.checkpoints);
        _ensureDiffRequested(detail, activeTicket, selected);
        final selectedDiff = selected == null
            ? null
            : detail.checkpointDiffs[selected.id];

        return KeyedSubtree(
          key: const Key('shell.rewindDialog'),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(context, theme, tokens, activeTicket),
                if (isWorking) ...[
                  const SizedBox(height: 10),
                  Container(
                    key: const Key('shell.rewindDialog.workingWarning'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.dangerSurface,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      border: Border.all(color: tokens.alertBorder),
                    ),
                    child: LiveStatusRegion(
                      label: '当前工单有任务正在运行，请先点击「停止」后再执行工作区回退或创建分支工单。',
                      kind: LiveStatusKind.alert,
                      child: Text(
                        '当前工单有任务正在运行，请先点击「停止」后再执行工作区回退或创建分支工单。',
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.dangerText,
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                _buildBody(
                  context,
                  theme: theme,
                  tokens: tokens,
                  detail: detail,
                  activeTicket: activeTicket,
                  selected: selected,
                  selectedDiff: selectedDiff,
                ),
                const SizedBox(height: 12),
                Container(height: 1, color: tokens.hairline),
                const SizedBox(height: 12),
                _buildFooter(
                  context,
                  theme: theme,
                  tokens: tokens,
                  detail: detail,
                  selected: selected,
                  isWorking: isWorking,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeader(
    BuildContext context,
    AppThemeData theme,
    AppVisualTokens tokens,
    TicketSummary activeTicket,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(LucideIcons.history, size: 16, color: tokens.textPrimary),
            const SizedBox(width: 8),
            Expanded(
              child: SemanticHeading(
                level: 2,
                child: Text(
                  '检查点回退 · ${activeTicket.id}',
                  style: theme.typography.body.md.copyWith(
                    fontWeight: FontWeight.w600,
                    color: tokens.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            FocusableInteractiveControl(
              semanticLabel: '关闭检查点回退窗口',
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              onTap: () => Navigator.of(context).pop(),
              builder: (context, hovered, focused) => Container(
                width: AppVisualTokens.minTargetSize,
                height: AppVisualTokens.minTargetSize,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hovered ? tokens.hover : null,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                ),
                child: Icon(
                  LucideIcons.x,
                  size: 15,
                  color: tokens.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '选择历史检查点以恢复文件，或创建包含对话与代码的并行分支工单',
          style: theme.typography.body.xs.copyWith(
            color: tokens.textSecondary,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required AppThemeData theme,
    required AppVisualTokens tokens,
    required TicketDetailState detail,
    required TicketSummary activeTicket,
    required TicketCheckpointView? selected,
    required TicketCheckpointDiff? selectedDiff,
  }) {
    if (detail.loadingCheckpoints) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Center(
          child: LiveStatusRegion(
            label: '正在加载检查点…',
            kind: LiveStatusKind.status,
            child: Text(
              '正在加载检查点…',
              style: theme.typography.body.sm.copyWith(
                color: tokens.textSecondary,
              ),
            ),
          ),
        ),
      );
    }
    if (detail.checkpointsError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: LiveStatusRegion(
          label: detail.checkpointsError!,
          kind: LiveStatusKind.alert,
          child: Text(
            detail.checkpointsError!,
            key: const Key('shell.rewindDialog.error'),
            style: theme.typography.body.sm.copyWith(color: tokens.dangerText),
          ),
        ),
      );
    }
    if (!detail.checkpointsIsGitWorkspace) {
      return Container(
        key: const Key('shell.rewindDialog.nonGitNotice'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: tokens.hover,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          border: Border.all(color: tokens.hairline),
        ),
        child: Text(
          '当前工作区不是 Git 仓库。自动检查点与回退功能仅支持 Git 工作区。',
          style: theme.typography.body.sm.copyWith(color: tokens.textSecondary),
        ),
      );
    }
    if (detail.checkpoints.isEmpty) {
      return Container(
        key: const Key('shell.rewindDialog.empty'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: tokens.hover,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          border: Border.all(color: tokens.hairline),
        ),
        child: Text(
          '暂无可用检查点。执行写入型 Agent 轮次时会自动捕获。',
          style: theme.typography.body.sm.copyWith(color: tokens.textSecondary),
        ),
      );
    }

    final bodyHeight = math.max(
      220.0,
      responsiveDialogMaxHeight(
        context,
        maxHeight: 390,
        viewportFraction: 0.52,
        verticalMargin: 120,
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 560;
        final leftPane = _buildCheckpointListPane(
          theme: theme,
          tokens: tokens,
          detail: detail,
          activeTicket: activeTicket,
          selected: selected,
        );
        final rightPane = _buildDiffPreviewPane(
          context,
          theme: theme,
          tokens: tokens,
          detail: detail,
          activeTicket: activeTicket,
          selected: selected,
          diff: selectedDiff,
          maxFileListHeight: isWide ? 112 : 56,
        );

        if (isWide) {
          return Container(
            height: bodyHeight,
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: tokens.hairline)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  flex: 35,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10, right: 10),
                    child: leftPane,
                  ),
                ),
                Container(width: 1, color: tokens.hairline),
                Expanded(
                  flex: 65,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10, left: 12),
                    child: rightPane,
                  ),
                ),
              ],
            ),
          );
        }

        final stackedHeight = math.max(bodyHeight, 260.0);
        return SizedBox(
          height: stackedHeight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: stackedHeight * 0.32, child: leftPane),
              const SizedBox(height: 8),
              Container(height: 1, color: tokens.hairline),
              const SizedBox(height: 8),
              Expanded(child: rightPane),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCheckpointListPane({
    required AppThemeData theme,
    required AppVisualTokens tokens,
    required TicketDetailState detail,
    required TicketSummary activeTicket,
    required TicketCheckpointView? selected,
  }) {
    final checkpoints = detail.checkpoints;
    return ListView.separated(
      key: const Key('shell.rewindDialog.list'),
      itemCount: checkpoints.length,
      separatorBuilder: (_, _) => const SizedBox(height: 4),
      itemBuilder: (itemCtx, idx) {
        final cp = checkpoints[idx];
        final isSelected = selected?.id == cp.id;
        final title = _checkpointTitle(cp, idx, checkpoints.length);
        final subtitle = _checkpointSubtitle(cp);
        final timeLabel = _formatShortTime(cp.createdAt);

        return FocusableInteractiveControl(
          key: Key('shell.rewindDialog.item.${cp.id}'),
          selected: isSelected,
          semanticLabel: '$title，$subtitle，$timeLabel',
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          onTap: () => _selectCheckpoint(activeTicket.id, cp.id),
          builder: (context, hovered, focused) {
            final bg = isSelected
                ? tokens.active
                : hovered
                ? tokens.hover
                : null;
            final border = isSelected
                ? tokens.borderSubtle
                : hovered
                ? tokens.hairline
                : tokens.canvas;
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                border: Border.all(color: border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.sm.copyWith(
                            fontWeight: isSelected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: tokens.textPrimary,
                            height: 1.3,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        timeLabel,
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textTertiary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildDiffPreviewPane(
    BuildContext context, {
    required AppThemeData theme,
    required AppVisualTokens tokens,
    required TicketDetailState detail,
    required TicketSummary activeTicket,
    required TicketCheckpointView? selected,
    required TicketCheckpointDiff? diff,
    required double maxFileListHeight,
  }) {
    if (selected == null) {
      return Center(
        child: Text(
          '请选择左侧检查点查看差异。',
          style: theme.typography.body.sm.copyWith(color: tokens.textSecondary),
        ),
      );
    }

    final isLoading =
        detail.loadingCheckpointDiffIds.contains(selected.id) && diff == null;
    if (isLoading) {
      return Center(
        key: const Key('shell.rewindDialog.diffLoading'),
        child: LiveStatusRegion(
          label: '正在计算工作区差异…',
          kind: LiveStatusKind.status,
          child: Text(
            '正在计算工作区差异…',
            style: theme.typography.body.sm.copyWith(
              color: tokens.textSecondary,
            ),
          ),
        ),
      );
    }

    final diffError = detail.checkpointDiffErrors[selected.id];
    if (diffError != null && diff == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FormErrorBanner.inline(
              message: diffError,
              messageKey: const Key('shell.rewindDialog.diffError'),
              textAlign: TextAlign.center,
              style: theme.typography.body.sm.copyWith(
                color: tokens.dangerText,
              ),
            ),
            const SizedBox(height: 8),
            SaButton.custom(
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: () {
                setState(() => _pendingFrameDiffId = null);
                context.read<TicketDetailBloc>().add(
                  TicketCheckpointDiffRequested(
                    ticketId: activeTicket.id,
                    checkpointId: selected.id,
                    forceRefresh: true,
                  ),
                );
              },
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }

    if (diff == null) {
      return Center(
        child: LiveStatusRegion(
          label: '正在准备差异预览…',
          kind: LiveStatusKind.status,
          child: Text(
            '正在准备差异预览…',
            style: theme.typography.body.sm.copyWith(
              color: tokens.textSecondary,
            ),
          ),
        ),
      );
    }

    if (diff.files.isEmpty) {
      return Center(
        key: const Key('shell.rewindDialog.diffEmpty'),
        child: LiveStatusRegion(
          label: '当前工作区与该检查点一致，无文件差异。',
          kind: LiveStatusKind.status,
          child: Text(
            '当前工作区与该检查点一致，无文件差异。',
            style: theme.typography.body.sm.copyWith(
              color: tokens.textSecondary,
            ),
          ),
        ),
      );
    }

    final activeFile = _resolveSelectedFile(diff) ?? diff.files.first;
    final hunks = activeFile.binary
        ? const <DiffHunk>[]
        : parseUnifiedDiff(activeFile.diff);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '变更文件 (${diff.files.length}) · 检查点 → 当前工作区',
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textSecondary,
                letterSpacing: 0.2,
              ),
            ),
            if (diff.truncated)
              Container(
                key: const Key('shell.rewindDialog.diffTruncated'),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: tokens.statusWarningSurface,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                  border: Border.all(color: tokens.statusWarningBorder),
                ),
                child: Text(
                  '差异已截断 (256 KB 上限)',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.statusWarning,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxFileListHeight),
          child: ListView.separated(
            key: const Key('shell.rewindDialog.diffFileList'),
            shrinkWrap: true,
            itemCount: diff.files.length,
            separatorBuilder: (_, _) => const SizedBox(height: 2),
            itemBuilder: (context, idx) {
              final file = diff.files[idx];
              final isFileSelected = file.path == activeFile.path;
              final statusColor = switch (file.status) {
                'added' => tokens.diffAddedMarker,
                'deleted' => tokens.diffRemovedMarker,
                _ => tokens.textSecondary,
              };
              final statText = file.binary
                  ? '二进制文件'
                  : '(+${file.additions} -${file.deletions})';

              return FocusableInteractiveControl(
                key: Key('shell.rewindDialog.diffFile.${file.path}'),
                selected: isFileSelected,
                semanticLabel: '${file.statusCode} ${file.path} $statText',
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                onTap: () => setState(() => _selectedFilePath = file.path),
                builder: (context, hovered, focused) => Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: isFileSelected
                        ? tokens.active
                        : hovered
                        ? tokens.hover
                        : null,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    border: Border.all(
                      color: isFileSelected
                          ? tokens.borderSubtle
                          : tokens.canvas,
                    ),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 16,
                        child: Text(
                          file.statusCode,
                          style: buildMonoTextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: statusColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          file.path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: buildMonoTextStyle(
                            fontSize: 12,
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        statText,
                        style: buildMonoTextStyle(
                          fontSize: 12,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: Container(
            key: const Key('shell.rewindDialog.diffViewer'),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: tokens.codeBg,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.codeHeader,
                    border: Border(bottom: BorderSide(color: tokens.hairline)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          activeFile.path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: buildMonoTextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        flex: 0,
                        child: Text(
                          activeFile.binary
                              ? '二进制文件'
                              : '${activeFile.statusCode} +${activeFile.additions} -${activeFile.deletions}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: buildMonoTextStyle(
                            fontSize: 12,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: _buildUnifiedDiffContent(
                    theme: theme,
                    tokens: tokens,
                    file: activeFile,
                    hunks: hunks,
                  ),
                ),
                if (activeFile.truncated)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.statusWarningSurface,
                      border: Border(
                        top: BorderSide(color: tokens.statusWarningBorder),
                      ),
                    ),
                    child: Text(
                      '预览内容已截断（超过 256 KB 上限），恢复时将完整还原检查点文件。',
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.statusWarning,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildUnifiedDiffContent({
    required AppThemeData theme,
    required AppVisualTokens tokens,
    required CheckpointDiffFile file,
    required List<DiffHunk> hunks,
  }) {
    if (file.binary) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            '二进制文件（已省略内容预览）。恢复后将直接还原为该检查点中的版本。',
            key: const Key('shell.rewindDialog.binaryNotice'),
            textAlign: TextAlign.center,
            style: theme.typography.body.xs.copyWith(
              color: tokens.textSecondary,
            ),
          ),
        ),
      );
    }

    if (hunks.isEmpty) {
      if (file.diff.trim().isEmpty) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              file.truncated ? '该文件差异因超出大小上限被省略。' : '无文本差异内容。',
              style: theme.typography.body.xs.copyWith(
                color: tokens.textSecondary,
              ),
            ),
          ),
        );
      }
      return SingleChildScrollView(
        padding: const EdgeInsets.all(10),
        child: Text(
          file.diff,
          style: buildMonoTextStyle(
            fontSize: 12,
            color: tokens.textPrimary,
            height: 1.45,
          ),
        ),
      );
    }

    final rowItems = <_DiffRowItem>[];
    for (final hunk in hunks) {
      if (hunk.header.isNotEmpty) {
        rowItems.add(_DiffRowItem.hunkHeader(hunk.header));
      }
      for (final line in hunk.lines) {
        rowItems.add(_DiffRowItem.line(line));
      }
    }

    if (rowItems.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            file.truncated ? '该文件差异因超出大小上限被省略。' : '无文本差异内容。',
            style: theme.typography.body.xs.copyWith(
              color: tokens.textSecondary,
            ),
          ),
        ),
      );
    }

    final lineNumStyle = buildMonoTextStyle(
      fontSize: 12,
      color: tokens.textTertiary,
    );
    final hunkHeaderStyle = buildMonoTextStyle(
      fontSize: 12,
      color: tokens.textSecondary,
    );

    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: rowItems.length,
      itemBuilder: (context, index) {
        final item = rowItems[index];
        if (item.header != null) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            color: tokens.codeHeader,
            child: Text(
              item.header!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: hunkHeaderStyle,
            ),
          );
        }
        final line = item.line!;
        final bg = switch (line.kind) {
          DiffLineKind.added => tokens.diffAddedSurface,
          DiffLineKind.removed => tokens.diffRemovedSurface,
          DiffLineKind.context => null,
        };
        final markerColor = switch (line.kind) {
          DiffLineKind.added => tokens.diffAddedMarker,
          DiffLineKind.removed => tokens.diffRemovedMarker,
          DiffLineKind.context => tokens.textTertiary,
        };
        final textColor = switch (line.kind) {
          DiffLineKind.added => tokens.diffAddedMarker,
          DiffLineKind.removed => tokens.diffRemovedMarker,
          DiffLineKind.context => tokens.textPrimary,
        };
        return Container(
          color: bg,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 32,
                child: Text(
                  line.oldLine?.toString() ?? '',
                  textAlign: TextAlign.right,
                  style: lineNumStyle,
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 32,
                child: Text(
                  line.newLine?.toString() ?? '',
                  textAlign: TextAlign.right,
                  style: lineNumStyle,
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 12,
                child: Text(
                  line.marker,
                  style: buildMonoTextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: markerColor,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  line.content,
                  style: buildMonoTextStyle(
                    fontSize: 12,
                    color: textColor,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFooter(
    BuildContext context, {
    required AppThemeData theme,
    required AppVisualTokens tokens,
    required TicketDetailState detail,
    required TicketCheckpointView? selected,
    required bool isWorking,
  }) {
    final notice = Text(
      '恢复文件仅修改当前工作区；创建分支工单将保留原工单并复制此节点前的对话与代码。',
      key: const Key('shell.rewindDialog.codeOnlyNotice'),
      style: theme.typography.body.xs.copyWith(color: tokens.textSecondary),
    );
    final actions = Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 8,
      children: [
        SaButton.custom(
          key: const Key('shell.rewindDialog.close'),
          variant: SaButtonVariant.outline,
          size: SaButtonSize.sm,
          mainAxisSize: MainAxisSize.min,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        if (selected != null && detail.checkpointsIsGitWorkspace) ...[
          SaButton.custom(
            key: Key('shell.rewindDialog.restore.${selected.id}'),
            variant: SaButtonVariant.outline,
            size: SaButtonSize.sm,
            mainAxisSize: MainAxisSize.min,
            onPressed: isWorking || detail.rewinding || detail.branching
                ? null
                : () => _confirmAndRewind(
                    context,
                    checkpoint: selected,
                    hasUncommittedChanges:
                        detail.checkpointsHasUncommittedChanges,
                  ),
            child: const Text('恢复工作区文件'),
          ),
          SaButton.custom(
            key: Key('shell.rewindDialog.branch.${selected.id}'),
            variant: SaButtonVariant.primary,
            size: SaButtonSize.sm,
            mainAxisSize: MainAxisSize.min,
            leading: const Icon(LucideIcons.gitBranch, size: 13),
            onPressed: isWorking || detail.rewinding || detail.branching
                ? null
                : () => _branchFromCheckpoint(context, checkpoint: selected),
            child: Text(detail.branching ? '创建中…' : '创建分支工单'),
          ),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 480) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [notice, const SizedBox(height: 10), actions],
          );
        }
        return Row(
          children: [
            Expanded(child: notice),
            const SizedBox(width: 12),
            actions,
          ],
        );
      },
    );
  }
}

class _DiffRowItem {
  final String? header;
  final DiffLine? line;

  const _DiffRowItem.hunkHeader(String this.header) : line = null;
  const _DiffRowItem.line(DiffLine this.line) : header = null;
}
