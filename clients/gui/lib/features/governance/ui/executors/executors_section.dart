import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import 'executor_card.dart';
import 'executor_editor_card.dart';
import '../shared/governance_editor_dialog.dart';

/// Manages viewing, creating, editing, and deleting local executors (`workers.yaml` profiles).
class ExecutorsSection extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;

  const ExecutorsSection({super.key, required this.conn, required this.gov});

  @override
  State<ExecutorsSection> createState() => _ExecutorsSectionState();
}

class _ExecutorsSectionState extends State<ExecutorsSection> {
  @override
  void initState() {
    super.initState();
    if (widget.conn.user?.admin == true &&
        widget.gov.runtimeProbes.isEmpty &&
        !widget.gov.probingRuntimes) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<GovernanceBloc>().add(
          const GovernanceRuntimesProbeRequested(),
        );
      });
    }
  }

  Future<void> _openEditor([FleetProfileView? profile]) {
    return showGovernanceEditorDialog(
      context,
      dialogKey: const Key('shell.executors.editorDialog'),
      maxWidth: 660,
      builder: (dialogCtx, _, gov, onCancel, markAwaitingSave) =>
          ExecutorEditorCard(
            gov: gov,
            initialProfile: profile,
            embeddedInDialog: true,
            onCancel: onCancel,
            onSave: (saved, renameFrom) {
              if (!markAwaitingSave(action: 'profile.save')) {
                return;
              }
              dialogCtx.read<GovernanceBloc>().add(
                GovernanceProfileSaved(profile: saved, renameFrom: renameFrom),
              );
            },
          ),
    );
  }

  FleetProfileView _defaultProfileFor(String agent, GovernanceState gov) {
    final existingIds = {for (final p in gov.profiles) p.id};
    String uniqueId(String base) {
      if (!existingIds.contains(base)) return base;
      var suffix = 2;
      while (existingIds.contains('$base-$suffix')) {
        suffix++;
      }
      return '$base-$suffix';
    }

    switch (agent) {
      case 'claude_code':
        return FleetProfileView(
          id: uniqueId('claude-code'),
          agent: 'claude_code',
          providerKind: 'approved_saas',
          providerName: 'anthropic',
          permissionMode: 'acceptEdits',
          satisfies: const ['coder.high'],
          capabilities: const ['tools:write', 'network:git'],
        );
      case 'codex':
        return FleetProfileView(
          id: uniqueId('codex'),
          agent: 'codex',
          providerKind: 'approved_saas',
          providerName: 'openai',
          sandboxPolicy: 'workspace-write',
          satisfies: const ['coder.high'],
          capabilities: const ['tools:write', 'network:git'],
        );
      case 'pi':
      default:
        return FleetProfileView(
          id: uniqueId(agent.isEmpty ? 'pi' : agent),
          agent: agent.isEmpty ? 'pi' : agent,
          providerKind: 'approved_saas',
          providerName: gov.mainSessionModel?.provider ?? 'anthropic',
          satisfies: const ['coder.high'],
          capabilities: const ['tools:write', 'network:git'],
        );
    }
  }

  Future<void> _confirmDelete(FleetProfileView profile) async {
    final bloc = context.read<GovernanceBloc>();
    final referencingRoles = widget.gov.roles
        .where((r) => r.workers.contains(profile.id))
        .map((r) => r.name)
        .toList();
    final description = referencingRoles.isEmpty
        ? '删除后将从 workers.yaml 移除此本机执行器配置。'
        : '注意：角色「${referencingRoles.join("、")}」当前绑定了此执行器。删除前请先调整相关角色的可用执行器配置，否则服务端将拒绝删除。';
    final confirmed = await showConfirmActionDialog(
      context,
      title: '删除执行器「${profile.id}」？',
      description: description,
      confirmLabel: '确认删除',
      destructive: true,
    );
    if (!confirmed) return;
    bloc.add(GovernanceProfileDeleted(profile.id));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final gov = widget.gov;
    final isAdmin = widget.conn.user?.admin == true;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '本机执行器（${gov.profiles.length}）',
                key: const Key('shell.executors.section'),
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (isAdmin)
              FButton(
                key: const Key('shell.executors.openEditorButton'),
                variant: FButtonVariant.outline,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: _openEditor,
                child: const Text('+ 新建执行器'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'SuperAgent 在本机直接调度本地编码 Agent（保存至 workers.yaml），供角色绑定与派发使用。',
          style: theme.typography.body.xs.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
        if (isAdmin) ...[
          const SizedBox(height: 10),
          FCard(
            key: const Key('shell.executors.runtimeProbeBar'),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(FLucideIcons.terminal, size: 13),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '本机运行环境自检',
                          style: theme.typography.body.xs.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      FButton(
                        key: const Key('shell.executors.probeButton'),
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        prefix: const Icon(FLucideIcons.refreshCw, size: 11),
                        onPress: gov.probingRuntimes
                            ? null
                            : () => context.read<GovernanceBloc>().add(
                                const GovernanceRuntimesProbeRequested(),
                              ),
                        child: Text(gov.probingRuntimes ? '检测中…' : '重新检测'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (gov.runtimeProbes.isEmpty)
                    Text(
                      gov.probingRuntimes
                          ? '正在探测本机 CLI 版本…'
                          : '点击「重新检测」查看 Claude Code / Codex / Pi 可用状态。',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: theme.colors.mutedForeground,
                      ),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final p in gov.runtimeProbes)
                          () {
                            final alreadyConfigured = gov.profiles.any(
                              (profile) => profile.agent == p.agent,
                            );
                            final dotColor = !p.available
                                ? tokens.textTertiary
                                : p.isUnauthenticated
                                ? tokens.statusWarning
                                : p.isAuthUnknown
                                ? tokens.textSecondary
                                : tokens.statusSuccess;
                            final cardBg = p.isUnauthenticated
                                ? tokens.statusWarningSurface
                                : !p.available
                                ? tokens.softCard
                                : tokens.card;
                            final cardBorder = p.isUnauthenticated
                                ? tokens.statusWarningBorder
                                : tokens.borderSubtle;
                            return Container(
                              key: Key('shell.executors.runtime.${p.agent}'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: cardBg,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusSm,
                                ),
                                border: Border.all(color: cardBorder),
                              ),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 320,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          key: Key(
                                            'shell.executors.runtime.${p.agent}.dot',
                                          ),
                                          width: 7,
                                          height: 7,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: dotColor,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            p.available
                                                ? '${p.displayLabel} v${p.version ?? "?"}'
                                                : '${p.displayLabel} 未检测到',
                                            style: theme.typography.body.xs
                                                .copyWith(
                                                  fontSize: 11,
                                                  fontWeight: p.available
                                                      ? FontWeight.w600
                                                      : FontWeight.w400,
                                                  color: p.available
                                                      ? theme.colors.foreground
                                                      : theme
                                                            .colors
                                                            .mutedForeground,
                                                ),
                                          ),
                                        ),
                                        if (p.isAuthenticated) ...[
                                          const SizedBox(width: 6),
                                          _RuntimeAuthBadge(
                                            badgeKey: Key(
                                              'shell.executors.runtime.${p.agent}.authBadge',
                                            ),
                                            label: '已登录',
                                            background:
                                                tokens.statusSuccessSurface,
                                            foreground: tokens.statusSuccess,
                                          ),
                                        ] else if (p.isUnauthenticated) ...[
                                          const SizedBox(width: 6),
                                          _RuntimeAuthBadge(
                                            badgeKey: Key(
                                              'shell.executors.runtime.${p.agent}.authBadge',
                                            ),
                                            label: '未登录',
                                            background:
                                                tokens.statusWarningSurface,
                                            borderColor:
                                                tokens.statusWarningBorder,
                                            foreground: tokens.statusWarning,
                                          ),
                                        ],
                                        if (p.available &&
                                            !p.isUnauthenticated &&
                                            isAdmin &&
                                            !alreadyConfigured) ...[
                                          const SizedBox(width: 8),
                                          FButton(
                                            key: Key(
                                              'shell.executors.quickCreate.${p.agent}',
                                            ),
                                            variant: FButtonVariant.outline,
                                            size: FButtonSizeVariant.xs,
                                            mainAxisSize: MainAxisSize.min,
                                            onPress: gov.isSaving
                                                ? null
                                                : () => context
                                                      .read<GovernanceBloc>()
                                                      .add(
                                                        GovernanceProfileSaved(
                                                          profile:
                                                              _defaultProfileFor(
                                                                p.agent,
                                                                gov,
                                                              ),
                                                        ),
                                                      ),
                                            child: const Text('一键启用'),
                                          ),
                                        ],
                                      ],
                                    ),
                                    if (p.isUnauthenticated) ...[
                                      const SizedBox(height: 5),
                                      Text(
                                        p.authDetail ?? '需要登录 CLI 后才能执行任务',
                                        key: Key(
                                          'shell.executors.runtime.${p.agent}.authDetail',
                                        ),
                                        style: theme.typography.body.xs
                                            .copyWith(
                                              fontSize: 11,
                                              color: tokens.statusWarning,
                                            ),
                                      ),
                                      const SizedBox(height: 6),
                                      _CopyableLoginCommandChip(
                                        chipKey: Key(
                                          'shell.executors.runtime.${p.agent}.copyLogin',
                                        ),
                                        command:
                                            p.loginCommand ??
                                            (p.agent == 'pi'
                                                ? '~/.pi/agent/models.json'
                                                : p.loginGuidance),
                                        displayText:
                                            p.loginCommand ?? p.loginGuidance,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            );
                          }(),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
        if (!isAdmin) ...[
          const SizedBox(height: 8),
          const StageReadOnlyBanner(message: '当前为只读视图（仅管理员可新建、修改或删除本机执行器）'),
        ],
        const SizedBox(height: 8),
        if (gov.isLoading && gov.profiles.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: AsyncLoadingIndicator(label: '正在加载本机执行器…')),
          )
        else if (gov.profiles.isEmpty)
          StageEmptyCard.roleAware(
            cardKey: const Key('shell.executors.emptyProfiles'),
            icon: FLucideIcons.cpu,
            title: '暂未配置本机执行器',
            isAdmin: isAdmin,
            adminDescription:
                '点击右上角「+ 新建执行器」添加配置，或在服务端目录运行 superagent init 生成 workers.yaml。',
            readOnlyDescription: '暂未配置本机执行器，请联系管理员添加。',
          )
        else
          for (final p in gov.profiles)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: ExecutorCard(
                profile: p,
                isAdmin: isAdmin,
                onEdit: () => _openEditor(p),
                onDelete: () => _confirmDelete(p),
              ),
            ),
      ],
    );
  }
}

