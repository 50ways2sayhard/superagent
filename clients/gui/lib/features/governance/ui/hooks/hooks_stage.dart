import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import 'hook_editor_dialog.dart';

/// Settings → Hooks management stage: configure global & project lifecycle Hooks
/// and inspect recent execution runs with log viewing and manual retry.
class HooksStage extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;
  final ScrollController scrollController;

  const HooksStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.scrollController,
  });

  @override
  State<HooksStage> createState() => _HooksStageState();
}

class _HooksStageState extends State<HooksStage> {
  String _scopeFilter = 'all'; // all | global | project

  @override
  void didUpdateWidget(covariant HooksStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.gov.saveErrorNonce != oldWidget.gov.saveErrorNonce &&
        widget.gov.saveError != null) {
      final action = widget.gov.lastSaveAction;
      if (action == 'hook.save' || action == 'hook.delete') {
        final message = widget.gov.saveError!;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ActionToastScope.maybeOf(context)?.showError(message);
          }
        });
      }
    }
  }

  Future<void> _openEditor([HookConfigView? existing]) {
    return showHookEditorDialog(
      context,
      existing: existing,
      projects: widget.gov.projects,
    );
  }

  Future<void> _confirmDelete(HookConfigView hook) async {
    final bloc = context.read<GovernanceBloc>();
    final ok = await showConfirmActionDialog(
      context,
      title: '删除 Hook「${hook.name}」？',
      description: '删除后将从 hooks.yaml 移除，不再在后续计划验收/取消时触发。',
      confirmLabel: '确认删除',
      destructive: true,
    );
    if (!ok || !mounted) return;
    bloc.add(GovernanceHookDeleted(hook.id));
  }

  Future<void> _showLog(HookRunView run) async {
    final bloc = context.read<GovernanceBloc>();
    final toast = ActionToastScope.maybeOf(context);
    try {
      final log = await bloc.readHookRunLog(run.id);
      if (!mounted) return;
      await showFDialog<void>(
        context: context,
        builder: (dialogCtx, style, animation) => FDialog(
          animation: animation,
          constraints: const BoxConstraints(maxWidth: 680, minWidth: 380),
          builder: (innerCtx, _) => Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Hook 日志 · ${run.hookName}',
                  style: innerCtx.theme.typography.body.md.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 360,
                  child: SingleChildScrollView(
                    child: SelectableText(
                      (log?.content.isNotEmpty ?? false)
                          ? log!.content
                          : '（无日志输出）',
                      style: innerCtx.theme.typography.body.xs.copyWith(
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FButton(
                      variant: FButtonVariant.outline,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => Navigator.of(dialogCtx).pop(),
                      child: const Text('关闭'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    } catch (e) {
      toast?.showError(formatHubError(e, fallbackPrefix: '读取日志失败'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isAdmin = widget.conn.user?.admin == true;
    final filtered = widget.gov.hooks.where((h) {
      if (_scopeFilter == 'all') return true;
      return h.scope == _scopeFilter;
    }).toList();
    final runs = widget.gov.hookRuns;

    return ListView(
      key: const Key('shell.hooksStage'),
      controller: widget.scrollController,
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$lifecycleHooksLabel（${widget.gov.hooks.length}）',
                    style: theme.typography.body.lg.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '配置工作区默认生命周期规则（全局或项目默认），在计划验收通过（plan.completed）或取消（plan.cancelled）后确定性执行清理脚本；配置保存在 hooks.yaml。',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
            if (isAdmin)
              FButton(
                key: const Key('shell.hooks.createButton'),
                variant: FButtonVariant.primary,
                size: FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                prefix: const Icon(FLucideIcons.plus, size: 14),
                onPress: () => _openEditor(),
                child: const Text('新建 Hook'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            for (final tab in const [
              ('all', '全部'),
              ('project', '项目级'),
              ('global', '全局'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: FButton(
                  variant: _scopeFilter == tab.$1
                      ? FButtonVariant.secondary
                      : FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => setState(() => _scopeFilter = tab.$1),
                  child: Text(tab.$2),
                ),
              ),
            const Spacer(),
            FButton(
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              prefix: const Icon(FLucideIcons.refreshCw, size: 13),
              onPress: () => context.read<GovernanceBloc>().add(
                const GovernanceHookRunsRequested(),
              ),
              child: const Text('刷新运行记录'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (widget.gov.saveError != null &&
            (widget.gov.lastSaveAction == 'hook.save' ||
                widget.gov.lastSaveAction == 'hook.delete')) ...[
          InlineErrorBanner(
            key: const Key('shell.hooks.saveErrorBanner'),
            message: widget.gov.saveError!,
            dismissKey: const Key('shell.hooks.saveErrorBanner.dismiss'),
            onDismiss: () => context.read<GovernanceBloc>().add(
              const GovernanceSaveErrorCleared(),
            ),
          ),
          const SizedBox(height: 12),
        ],
        AsyncListSection(
          isLoading: widget.gov.isLoading && widget.gov.hooks.isEmpty,
          isEmpty: filtered.isEmpty,
          skeletonKey: const Key('shell.hooks.loading'),
          emptyBuilder: (_) => Container(
            key: const Key('shell.hooks.empty'),
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.panel,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Column(
              children: [
                Icon(
                  FLucideIcons.webhook,
                  size: 28,
                  color: theme.colors.mutedForeground,
                ),
                const SizedBox(height: 8),
                Text('暂未配置 Hook', style: theme.typography.body.sm),
                const SizedBox(height: 4),
                Text(
                  '为项目添加清理脚本后，每次点击「验收通过」将自动执行并在计划对话中回报结果。',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ],
            ),
          ),
          contentBuilder: (_) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final hook in filtered)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Container(
                    key: Key('shell.hooks.card.${hook.id}'),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: tokens.panel,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    hook.name,
                                    style: theme.typography.body.sm.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  FBadge(
                                    variant: FBadgeVariant.secondary,
                                    child: Text(
                                      hook.scope == 'global'
                                          ? '全局'
                                          : '@${hook.project ?? hook.projectId ?? '?'}',
                                    ),
                                  ),
                                  if (!hook.enabled)
                                    FBadge(
                                      variant: FBadgeVariant.outline,
                                      child: const Text('已停用'),
                                    ),
                                  for (final ev in hook.on)
                                    FBadge(
                                      variant: FBadgeVariant.outline,
                                      child: Text(ev),
                                    ),
                                ],
                              ),
                            ),
                            if (isAdmin) ...[
                              FButton(
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPress: () =>
                                    context.read<GovernanceBloc>().add(
                                      GovernanceHookSaved(
                                        hook: hook.copyWith(
                                          enabled: !hook.enabled,
                                        ),
                                      ),
                                    ),
                                child: Text(hook.enabled ? '停用' : '启用'),
                              ),
                              FButton(
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPress: () => _openEditor(hook),
                                child: const Text('编辑'),
                              ),
                              FButton(
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPress: () => _confirmDelete(hook),
                                child: Text(
                                  '删除',
                                  style: TextStyle(
                                    color: theme.colors.destructive,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.sidebar,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            hook.action.command,
                            style: theme.typography.body.xs.copyWith(
                              fontFamily: 'monospace',
                              color: theme.colors.mutedForeground,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text(
          '最近执行记录（${runs.length}）',
          style: theme.typography.body.md.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        if (runs.isEmpty)
          Text(
            '暂无 Hook 执行记录。',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          )
        else
          for (final run in runs)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                key: Key('shell.hooks.run.${run.id}'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: tokens.panel,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  children: [
                    FBadge(
                      variant:
                          run.status == 'failed' || run.status == 'timed_out'
                          ? FBadgeVariant.destructive
                          : run.status == 'succeeded'
                          ? FBadgeVariant.secondary
                          : FBadgeVariant.outline,
                      child: Text(run.statusLabel),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${run.hookName} · ${run.event}${run.planSlug != null ? ' · @plan:${run.planSlug}' : ''}',
                            style: theme.typography.body.xs.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (run.durationMs != null || run.error != null)
                            Text(
                              [
                                if (run.durationMs != null)
                                  '${(run.durationMs! / 1000).toStringAsFixed(1)}s',
                                if (run.error != null) run.error!,
                              ].join(' · '),
                              style: theme.typography.body.xs.copyWith(
                                color: theme.colors.mutedForeground,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (run.logPath != null)
                      FButton(
                        variant: FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => _showLog(run),
                        child: const Text('日志'),
                      ),
                    if (run.canRetry && isAdmin)
                      FButton(
                        variant: FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => context.read<GovernanceBloc>().add(
                          GovernanceHookRunRetried(run.id),
                        ),
                        child: const Text('重试'),
                      ),
                  ],
                ),
              ),
            ),
      ],
    );
  }
}
