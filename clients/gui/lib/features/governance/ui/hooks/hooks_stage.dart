import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/stage_scaffold.dart';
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
      title: '删除$hookTabLabel「${hook.name}」？',
      description: '删除后将移除该规则，不再在后续计划验收或取消时触发。',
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
          constraints: responsiveDialogConstraints(
            dialogCtx,
            minWidth: 380,
            maxWidth: 680,
            maxHeight: 540,
          ),
          builder: (innerCtx, _) => SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '$hookTabLabel日志 · ${run.hookName}',
                  style: innerCtx.theme.typography.body.md.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: responsiveDialogMaxHeight(
                      innerCtx,
                      maxHeight: 360,
                      reservedHeight: 140,
                    ),
                  ),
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
    final hooksSupported = widget.gov.hooksSupported;
    final filtered = widget.gov.hooks.where((h) {
      if (_scopeFilter == 'all') return true;
      return h.scope == _scopeFilter;
    }).toList();
    final runs = widget.gov.hookRuns;

    return StageScrollBody(
      scrollKey: const Key('shell.hooksStage'),
      controller: widget.scrollController,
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
                    '配置工作区默认生命周期规则（全局或项目默认），在计划验收通过或取消后自动执行清理脚本。',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
            if (isAdmin && hooksSupported)
              FButton(
                key: const Key('shell.hooks.createButton'),
                variant: FButtonVariant.primary,
                size: FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                prefix: const Icon(FLucideIcons.plus, size: 14),
                onPress: () => _openEditor(),
                child: const Text('新建$hookTabLabel'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (!hooksSupported) ...[
          StageWarningBanner(
            key: const Key('shell.hooks.unsupportedBanner'),
            message:
                '当前连接的 Hub 版本不支持$lifecycleHooksLabel接口（返回 404/501）。请升级并重启 Hub（例如运行 superagent daemon restart）后重新检测。',
            retryKey: const Key('shell.hooks.unsupportedBanner.retry'),
            onRetry: () => context.read<GovernanceBloc>().add(
              const GovernanceHooksReloadRequested(),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (!isAdmin) ...[
          const StageReadOnlyBanner(
            message: '当前为只读视图（仅管理员可新建、修改或删除$hookTabLabel）',
          ),
          const SizedBox(height: 12),
        ],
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
          emptyBuilder: (_) => !hooksSupported
              ? StageEmptyCard(
                  cardKey: const Key('shell.hooks.unsupportedEmpty'),
                  icon: FLucideIcons.triangleAlert,
                  title: '当前 Hub 暂不支持$lifecycleHooksLabel',
                  description:
                      '请升级并重启 Hub（superagent daemon restart）后，即可在此配置全局或项目级$lifecycleHooksLabel。',
                )
              : StageEmptyCard.roleAware(
                  cardKey: const Key('shell.hooks.empty'),
                  icon: FLucideIcons.webhook,
                  title: '暂未配置$hookTabLabel',
                  isAdmin: isAdmin,
                  adminDescription:
                      '点击右上角「新建$hookTabLabel」为项目或全局添加清理脚本，验收通过或取消后将自动执行并回报结果。',
                  readOnlyDescription: '暂未配置生命周期$hookTabLabel，请联系管理员添加。',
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
                                      child: Text(hookEventLabel(ev)),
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
            '暂无$hookTabLabel执行记录。',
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
                            '${run.hookName} · ${hookEventLabel(run.event)}${run.planSlug != null ? ' · @plan:${run.planSlug}' : ''}',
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