class _RuntimeAuthBadge extends StatelessWidget {
  final Key badgeKey;
  final String label;
  final Color background;
  final Color foreground;
  final Color? borderColor;

  const _RuntimeAuthBadge({
    required this.badgeKey,
    required this.label,
    required this.background,
    required this.foreground,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      key: badgeKey,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(4),
        border: borderColor != null ? Border.all(color: borderColor!) : null,
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: foreground,
        ),
      ),
    );
  }
}

class _CopyableLoginCommandChip extends StatefulWidget {
  final Key chipKey;
  final String command;
  final String displayText;

  const _CopyableLoginCommandChip({
    required this.chipKey,
    required this.command,
    required this.displayText,
  });

  @override
  State<_CopyableLoginCommandChip> createState() =>
      _CopyableLoginCommandChipState();
}

class _CopyableLoginCommandChipState extends State<_CopyableLoginCommandChip> {
  bool _copied = false;
  Timer? _revertTimer;

  @override
  void dispose() {
    _revertTimer?.cancel();
    super.dispose();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.command));
    setState(() => _copied = true);
    _revertTimer?.cancel();
    _revertTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return FButton(
      key: widget.chipKey,
      variant: FButtonVariant.outline,
      size: FButtonSizeVariant.xs,
      mainAxisSize: MainAxisSize.min,
      suffix: Icon(
        _copied ? FLucideIcons.check : FLucideIcons.copy,
        size: 12,
        color: _copied ? tokens.statusSuccess : theme.colors.mutedForeground,
      ),
      onPress: _copy,
      child: Text(
        widget.displayText,
        style: theme.typography.body.xs.copyWith(
          fontSize: 11,
          fontFamily: 'monospace',
        ),
      ),
    );
  }
}
