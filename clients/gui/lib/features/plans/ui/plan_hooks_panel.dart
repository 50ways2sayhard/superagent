import 'dart:async';

import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/collapsible_command_preview.dart';
import '../../../../core/widgets/error_callout.dart';
import '../../../../core/widgets/guarded_authoring_dialog.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../../shell/ui/ui_action_coordinator.dart';
import '../state/plans_bloc.dart';
import '../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/widgets/app_dialog.dart';

/// Plan-scoped panel for a Plan's effective Hooks, registered external
/// target workspaces (for orchestrator projects), and Hook execution history.
class PlanHooksPanel extends StatelessWidget {
  final PlanDetailView plan;
  final bool embedded;
  final bool hooksSupported;
  final VoidCallback? onRetryHooksCheck;
  final VoidCallback? onOpenHooksSettings;

  const PlanHooksPanel({
    super.key,
    required this.plan,
    this.embedded = false,
    this.hooksSupported = true,
    this.onRetryHooksCheck,
    this.onOpenHooksSettings,
  });

  Future<void> _addCustomHook(BuildContext context) async {
    final idCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final cmdCtrl = TextEditingController();
    final cwdCtrl = TextEditingController(text: 'project');
    String? validationError;
    Future<dynamic>? routeCompleted;
    final bloc = context.read<PlansBloc>();
    final confirmed = await showGuardedAuthoringDialog<bool>(
      context,
      minWidth: 340,
      maxWidth: 480,
      padding: const EdgeInsets.all(20),
      title: '新增计划专属 Hook',
      cancelResult: false,
      isDirty: () =>
          idCtrl.text.isNotEmpty ||
          nameCtrl.text.isNotEmpty ||
          cmdCtrl.text.isNotEmpty ||
          cwdCtrl.text != 'project',
      guardListenable: Listenable.merge([idCtrl, nameCtrl, cmdCtrl, cwdCtrl]),
      onRouteCreated: (dialogCtx) {
        routeCompleted ??= ModalRoute.of(dialogCtx)?.completed;
      },
      builder: (dialogCtx, guard) => StatefulBuilder(
        builder: (ctx, setState) {
          void clearError() {
            if (validationError != null) {
              setState(() => validationError = null);
            }
          }

          return SingleChildScrollView(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FTextField(
                  key: const Key('plans.hooks.addId'),
                  label: const Text('触发器标识'),
                  control: FTextFieldControl.managed(
                    controller: idCtrl,
                    onChange: (_) => clearError(),
                  ),
                  hint: 'hook-id（例如 clean-tmp）',
                ),
                const SizedBox(height: 8),
                FTextField(
                  key: const Key('plans.hooks.addName'),
                  label: const Text('名称'),
                  control: FTextFieldControl.managed(controller: nameCtrl),
                  hint: '名称（例如 清理联调临时目录）',
                ),
                const SizedBox(height: 8),
                FTextField.multiline(
                  key: const Key('plans.hooks.addCommand'),
                  label: const Text('Shell 命令'),
                  control: FTextFieldControl.managed(
                    controller: cmdCtrl,
                    onChange: (_) => clearError(),
                  ),
                  minLines: 2,
                  maxLines: 3,
                  hint: '要执行的 Shell 命令',
                ),
                const SizedBox(height: 8),
                FTextField(
                  key: const Key('plans.hooks.addCwd'),
                  label: const Text('工作目录'),
                  control: FTextFieldControl.managed(controller: cwdCtrl),
                  hint: '工作目录（默认 project）',
                ),
                if (validationError != null) ...[
                  const SizedBox(height: 10),
                  ErrorCallout(
                    key: const Key('plans.hooks.addError'),
                    message: validationError!,
                  ),
                ],
                const SizedBox(height: 14),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FButton(
                      variant: FButtonVariant.outline,
                      mainAxisSize: MainAxisSize.min,
                      onPress: guard.requestClose,
                      child: const Text('取消'),
                    ),
                    FButton(
                      key: const Key('plans.hooks.addConfirm'),
                      variant: FButtonVariant.primary,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () {
                        final id = idCtrl.text.trim();
                        final cmd = cmdCtrl.text.trim();
                        if (id.isEmpty && cmd.isEmpty) {
                          setState(
                            () => validationError = '请填写触发器标识和 Shell 命令',
                          );
                          return;
                        }
                        if (id.isEmpty) {
                          setState(() => validationError = '请填写触发器标识');
                          return;
                        }
                        if (cmd.isEmpty) {
                          setState(() => validationError = '请填写 Shell 命令');
                          return;
                        }
                        clearError();
                        Navigator.of(dialogCtx).pop(true);
                      },
                      child: const Text('添加'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
    if (confirmed == true &&
        idCtrl.text.trim().isNotEmpty &&
        cmdCtrl.text.trim().isNotEmpty) {
      bloc.add(
        PlanHookSaved(
          planRef: plan.id,
          hookId: idCtrl.text.trim(),
          kind: 'custom',
          name: nameCtrl.text.trim().isEmpty
              ? idCtrl.text.trim()
              : nameCtrl.text.trim(),
          command: cmdCtrl.text.trim(),
          cwd: cwdCtrl.text.trim().isEmpty ? 'project' : cwdCtrl.text.trim(),
          enabled: true,
          on: const ['plan.completed'],
        ),
      );
    }
    void disposeControllers() {
      idCtrl.dispose();
      nameCtrl.dispose();
      cmdCtrl.dispose();
      cwdCtrl.dispose();
    }

    if (routeCompleted != null) {
      unawaited(routeCompleted!.whenComplete(disposeControllers));
    } else {
      disposeControllers();
    }
  }

  Future<void> _addTarget(BuildContext context) async {
    final keyCtrl = TextEditingController();
    final pathCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    String kind = 'workspace';
    String? validationError;
    Future<dynamic>? routeCompleted;
    final bloc = context.read<PlansBloc>();
    final confirmed = await showGuardedAuthoringDialog<bool>(
      context,
      minWidth: 320,
      maxWidth: 460,
      padding: const EdgeInsets.all(20),
      title: '登记目标工作区 / 临时目录',
      cancelResult: false,
      isDirty: () =>
          keyCtrl.text.isNotEmpty ||
          pathCtrl.text.isNotEmpty ||
          noteCtrl.text.isNotEmpty ||
          kind != 'workspace',
      guardListenable: Listenable.merge([keyCtrl, pathCtrl, noteCtrl]),
      onRouteCreated: (dialogCtx) {
        routeCompleted ??= ModalRoute.of(dialogCtx)?.completed;
      },
      builder: (dialogCtx, guard) => StatefulBuilder(
        builder: (ctx, setState) {
          void clearError() {
            if (validationError != null) {
              setState(() => validationError = null);
            }
          }

          return SingleChildScrollView(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FTextField(
                  key: const Key('plans.targets.addKey'),
                  label: const Text('标识'),
                  control: FTextFieldControl.managed(
                    controller: keyCtrl,
                    onChange: (_) => clearError(),
                  ),
                  hint: '标识（例如 repo-a）',
                ),
                const SizedBox(height: 8),
                FTextField(
                  key: const Key('plans.targets.addPath'),
                  label: const Text('目录路径'),
                  control: FTextFieldControl.managed(
                    controller: pathCtrl,
                    onChange: (_) => clearError(),
                  ),
                  hint: '目录路径（绝对路径或 ~/...）',
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final opt in const [
                      ('workspace', '工作区'),
                      ('temp', '临时目录'),
                      ('output', '输出目录'),
                    ])
                      FButton(
                        key: Key('plans.targets.addKind.${opt.$1}'),
                        variant: kind == opt.$1
                            ? FButtonVariant.secondary
                            : FButtonVariant.outline,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () {
                          setState(() => kind = opt.$1);
                          guard.notifyChanged();
                        },
                        child: Text(opt.$2),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                FTextField(
                  key: const Key('plans.targets.addNote'),
                  label: const Text('备注'),
                  control: FTextFieldControl.managed(controller: noteCtrl),
                  hint: '备注（可选）',
                ),
                if (validationError != null) ...[
                  const SizedBox(height: 10),
                  ErrorCallout(
                    key: const Key('plans.targets.addError'),
                    message: validationError!,
                  ),
                ],
                const SizedBox(height: 14),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FButton(
                      variant: FButtonVariant.outline,
                      mainAxisSize: MainAxisSize.min,
                      onPress: guard.requestClose,
                      child: const Text('取消'),
                    ),
                    FButton(
                      key: const Key('plans.targets.addConfirm'),
                      variant: FButtonVariant.primary,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () {
                        final targetKey = keyCtrl.text.trim();
                        final targetPath = pathCtrl.text.trim();
                        if (targetKey.isEmpty && targetPath.isEmpty) {
                          setState(() => validationError = '请填写标识和目录路径');
                          return;
                        }
                        if (targetKey.isEmpty) {
                          setState(() => validationError = '请填写标识');
                          return;
                        }
                        if (targetPath.isEmpty) {
                          setState(() => validationError = '请填写目录路径');
                          return;
                        }
                        clearError();
                        Navigator.of(dialogCtx).pop(true);
                      },
                      child: const Text('登记'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
    if (confirmed == true &&
        keyCtrl.text.trim().isNotEmpty &&
        pathCtrl.text.trim().isNotEmpty) {
      bloc.add(
        PlanTargetSaved(
          planRef: plan.id,
          key: keyCtrl.text.trim(),
          path: pathCtrl.text.trim(),
          kind: kind,
          note: noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
        ),
      );
    }
    void disposeControllers() {
      keyCtrl.dispose();
      pathCtrl.dispose();
      noteCtrl.dispose();
    }

    if (routeCompleted != null) {
      unawaited(routeCompleted!.whenComplete(disposeControllers));
    } else {
      disposeControllers();
    }
  }

  Future<void> _showLog(BuildContext context, HookRunView run) async {
    final bloc = context.read<PlansBloc>();
    final toast = ActionToastScope.maybeOf(context);
    try {
      final log = await bloc.readHookRunLog(run.id);
      if (!context.mounted) return;
      await showAppDialog<void>(
        context: context,
        builder: (dialogCtx) => Semantics(
          role: SemanticsRole.dialog,
          container: true,
          explicitChildNodes: true,
          scopesRoute: true,
          namesRoute: true,
          label: '日志 · ${run.hookName}',
          child: SaDialog.custom(
            constraints: responsiveDialogConstraints(
              dialogCtx,
              minWidth: 340,
              maxWidth: 640,
              maxHeight: 540,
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
                      '日志 · ${run.hookName}',
                      style: dialogCtx.theme.typography.body.md.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: responsiveDialogMaxHeight(
                        dialogCtx,
                        maxHeight: 320,
                        reservedHeight: 140,
                      ),
                    ),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        (log?.content.isNotEmpty ?? false)
                            ? log!.content
                            : '（无日志输出）',
                        style: buildMonoTextStyle(
                          base: dialogCtx.theme.typography.body.xs,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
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
        ),
      );
    } catch (e) {
      toast?.showError(formatHubError(e, fallbackPrefix: '读取日志失败'));
    }
  }

  Future<void> _confirmDeleteHook(
    BuildContext context,
    ResolvedPlanHookView hook,
  ) async {
    final bloc = context.read<PlansBloc>();
    final isPlanScoped = hook.sourceScope == 'plan';
    final ok = await showConfirmActionDialog(
      context,
      title: isPlanScoped
          ? '删除计划 Hook「${hook.name}」？'
          : '恢复 Hook「${hook.name}」默认配置？',
      description: isPlanScoped
          ? '删除后将从当前计划移除此专属 Hook，不再在计划验收或取消时触发。'
          : '将移除当前计划对该 Hook 的覆写配置，恢复继承项目或全局默认设置。',
      confirmLabel: isPlanScoped ? '确认删除' : '确认恢复',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    bloc.add(PlanHookDeleted(planRef: plan.id, hookId: hook.id));
  }

  Future<void> _confirmDeleteTarget(
    BuildContext context,
    PlanTargetView target,
  ) async {
    final bloc = context.read<PlansBloc>();
    final ok = await showConfirmActionDialog(
      context,
      title: '移除目标工作区「${target.key}」？',
      description:
          '路径：${target.path}\n移除后，后续 Hook 执行将不再收到此工作区的上下文路径（不会删除本地目录文件）。',
      confirmLabel: '确认移除',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    bloc.add(PlanTargetDeleted(planRef: plan.id, key: target.key));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isMutating = context.select((PlansBloc b) => b.state.mutating);
    final hooks = plan.hooks;
    final targets = plan.targets;
    final runs = plan.hookRuns;

    final children = <Widget>[
      if (!hooksSupported) ...[
        StageWarningBanner(
          key: const Key('plans.hooks.unsupportedBanner'),
          message:
              '当前连接的 Hub 不支持$lifecycleHooksLabel，无法读取或触发计划$hookTabLabel与目标工作区。请升级并重启 Hub（superagent daemon restart）后重新检测。',
          retryKey: const Key('plans.hooks.unsupportedBanner.retry'),
          onRetry: onRetryHooksCheck,
        ),
        const SizedBox(height: 12),
      ],
      Row(
        children: [
          Expanded(
            child: Text(
              '生效$hookTabLabel（${hooks.length}）',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (isMutating) ...[
            const StageSavingIndicator(key: Key('plans.hooks.savingIndicator')),
            const SizedBox(width: 6),
          ],
          if (onOpenHooksSettings != null) ...[
            FButton(
              key: const Key('plans.hooks.openSettings'),
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              prefix: const Icon(FLucideIcons.settings, size: 12),
              onPress: onOpenHooksSettings,
              child: const Text('全局设置'),
            ),
            const SizedBox(width: 4),
          ],
          if (hooksSupported)
            FButton(
              key: const Key('plans.hooks.addButton'),
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              prefix: const Icon(FLucideIcons.plus, size: 12),
              onPress: isMutating ? null : () => _addCustomHook(context),
              child: const Text('新增'),
            ),
        ],
      ),
      const SizedBox(height: 6),
      if (hooks.isEmpty)
        Text(
          hooksSupported
              ? '当前计划无生效$hookTabLabel。可在「设置 → $lifecycleHooksLabel」为项目配置，或在此新增计划专属$hookTabLabel。'
              : 'Hub 升级并重启后即可查看和配置计划$hookTabLabel。',
          style: theme.typography.body.xs.copyWith(
            color: theme.colors.mutedForeground,
          ),
        )
      else
        for (final h in hooks)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              key: Key('plans.hooks.item.${h.id}'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: tokens.canvas,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CompactActionCluster(
                    collapseBelowWidth: 360,
                    overflowButtonKey: Key('plans.hooks.item.${h.id}.moreMenu'),
                    leading: Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          h.name,
                          style: theme.typography.body.xs.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        SaBadge.custom(
                          variant: SaBadgeVariant.neutral,
                          child: Text(h.sourceScopeLabel),
                        ),
                        if (h.overridden)
                          SaBadge.custom(
                            variant: SaBadgeVariant.outline,
                            child: const Text('已覆写'),
                          ),
                        if (h.requiresApproval)
                          SaBadge.custom(
                            variant: SaBadgeVariant.error,
                            child: const Text('待审批'),
                          ),
                      ],
                    ),
                    secondaryActions: [
                      CompactActionItem(
                        key: Key('plans.hooks.item.${h.id}.toggle'),
                        label: h.enabled ? '禁用' : '启用',
                        icon: h.enabled
                            ? FLucideIcons.circlePause
                            : FLucideIcons.circlePlay,
                        onPress: isMutating
                            ? null
                            : () => context.read<PlansBloc>().add(
                                PlanHookSaved(
                                  planRef: plan.id,
                                  hookId: h.id,
                                  kind: h.sourceScope == 'plan'
                                      ? 'custom'
                                      : 'override',
                                  baseHookId: h.sourceScope == 'plan'
                                      ? null
                                      : h.id,
                                  enabled: !h.enabled,
                                ),
                              ),
                      ),
                      if (h.sourceScope == 'plan' || h.overridden)
                        CompactActionItem(
                          key: Key('plans.hooks.item.${h.id}.delete'),
                          label: h.sourceScope == 'plan' ? '删除' : '恢复',
                          icon: h.sourceScope == 'plan'
                              ? FLucideIcons.trash2
                              : FLucideIcons.rotateCcw,
                          destructive: h.sourceScope == 'plan',
                          onPress: isMutating
                              ? null
                              : () => _confirmDeleteHook(context, h),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  CollapsibleCommandPreview(
                    command: h.command,
                    toggleKey: Key('plans.hooks.${h.id}.commandToggle'),
                  ),
                ],
              ),
            ),
          ),
      const SizedBox(height: 14),
      Row(
        children: [
          Expanded(
            child: Text(
              '目标工作区（${targets.length}）',
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (hooksSupported)
            FButton(
              key: const Key('plans.targets.addButton'),
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              prefix: const Icon(FLucideIcons.plus, size: 12),
              onPress: isMutating ? null : () => _addTarget(context),
              child: const Text('登记'),
            ),
        ],
      ),
      const SizedBox(height: 6),
      if (targets.isEmpty)
        Text(
          '未登记外部目标目录（调度型项目可由$planSessionLabel或手动登记，通过 SA_HOOK_CONTEXT_FILE 传递给脚本）。',
          style: theme.typography.body.xs.copyWith(
            color: theme.colors.mutedForeground,
          ),
        )
      else
        for (final t in targets)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.canvas,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: CompactActionCluster(
                collapseBelowWidth: 360,
                overflowButtonKey: Key('plans.targets.${t.key}.moreMenu'),
                leading: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${t.key} · ${t.kindLabel}',
                      style: theme.typography.body.xs.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      t.path,
                      style: buildMonoTextStyle(
                        base: theme.typography.body.xs,
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                  ],
                ),
                secondaryActions: [
                  if (t.kind == 'workspace' && t.path.trim().isNotEmpty)
                    CompactActionItem(
                      key: Key('plans.targets.${t.key}.openDiff'),
                      label: 'Diff',
                      icon: FLucideIcons.fileDiff,
                      showIconInline: true,
                      onPress: () {
                        final width = MediaQuery.sizeOf(context).width;
                        UiActionCoordinator.dispatch(
                          context,
                          UiActionEvent(
                            actionId: 'plan-target-diff-${plan.id}-${t.key}',
                            kind: 'open_diff',
                            label: 'Diff · ${t.key}',
                            at: DateTime.now().millisecondsSinceEpoch,
                            payload: {
                              'repoPath': t.path.trim(),
                              'label': t.key,
                              'scope': 'working',
                              'planId': plan.id,
                            },
                          ),
                          sizeClass: WindowSizeClass.fromWidth(width),
                        );
                      },
                    ),
                  CompactActionItem(
                    key: Key('plans.targets.${t.key}.remove'),
                    label: '移除',
                    icon: FLucideIcons.trash2,
                    destructive: true,
                    onPress: isMutating
                        ? null
                        : () => _confirmDeleteTarget(context, t),
                  ),
                ],
              ),
            ),
          ),
      const SizedBox(height: 14),
      Text(
        '执行历史（${runs.length}）',
        style: theme.typography.body.xs.copyWith(fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 6),
      if (runs.isEmpty)
        Text(
          '验收或取消后触发的 Hook 记录将显示在此处。',
          style: theme.typography.body.xs.copyWith(
            color: theme.colors.mutedForeground,
          ),
        )
      else
        for (final run in runs)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Container(
              key: Key('plans.hooks.run.${run.id}'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.canvas,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: CompactActionCluster(
                collapseBelowWidth: 360,
                overflowButtonKey: Key('plans.hooks.run.${run.id}.moreMenu'),
                leading: Row(
                  children: [
                    SaBadge.custom(
                      variant:
                          run.status == 'failed' || run.status == 'timed_out'
                          ? SaBadgeVariant.error
                          : run.status == 'succeeded'
                          ? SaBadgeVariant.neutral
                          : SaBadgeVariant.outline,
                      child: Text(run.statusLabel),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${run.hookName}${run.durationMs != null ? ' · ${(run.durationMs! / 1000).toStringAsFixed(1)}s' : ''}',
                        style: theme.typography.body.xs,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                secondaryActions: [
                  if (run.logPath != null)
                    CompactActionItem(
                      key: Key('plans.hooks.run.${run.id}.log'),
                      label: '日志',
                      icon: FLucideIcons.fileText,
                      onPress: () => _showLog(context, run),
                    ),
                  if (run.canRetry)
                    CompactActionItem(
                      key: Key('plans.hooks.run.${run.id}.retry'),
                      label: '重试',
                      icon: FLucideIcons.rotateCcw,
                      onPress: isMutating
                          ? null
                          : () => context.read<PlansBloc>().add(
                              PlanHookRunRetried(
                                runId: run.id,
                                planId: plan.id,
                              ),
                            ),
                    ),
                ],
              ),
            ),
          ),
    ];

    if (embedded) {
      return Padding(
        key: Key('plans.hooks.panel.${plan.id}'),
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      );
    }

    return ListView(
      key: Key('plans.hooks.panel.${plan.id}'),
      padding: const EdgeInsets.all(12),
      children: children,
    );
  }
}
