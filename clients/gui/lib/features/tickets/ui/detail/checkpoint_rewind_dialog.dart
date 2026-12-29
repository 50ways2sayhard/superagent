import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../state/ticket_detail_bloc.dart';

/// Opens a Forui modal listing automatic private Git ref checkpoints for [ticket]
/// and allowing the user to restore any checkpoint (with an automatic pre-rewind
/// safety checkpoint).
Future<void> showCheckpointRewindDialog(
  BuildContext context, {
  required TicketSummary ticket,
}) async {
  final bloc = context.read<TicketDetailBloc>();
  bloc.add(TicketCheckpointsRequested(ticketId: ticket.id));
  await showFDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext, _, animation) =>
        BlocProvider<TicketDetailBloc>.value(
          value: bloc,
          child: FDialog(
            animation: animation,
            constraints: const BoxConstraints(minWidth: 380, maxWidth: 520),
            builder: (_, _) => _CheckpointRewindDialogBody(ticket: ticket),
          ),
        ),
  );
}

class _CheckpointRewindDialogBody extends StatelessWidget {
  final TicketSummary ticket;

  const _CheckpointRewindDialogBody({required this.ticket});

  String _formatTimestamp(int epochMs) {
    if (epochMs <= 0) return '-';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  Future<void> _confirmAndRewind(
    BuildContext context, {
    required TicketCheckpointView checkpoint,
    required bool hasUncommittedChanges,
  }) async {
    final bloc = context.read<TicketDetailBloc>();
    final nav = Navigator.of(context);
    final ts = _formatTimestamp(checkpoint.createdAt);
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
      TicketRewindRequested(ticketId: ticket.id, checkpointId: checkpoint.id),
    );
    if (nav.mounted) nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return BlocBuilder<TicketDetailBloc, TicketDetailState>(
      builder: (context, detail) {
        final activeTicket = detail.ticket ?? ticket;
        final isWorking = activeTicket.phase.isWorking;
        return KeyedSubtree(
          key: const Key('shell.rewindDialog'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    FLucideIcons.history,
                    size: 16,
                    color: theme.colors.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '检查点回退 · ${activeTicket.id}',
                      style: theme.typography.body.md.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '每个写入轮次前都会自动保存在私有 Git 引用中；恢复前会自动备份当前工作区。',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                  height: 1.4,
                ),
              ),
              if (isWorking) ...[
                const SizedBox(height: 10),
                Container(
                  key: const Key('shell.rewindDialog.workingWarning'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colors.destructive.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: theme.colors.destructive.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Text(
                    '当前工单有任务正在运行，请先点击「停止」后再执行工作区回退。',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.destructive,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              if (detail.loadingCheckpoints)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: Text(
                      '正在加载检查点…',
                      style: theme.typography.body.sm.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                  ),
                )
              else if (detail.checkpointsError != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    detail.checkpointsError!,
                    key: const Key('shell.rewindDialog.error'),
                    style: theme.typography.body.sm.copyWith(
                      color: theme.colors.destructive,
                    ),
                  ),
                )
              else if (!detail.checkpointsIsGitWorkspace)
                Container(
                  key: const Key('shell.rewindDialog.nonGitNotice'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: tokens.hover,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: tokens.hairline),
                  ),
                  child: Text(
                    '当前工作区不是 Git 仓库。自动检查点与回退功能仅支持 Git 工作区。',
                    style: theme.typography.body.sm.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                )
              else if (detail.checkpoints.isEmpty)
                Container(
                  key: const Key('shell.rewindDialog.empty'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: tokens.hover,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: tokens.hairline),
                  ),
                  child: Text(
                    '暂无可用检查点。执行写入型 Agent 轮次时会自动捕获。',
                    style: theme.typography.body.sm.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView.separated(
                    key: const Key('shell.rewindDialog.list'),
                    shrinkWrap: true,
                    itemCount: detail.checkpoints.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (itemCtx, idx) {
                      final cp = detail.checkpoints[idx];
                      final kindText = cp.isPreRewind ? '回退前备份' : '轮次前';
                      final changedText = cp.filesChanged == true
                          ? '有文件变更'
                          : cp.filesChanged == false
                          ? '无文件变更'
                          : null;
                      return Container(
                        key: Key('shell.rewindDialog.item.${cp.id}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.hover,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: tokens.hairline),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _formatTimestamp(cp.createdAt),
                                    style: theme.typography.body.sm.copyWith(
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    [kindText, ?changedText, cp.id].join(' · '),
                                    style: theme.typography.body.xs.copyWith(
                                      color: theme.colors.mutedForeground,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            FButton(
                              key: Key('shell.rewindDialog.restore.${cp.id}'),
                              variant: FButtonVariant.outline,
                              size: FButtonSizeVariant.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPress: isWorking || detail.rewinding
                                  ? null
                                  : () => _confirmAndRewind(
                                      context,
                                      checkpoint: cp,
                                      hasUncommittedChanges: detail
                                          .checkpointsHasUncommittedChanges,
                                    ),
                              child: const Text('恢复'),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  FButton(
                    key: const Key('shell.rewindDialog.close'),
                    variant: FButtonVariant.outline,
                    size: FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
