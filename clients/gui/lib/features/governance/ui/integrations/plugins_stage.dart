import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/person_source_avatar.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../state/governance_search_query.dart';
import 'plugin_auth_dialog.dart';
import '../../../../core/widgets/app_icon_button.dart';
import 'plugin_detail_view.dart';
import 'plugin_entry_model.dart';
import 'plugin_install_dialog.dart';
import 'plugin_logs_dialog.dart';
import 'watches_summary_card.dart';

/// Paseo-inspired single-instance Plugins stage:
/// unified list with clean on/off switches, overflow menu for install/sync/disable-all,
/// and drill-down detail view for settings, auth, webhook URL, and maintenance actions.
class PluginsStage extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;
  final ScrollController scrollController;

  const PluginsStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.scrollController,
  });

  @override
  State<PluginsStage> createState() => _PluginsStageState();
}

class _PluginsStageState extends State<PluginsStage> {
  String _searchQuery = '';
  String? _selectedPluginId;
  bool _enableAfterSave = false;
  String? _pendingToastMessage;
  String? _pendingAction;
  int _pendingDisableAllRemaining = 0;
  int _lastSeenSaveSuccessNonce = 0;
  int _lastSeenSyncSuccessNonce = 0;
  int _lastSeenSaveErrorNonce = 0;

  @override
  void initState() {
    super.initState();
    _lastSeenSaveSuccessNonce = widget.gov.saveSuccessNonce;
    _lastSeenSyncSuccessNonce = widget.gov.integrationSyncSuccessNonce;
    _lastSeenSaveErrorNonce = widget.gov.saveErrorNonce;
  }

  static bool _isIntegrationAction(String? action) =>
      action == 'integration.save' ||
      action == 'integration.delete' ||
      action == 'integration.sync';

  bool _isPluginScopedError(GovernanceState gov) {
    if (gov.saveError == null || !_isIntegrationAction(gov.lastSaveAction)) {
      return false;
    }
    final targetId = gov.lastSaveTargetId;
    if (targetId != null) {
      for (final item in gov.integrations) {
        if (item.id == targetId) {
          return !item.isMcp;
        }
      }
    }
    return true;
  }

  void _handleGovernanceUpdate(GovernanceState next) {
    if (next.saveErrorNonce != _lastSeenSaveErrorNonce) {
      _lastSeenSaveErrorNonce = next.saveErrorNonce;
      if (_isPluginScopedError(next)) {
        _pendingAction = null;
        _pendingToastMessage = null;
        _pendingDisableAllRemaining = 0;
        final msg = next.saveError!;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ActionToastScope.maybeOf(context)?.showError(msg);
          }
        });
      }
    }

    if (next.saveSuccessNonce != _lastSeenSaveSuccessNonce) {
      final delta = next.saveSuccessNonce - _lastSeenSaveSuccessNonce;
      _lastSeenSaveSuccessNonce = next.saveSuccessNonce;
      final action = next.lastSaveAction;
      if (_pendingDisableAllRemaining > 0 && action == 'integration.save') {
        final step = delta > 0 ? delta : 1;
        _pendingDisableAllRemaining = (_pendingDisableAllRemaining - step)
            .clamp(0, 1 << 30);
        if (_pendingDisableAllRemaining == 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              ActionToastScope.maybeOf(context)?.showInfo('已停用全部插件');
            }
          });
        }
      } else if (_pendingAction != null && action == _pendingAction) {
        final msg = _pendingToastMessage;
        _pendingAction = null;
        _pendingToastMessage = null;
        if (_enableAfterSave) {
          _enableAfterSave = false;
        }
        if (msg != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              ActionToastScope.maybeOf(context)?.showInfo(msg);
            }
          });
        }
      }
    }

    if (next.integrationSyncSuccessNonce != _lastSeenSyncSuccessNonce) {
      _lastSeenSyncSuccessNonce = next.integrationSyncSuccessNonce;
      if (_pendingAction == 'integration.sync') {
        final msg = _pendingToastMessage;
        _pendingAction = null;
        _pendingToastMessage = null;
        if (msg != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              ActionToastScope.maybeOf(context)?.showInfo(msg);
            }
          });
        }
      }
    }
  }

  @override
  void didUpdateWidget(covariant PluginsStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _handleGovernanceUpdate(widget.gov);
  }

  void _handleToggle(
    BuildContext context,
    PluginListEntry entry,
    bool nextEnabled,
  ) {
    final existing = entry.config;
    if (existing != null) {
      context.read<GovernanceBloc>().add(
        GovernanceIntegrationSaved(
          integration: existing.copyWith(enabled: nextEnabled),
        ),
      );
      return;
    }
    final manifest = entry.manifest;
    if (nextEnabled && manifest != null) {
      if (hasMissingRequiredSchemaFields(manifest)) {
        setState(() {
          _selectedPluginId = entry.id;
          _enableAfterSave = true;
        });
        ActionToastScope.maybeOf(context)?.showInfo('请先填写必填项后再启用');
        return;
      }
      context.read<GovernanceBloc>().add(
        GovernanceIntegrationSaved(
          integration: buildDefaultPluginConfig(manifest, enabled: true),
        ),
      );
    }
  }

  void _handleDisableAll(BuildContext context, List<PluginListEntry> entries) {
    final govBloc = context.read<GovernanceBloc>();
    var count = 0;
    for (final entry in entries) {
      final cfg = entry.config;
      if (cfg != null && cfg.enabled) {
        count += 1;
        govBloc.add(
          GovernanceIntegrationSaved(integration: cfg.copyWith(enabled: false)),
        );
      }
    }
    if (count > 0) {
      _pendingDisableAllRemaining = count;
    }
  }

  Future<void> _handleRunSetup(
    BuildContext context,
    InstalledPluginView plugin,
  ) async {
    final missingInstallable = plugin.prerequisiteStatus
        .where(
          (p) =>
              p.status != 'ok' &&
              p.installCommand != null &&
              p.installCommand!.isNotEmpty,
        )
        .toList();
    var runPrerequisites = false;
    final confirmed = await showFDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx, style, animation) => FDialog(
        style: style,
        animation: animation,
        constraints: const BoxConstraints(minWidth: 380, maxWidth: 480),
        builder: (_, _) => StatefulBuilder(
          builder: (ctx, setLocal) {
            final theme = ctx.theme;
            final tokens = ctx.visualTokens;
            return Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '修复环境「${plugin.name}」',
                    style: theme.typography.body.md.copyWith(
                      fontWeight: FontWeight.w600,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (plugin.setupSteps.isNotEmpty) ...[
                    Text(
                      '将执行 ${plugin.setupSteps.length} 个准备步骤：',
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final s in plugin.setupSteps)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text(
                          '• ${s.label} (${s.commandLine})',
                          style: theme.typography.body.xs.copyWith(
                            fontFamily: 'monospace',
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                  ] else
                    Text(
                      '将重新探测依赖并执行健康检查。',
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                  if (missingInstallable.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    for (final m in missingInstallable)
                      Text(
                        '缺少依赖：${m.command} → ${m.installCommand}',
                        style: theme.typography.body.xs.copyWith(
                          fontFamily: 'monospace',
                          color: tokens.statusWarning,
                        ),
                      ),
                    const SizedBox(height: 8),
                    FCheckbox(
                      key: Key('shell.plugins.setup.runPrereqs.${plugin.id}'),
                      value: runPrerequisites,
                      onChange: (v) => setLocal(() => runPrerequisites = v),
                      label: const Text('自动安装缺失的系统依赖'),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      FButton(
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => Navigator.of(ctx).pop(false),
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 8),
                      FButton(
                        key: Key('shell.plugins.setup.confirm.${plugin.id}'),
                        variant: FButtonVariant.primary,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => Navigator.of(ctx).pop(true),
                        child: const Text('开始修复'),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      final res = await context.read<GovernanceBloc>().setupPlugin(
        id: plugin.id,
        runPrerequisites: runPrerequisites,
      );
      if (!context.mounted) return;
      final toast = ActionToastScope.maybeOf(context);
      if (res.ok) {
        toast?.showInfo('环境修复完成：${plugin.name}');
      } else {
        toast?.showError('环境修复失败：${res.error ?? '请查看日志'}');
      }
    } catch (e) {
      if (!context.mounted) return;
      ActionToastScope.maybeOf(context)
          ?.showError(formatHubError(e, fallbackPrefix: '环境修复失败'));
    }
  }

  Future<void> _handleUpdatePlugin(
    BuildContext context,
    InstalledPluginView plugin,
  ) async {
    try {
      final res = await context.read<GovernanceBloc>().updatePlugin(
        id: plugin.id,
      );
      if (!context.mounted) return;
      final toast = ActionToastScope.maybeOf(context);
      if (res.ok) {
        toast?.showInfo(
          '已更新 ${plugin.name}${res.plugin.version != null ? ' ${res.plugin.version}' : ''}',
        );
      } else {
        toast?.showError('更新失败：${res.error ?? '已保留旧版本'}');
      }
    } catch (e) {
      if (!context.mounted) return;
      ActionToastScope.maybeOf(context)
          ?.showError(formatHubError(e, fallbackPrefix: '更新插件失败'));
    }
  }

  Future<void> _handleReloadPlugin(
    BuildContext context,
    InstalledPluginView plugin,
  ) async {
    try {
      final res = await context.read<GovernanceBloc>().reloadPlugin(
        id: plugin.id,
      );
      if (!context.mounted) return;
      ActionToastScope.maybeOf(context)
          ?.showInfo('已重新加载 ${res.reloadedCount} 个插件');
    } catch (e) {
      if (!context.mounted) return;
      ActionToastScope.maybeOf(context)
          ?.showError(formatHubError(e, fallbackPrefix: '重新加载失败'));
    }
  }

  Future<void> _handleRemoveEntry(
    BuildContext context,
    PluginListEntry entry,
  ) async {
    final manifest = entry.manifest;
    if (manifest == null) {
      final cfg = entry.config;
      if (cfg == null) return;
      final confirmed = await showConfirmActionDialog(
        context,
        title: '删除插件「${entry.displayName}」？',
        description: '确认删除该插件配置？',
        confirmLabel: '删除',
        destructive: true,
      );
      if (!confirmed || !context.mounted) return;
      context.read<GovernanceBloc>().add(
        GovernanceIntegrationDeleted(cfg.id, force: true),
      );
      setState(() => _selectedPluginId = null);
      return;
    }

    final isLink = manifest.installMode == 'link';
    final activeIntegrations = findActiveIntegrationsForPlugin(
      widget.gov.integrations,
      manifest,
    );
    final hasActive = activeIntegrations.isNotEmpty;
    final descriptionParts = <String>[
      if (hasActive)
        '当前有 ${activeIntegrations.length} 个启用中的集成配置正在使用该插件：${activeIntegrations.join('、')}。强制卸载仅会删除插件文件，并保留上述启用中的集成配置。'
      else
        '确认卸载该插件？',
      if (isLink) '当前为本地开发链接，卸载不会删除原始源码目录。',
    ];
    final confirmed = await showConfirmActionDialog(
      context,
      title: '卸载插件「${manifest.name}」？',
      description: descriptionParts.join('\n'),
      confirmLabel: hasActive ? '强制卸载' : '卸载',
      destructive: true,
      confirmButtonKey: Key('shell.plugins.remove.confirm.${manifest.id}'),
    );
    if (!confirmed || !context.mounted) return;
    try {
      final gov = context.read<GovernanceBloc>();
      final res = await gov.removePlugin(id: manifest.id, force: hasActive);
      if (!context.mounted) return;
      if (res.ok) {
        ActionToastScope.maybeOf(context)?.showInfo(
          hasActive ? '已强制卸载 ${manifest.name}' : '已卸载 ${manifest.name}',
        );
        setState(() => _selectedPluginId = null);
        return;
      }
      // Defensive fallback if the server reports newly added active integrations (409).
      if (!hasActive && res.activeIntegrations.isNotEmpty) {
        final forceConfirmed = await showConfirmActionDialog(
          context,
          title: '插件「${manifest.name}」正在使用中',
          description: '关联配置：${res.activeIntegrations.join('、')}。\n确认强制卸载吗？',
          confirmLabel: '强制卸载',
          destructive: true,
          confirmButtonKey: Key(
            'shell.plugins.remove.forceConfirm.${manifest.id}',
          ),
        );
        if (!forceConfirmed || !context.mounted) return;
        final forceRes = await gov.removePlugin(id: manifest.id, force: true);
        if (!context.mounted) return;
        if (forceRes.ok) {
          ActionToastScope.maybeOf(context)?.showInfo('已强制卸载 ${manifest.name}');
          setState(() => _selectedPluginId = null);
        } else {
          ActionToastScope.maybeOf(context)
              ?.showError(forceRes.error ?? '卸载失败');
        }
        return;
      }
      ActionToastScope.maybeOf(context)?.showError(res.error ?? '卸载失败');
    } catch (e) {
      if (!context.mounted) return;
      ActionToastScope.maybeOf(context)
          ?.showError(formatHubError(e, fallbackPrefix: '卸载插件失败'));
    }
  }

  Future<void> _handleLogout(BuildContext context, IntegrationView item) async {
    final confirmed = await showConfirmActionDialog(
      context,
      title: '退出「${item.name.isEmpty ? item.id : item.name}」登录态？',
      description: '将清除已保存的登录凭据，重新授权后才能继续连接。',
      confirmLabel: '退出登录',
      destructive: true,
      confirmButtonKey: Key('shell.integrations.logout.confirm.${item.id}'),
    );
    if (!confirmed || !context.mounted) return;
    try {
      await context.read<GovernanceBloc>().logoutIntegrationAuth(id: item.id);
      if (!context.mounted) return;
      ActionToastScope.maybeOf(context)?.showInfo('已退出登录');
    } catch (e) {
      if (!context.mounted) return;
      ActionToastScope.maybeOf(context)
          ?.showError(formatHubError(e, fallbackPrefix: '退出登录失败'));
    }
  }

  ({String label, Color color})? _statusHint(
    PluginListEntry entry,
    AppVisualTokens tokens,
  ) {
    final manifest = entry.manifest;
    if (manifest?.compatibilityError != null) {
      return (label: '不兼容', color: tokens.dangerText);
    }
    final status = entry.config?.status;
    if (entry.isEnabled && status != null) {
      if (status.circuitOpen) {
        return (label: '已暂停', color: tokens.dangerText);
      }
      if (status.state == 'setup_required') {
        return (label: '需配置环境', color: tokens.statusWarning);
      }
      if (status.state == 'auth_required') {
        return (label: '需登录', color: tokens.statusWarning);
      }
      if (status.state == 'error') {
        return (label: '连接异常', color: tokens.dangerText);
      }
      final vault = status.vault;
      final vaultLabel = vault?.accountLabel ?? vault?.accountId;
      if (vault != null && vault.configured && vaultLabel != null) {
        return (label: vaultLabel, color: tokens.textTertiary);
      }
    } else if (manifest != null && manifest.missingPrerequisiteCount > 0) {
      return (
        label: '缺 ${manifest.missingPrerequisiteCount} 项依赖',
        color: tokens.statusWarning,
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isAdmin = widget.conn.user?.admin == true;
    final gov = widget.gov;
    final entries = buildUnifiedPluginEntries(
      gov.installedPlugins,
      gov.integrations,
    );

    if (_selectedPluginId != null) {
      PluginListEntry? selected;
      for (final e in entries) {
        if (e.id == _selectedPluginId) {
          selected = e;
          break;
        }
      }
      if (selected != null) {
        final cfg = selected.config;
        final watchTargetId = cfg?.id ?? selected.id;
        final entryWatches = gov.watches
            .where(
              (w) => w.mode != 'mcp_poll' && w.integrationId == watchTargetId,
            )
            .toList();
        final matchesSelectedTarget =
            gov.lastSaveTargetId == watchTargetId ||
            (gov.lastSaveAction == 'integration.sync' &&
                gov.lastSaveTargetId == null &&
                cfg == null);
        final detailSaveError =
            _isPluginScopedError(gov) && matchesSelectedTarget
            ? gov.saveError
            : null;
        return BlocListener<GovernanceBloc, GovernanceState>(
          listener: (_, next) => _handleGovernanceUpdate(next),
          child: PluginDetailView(
            entry: selected,
            isAdmin: isAdmin,
            isBusy: gov.isSaving,
            saveError: detailSaveError,
            saveErrorAction: detailSaveError != null
                ? gov.lastSaveAction
                : null,
            onClearSaveError: () => context.read<GovernanceBloc>().add(
              const GovernanceSaveErrorCleared(),
            ),
            testingIntegrationId: gov.testingIntegrationId,
            lastTestResult: gov.lastIntegrationTestResult,
            enableAfterSave: _enableAfterSave,
            scrollController: widget.scrollController,
            watches: entryWatches,
            onBack: () {
              if (gov.saveError != null) {
                context.read<GovernanceBloc>().add(
                  const GovernanceSaveErrorCleared(),
                );
              }
              setState(() {
                _selectedPluginId = null;
                _enableAfterSave = false;
              });
            },
            onToggleEnabled: (next) => _handleToggle(context, selected!, next),
            onTest: () {
              if (cfg == null) return;
              context.read<GovernanceBloc>().add(
                GovernanceIntegrationTested(id: cfg.id),
              );
            },
            onSetup: selected.manifest == null
                ? null
                : () => _handleRunSetup(context, selected!.manifest!),
            onUpdate: selected.manifest == null
                ? null
                : () => _handleUpdatePlugin(context, selected!.manifest!),
            onReload: selected.manifest == null
                ? null
                : () => _handleReloadPlugin(context, selected!.manifest!),
            onViewLogs: selected.manifest == null
                ? null
                : () => showPluginLogsDialog(
                    context,
                    pluginId: selected!.manifest!.id,
                  ),
            onRemove: () => _handleRemoveEntry(context, selected!),
            onLogin: () {
              if (cfg == null) return;
              showPluginAuthDialog(
                context,
                integration: cfg,
                plugin: selected!.manifest,
              );
            },
            onLogout: () {
              if (cfg == null) return;
              _handleLogout(context, cfg);
            },
            onRecheck: () {
              final g = context.read<GovernanceBloc>();
              g.add(GovernanceIntegrationsSynced(id: cfg?.id));
              if (cfg != null) {
                g.add(GovernanceIntegrationTested(id: cfg.id));
              }
            },
            onSave: (integration, clearSecrets) {
              _pendingAction = 'integration.save';
              _pendingToastMessage = '已保存设置';
              context.read<GovernanceBloc>().add(
                GovernanceIntegrationSaved(
                  integration: integration,
                  clearSecrets: clearSecrets,
                ),
              );
            },
          ),
        );
      }
    }

    final parsedQuery = parsePluginSearchQuery(_searchQuery);
    final searchItemByEntryId = <String, PluginSearchItem>{
      for (final e in entries)
        e.id: PluginSearchItem(
          id: e.id,
          displayName: e.displayName,
          description: e.description,
          sourceHint: e.sourceHint,
          version: e.version,
          isEnabled: e.isEnabled,
          isLink: e.isLink,
          supportsAuth: e.supportsAuth,
          supportsChannel: e.supportsChannel,
          supportsNotices: e.supportsNotices,
          hasMissingDeps:
              e.manifest?.prerequisiteStatus.any((p) => p.status != 'ok') ==
              true,
        ),
    };
    final searchItems = searchItemByEntryId.values.toList();
    final filtered = entries
        .where(
          (e) =>
              matchesPluginSearchQuery(parsedQuery, searchItemByEntryId[e.id]!),
        )
        .toList();
    final hasAnyEnabled = entries.any((e) => e.isEnabled);
    final countLabel = parsedQuery.hasActiveFilters
        ? '已安装 · ${filtered.length} / ${entries.length}'
        : '已安装 · ${entries.length}';
    final pluginWatches = gov.watches
        .where((w) => w.mode != 'mcp_poll')
        .toList();

    return BlocListener<GovernanceBloc, GovernanceState>(
      listener: (_, next) => _handleGovernanceUpdate(next),
      child: StageScrollBody(
        key: const Key('shell.pluginsStage'),
        controller: widget.scrollController,
        children: [
          // Header: clean title + top-right overflow menu
          Row(
            children: [
              Expanded(
                child: Text(
                  '插件',
                  style: theme.typography.body.lg.copyWith(
                    fontWeight: FontWeight.w600,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
              if (isAdmin)
                FPopoverMenu(
                  menuAnchor: Alignment.topRight,
                  childAnchor: Alignment.bottomRight,
                  spacing: const FPortalSpacing(4),
                  divider: FItemDivider.none,
                  menuBuilder: (menuContext, controller, _) => [
                    FItemGroup(
                      divider: FItemDivider.none,
                      children: [
                        FItem(
                          key: const Key('shell.plugins.menu.install'),
                          prefix: const Icon(
                            FLucideIcons.packagePlus,
                            size: 14,
                          ),
                          title: const Text('从来源安装'),
                          onPress: () {
                            controller.hide();
                            showPluginInstallDialog(context);
                          },
                        ),
                        FItem(
                          key: const Key('shell.plugins.menu.sync'),
                          prefix: const Icon(FLucideIcons.refreshCw, size: 14),
                          title: const Text('同步全部'),
                          onPress: () {
                            controller.hide();
                            _pendingAction = 'integration.sync';
                            _pendingToastMessage = '已同步插件';
                            context.read<GovernanceBloc>().add(
                              const GovernanceIntegrationsSynced(),
                            );
                          },
                        ),
                        if (hasAnyEnabled)
                          FItem(
                            key: const Key('shell.plugins.menu.disableAll'),
                            prefix: const Icon(FLucideIcons.power, size: 14),
                            title: const Text('全部停用'),
                            onPress: () {
                              controller.hide();
                              _handleDisableAll(context, entries);
                            },
                          ),
                      ],
                    ),
                  ],
                  builder: (ctx, controller, _) => AppIconButton(
                    key: const Key('shell.plugins.moreMenu'),
                    semanticLabel: '更多操作',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: controller.toggle,
                    child: const Icon(FLucideIcons.ellipsis, size: 16),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),

          // Toolbar: Installed count pill + GitHub-style search box
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: tokens.softCard,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
                ),
                child: Text(
                  countLabel,
                  style: theme.typography.body.xs.copyWith(
                    fontWeight: FontWeight.w500,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 380),
                    child: StructuredSearchBar(
                      query: _searchQuery,
                      schema: kPluginSearchSchema,
                      facets: buildPluginSearchFacets(searchItems),
                      fieldKey: const Key('shell.plugins.search'),
                      clearButtonKey: const Key('shell.plugins.search.clear'),
                      filterToggleKey: const Key('shell.plugins.filterToggle'),
                      suggestionsKey: const Key('shell.plugins.suggestions'),
                      activeFiltersKey: const Key(
                        'shell.plugins.activeFilters',
                      ),
                      suggestionKeyPrefix: 'shell.plugins.suggestion',
                      chipKeyPrefix: 'shell.plugins.chip',
                      hint: '搜索插件，或输入 status: is:…',
                      onQueryChanged: (q) => setState(() => _searchQuery = q),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          if (_isPluginScopedError(gov)) ...[
            InlineErrorBanner(
              key: const Key('shell.plugins.saveErrorBanner'),
              message: gov.saveError!,
              dismissKey: const Key('shell.plugins.saveErrorBanner.dismiss'),
              onDismiss: () => context.read<GovernanceBloc>().add(
                const GovernanceSaveErrorCleared(),
              ),
            ),
            const SizedBox(height: 12),
          ],

          if (entries.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                color: tokens.softCard,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Column(
                children: [
                  Icon(FLucideIcons.plug, size: 22, color: tokens.textTertiary),
                  const SizedBox(height: 8),
                  Text(
                    '暂无已安装插件',
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '点击右上角「...」菜单从来源安装插件。',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textTertiary,
                    ),
                  ),
                ],
              ),
            )
          else if (filtered.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: tokens.softCard,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Center(
                child: Text(
                  '未找到匹配的插件',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textTertiary,
                  ),
                ),
              ),
            )
          else
            Container(
              decoration: BoxDecoration(
                color: tokens.elevated,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
                border: Border.all(color: tokens.borderSubtle),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (var i = 0; i < filtered.length; i++) ...[
                    if (i > 0) const AppDivider(),
                    _PluginRow(
                      entry: filtered[i],
                      statusHint: _statusHint(filtered[i], tokens),
                      isAdmin: isAdmin,
                      isBusy: gov.isSaving,
                      onTap: () {
                        if (gov.saveError != null) {
                          context.read<GovernanceBloc>().add(
                            const GovernanceSaveErrorCleared(),
                          );
                        }
                        setState(() {
                          _selectedPluginId = filtered[i].id;
                          _enableAfterSave = false;
                        });
                      },
                      onToggle: (v) => _handleToggle(context, filtered[i], v),
                    ),
                  ],
                ],
              ),
            ),

          if (pluginWatches.isNotEmpty || gov.wakeups.isNotEmpty) ...[
            const SizedBox(height: 14),
            WatchesSummaryCard(
              watches: pluginWatches,
              wakeups: gov.wakeups,
              isAdmin: isAdmin,
            ),
          ],
        ],
      ),
    );
  }
}

class _PluginRow extends StatelessWidget {
  final PluginListEntry entry;
  final ({String label, Color color})? statusHint;
  final bool isAdmin;
  final bool isBusy;
  final VoidCallback onTap;
  final ValueChanged<bool> onToggle;

  const _PluginRow({
    required this.entry,
    required this.statusHint,
    required this.isAdmin,
    required this.isBusy,
    required this.onTap,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: Key('shell.plugins.row.${entry.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              SourceAvatarBadge(
                source: entry.sourceHint,
                avatar: entry.displayMeta?.avatar,
                accentColorHex: entry.displayMeta?.accentColor,
                size: 40,
                useNeutralTone: !entry.isEnabled,
                shape: BoxShape.rectangle,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    if (entry.description != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        entry.description!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                    if (entry.version != null || statusHint != null) ...[
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          if (entry.version != null)
                            Text(
                              entry.version!,
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 11.5,
                                color: tokens.textTertiary,
                              ),
                            ),
                          if (entry.version != null && statusHint != null)
                            Text(
                              ' · ',
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 11.5,
                                color: tokens.textTertiary,
                              ),
                            ),
                          if (statusHint != null)
                            Flexible(
                              child: Text(
                                statusHint!.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: statusHint!.color,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Transform.scale(
                scale: 0.68,
                alignment: Alignment.centerRight,
                child: FSwitch(
                  key: Key('shell.plugins.toggle.${entry.id}'),
                  value: entry.isEnabled,
                  onChange: isAdmin && !isBusy ? onToggle : null,
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                FLucideIcons.chevronRight,
                size: 15,
                color: tokens.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
