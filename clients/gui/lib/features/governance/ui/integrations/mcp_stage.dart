import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../state/governance_search_query.dart';
import 'integration_editor_dialog.dart';
import 'mcp_detail_view.dart';
import 'watches_summary_card.dart';

/// Paseo-inspired MCP tools stage: unified grouped card list with search,
/// compact switches, overflow menu for add/sync/disable-all, and in-page detail view.
class McpStage extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;
  final ScrollController scrollController;

  const McpStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.scrollController,
  });

  @override
  State<McpStage> createState() => _McpStageState();
}

class _McpStageState extends State<McpStage> {
  String _searchQuery = '';
  String? _selectedMcpId;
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

  bool _isMcpScopedError(GovernanceState gov) {
    if (gov.saveError == null || !_isIntegrationAction(gov.lastSaveAction)) {
      return false;
    }
    final targetId = gov.lastSaveTargetId;
    if (targetId != null) {
      for (final item in gov.integrations) {
        if (item.id == targetId) {
          return item.isMcp;
        }
      }
    }
    return true;
  }

  void _handleGovernanceUpdate(GovernanceState next) {
    if (next.saveErrorNonce != _lastSeenSaveErrorNonce) {
      _lastSeenSaveErrorNonce = next.saveErrorNonce;
      if (_isMcpScopedError(next)) {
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
              ActionToastScope.maybeOf(context)?.showInfo('已停用全部 MCP 服务');
            }
          });
        }
      } else if (_pendingAction != null && action == _pendingAction) {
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
  void didUpdateWidget(covariant McpStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _handleGovernanceUpdate(widget.gov);
  }

  Future<void> _openAddDialog(BuildContext context) {
    return showIntegrationEditorDialog(context);
  }

  void _handleToggle(
    BuildContext context,
    IntegrationView item,
    bool nextEnabled,
  ) {
    context.read<GovernanceBloc>().add(
      GovernanceIntegrationSaved(
        integration: item.copyWith(enabled: nextEnabled),
      ),
    );
  }

  void _handleDisableAll(BuildContext context, List<IntegrationView> mcps) {
    final govBloc = context.read<GovernanceBloc>();
    var count = 0;
    for (final item in mcps) {
      if (item.enabled) {
        count += 1;
        govBloc.add(
          GovernanceIntegrationSaved(
            integration: item.copyWith(enabled: false),
          ),
        );
      }
    }
    if (count > 0) {
      _pendingDisableAllRemaining = count;
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    IntegrationView item,
  ) async {
    final activeWatchCount = widget.gov.watches
        .where((w) => w.integrationId == item.id && w.status == 'active')
        .length;
    final confirmed = await showConfirmActionDialog(
      context,
      title: '删除 MCP 服务',
      description: activeWatchCount > 0
          ? '「${item.name}」当前关联 $activeWatchCount 个活跃监听，删除后将同时取消这些监听。确认继续？'
          : '确认删除 MCP 服务「${item.name}」？',
      confirmLabel: '删除',
      destructive: true,
      confirmButtonKey: Key('shell.mcps.delete.confirm.${item.id}'),
    );
    if (!confirmed || !context.mounted) return;
    context.read<GovernanceBloc>().add(
      GovernanceIntegrationDeleted(item.id, force: activeWatchCount > 0),
    );
    if (_selectedMcpId == item.id) {
      setState(() => _selectedMcpId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isAdmin = widget.conn.user?.admin == true;
    final gov = widget.gov;
    final mcps = gov.integrations.where((i) => i.isMcp).toList();
    final mcpWatches = gov.watches.where((w) => w.mode == 'mcp_poll').toList();

    if (_selectedMcpId != null) {
      IntegrationView? selected;
      for (final item in mcps) {
        if (item.id == _selectedMcpId) {
          selected = item;
          break;
        }
      }
      if (selected != null) {
        final item = selected;
        final itemWatches = mcpWatches
            .where((w) => w.integrationId == item.id)
            .toList();
        final detailSaveError =
            _isMcpScopedError(gov) && gov.lastSaveTargetId == item.id
            ? gov.saveError
            : null;
        return BlocListener<GovernanceBloc, GovernanceState>(
          listener: (_, next) => _handleGovernanceUpdate(next),
          child: McpDetailView(
            integration: item,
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
            scrollController: widget.scrollController,
            watches: itemWatches,
            onBack: () {
              if (gov.saveError != null) {
                context.read<GovernanceBloc>().add(
                  const GovernanceSaveErrorCleared(),
                );
              }
              setState(() => _selectedMcpId = null);
            },
            onToggleEnabled: (next) => _handleToggle(context, item, next),
            onTest: () => context.read<GovernanceBloc>().add(
              GovernanceIntegrationTested(id: item.id),
            ),
            onRefreshTools: () {
              _pendingAction = 'integration.sync';
              _pendingToastMessage = '已刷新工具列表';
              context.read<GovernanceBloc>().add(
                GovernanceIntegrationsSynced(id: item.id),
              );
            },
            onDelete: () => _confirmDelete(context, item),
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

    final parsedQuery = parseMcpSearchQuery(_searchQuery);
    final filtered = mcps
        .where(
          (item) => matchesMcpSearchQuery(
            parsedQuery,
            item,
            endpointText: formatMcpEndpoint(item),
          ),
        )
        .toList();
    final hasAnyEnabled = mcps.any((m) => m.enabled);
    final countLabel = parsedQuery.hasActiveFilters
        ? '已配置 · ${filtered.length} / ${mcps.length}'
        : '已配置 · ${mcps.length}';

    return BlocListener<GovernanceBloc, GovernanceState>(
      listener: (_, next) => _handleGovernanceUpdate(next),
      child: StageScrollBody(
        key: const Key('shell.mcpsStage'),
        controller: widget.scrollController,
        children: [
          // Header: clean title + top-right overflow menu
          Row(
            children: [
              Expanded(
                child: Text(
                  'MCP 工具',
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
                          key: const Key('shell.mcps.menu.add'),
                          prefix: const Icon(FLucideIcons.plus, size: 14),
                          title: const Text('添加服务'),
                          onPress: () {
                            controller.hide();
                            _openAddDialog(context);
                          },
                        ),
                        FItem(
                          key: const Key('shell.mcps.menu.sync'),
                          prefix: const Icon(FLucideIcons.refreshCw, size: 14),
                          title: const Text('同步全部'),
                          onPress: () {
                            controller.hide();
                            _pendingAction = 'integration.sync';
                            _pendingToastMessage = '已同步 MCP 工具';
                            context.read<GovernanceBloc>().add(
                              const GovernanceIntegrationsSynced(),
                            );
                          },
                        ),
                        if (hasAnyEnabled)
                          FItem(
                            key: const Key('shell.mcps.menu.disableAll'),
                            prefix: const Icon(FLucideIcons.power, size: 14),
                            title: const Text('全部停用'),
                            onPress: () {
                              controller.hide();
                              _handleDisableAll(context, mcps);
                            },
                          ),
                      ],
                    ),
                  ],
                  builder: (ctx, controller, _) => AppIconButton(
                    key: const Key('shell.mcps.moreMenu'),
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

          // Toolbar: Configured count pill + GitHub-style search box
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
                      schema: kMcpSearchSchema,
                      facets: buildMcpSearchFacets(mcps),
                      fieldKey: const Key('shell.mcps.search'),
                      clearButtonKey: const Key('shell.mcps.search.clear'),
                      filterToggleKey: const Key('shell.mcps.filterToggle'),
                      suggestionsKey: const Key('shell.mcps.suggestions'),
                      activeFiltersKey: const Key('shell.mcps.activeFilters'),
                      suggestionKeyPrefix: 'shell.mcps.suggestion',
                      chipKeyPrefix: 'shell.mcps.chip',
                      hint: '搜索服务，或输入 status: transport:…',
                      onQueryChanged: (q) => setState(() => _searchQuery = q),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          if (_isMcpScopedError(gov)) ...[
            InlineErrorBanner(
              key: const Key('shell.mcps.saveErrorBanner'),
              message: gov.saveError!,
              dismissKey: const Key('shell.mcps.saveErrorBanner.dismiss'),
              onDismiss: () => context.read<GovernanceBloc>().add(
                const GovernanceSaveErrorCleared(),
              ),
            ),
            const SizedBox(height: 12),
          ],

          if (mcps.isEmpty)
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
                  Icon(
                    FLucideIcons.globe,
                    size: 22,
                    color: tokens.textTertiary,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '暂无 MCP 服务',
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '点击右上角「...」菜单添加服务。',
                    textAlign: TextAlign.center,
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
                  '未找到匹配的 MCP 服务',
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
                    _McpRow(
                      item: filtered[i],
                      isAdmin: isAdmin,
                      isBusy: gov.isSaving,
                      onTap: () {
                        if (gov.saveError != null) {
                          context.read<GovernanceBloc>().add(
                            const GovernanceSaveErrorCleared(),
                          );
                        }
                        setState(() => _selectedMcpId = filtered[i].id);
                      },
                      onToggle: (v) => _handleToggle(context, filtered[i], v),
                    ),
                  ],
                ],
              ),
            ),

          if (mcpWatches.isNotEmpty) ...[
            const SizedBox(height: 14),
            WatchesSummaryCard(watches: mcpWatches, isAdmin: isAdmin),
          ],
        ],
      ),
    );
  }
}

class _McpRow extends StatelessWidget {
  final IntegrationView item;
  final bool isAdmin;
  final bool isBusy;
  final VoidCallback onTap;
  final ValueChanged<bool> onToggle;

  const _McpRow({
    required this.item,
    required this.isAdmin,
    required this.isBusy,
    required this.onTap,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final endpoint = formatMcpEndpoint(item);
    final toolCount = item.status.toolCount ?? item.status.tools.length;
    final hasError = item.enabled && item.status.state == 'error';

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: Key('shell.mcps.row.${item.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: tokens.softCard,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                ),
                alignment: Alignment.center,
                child: Icon(
                  mcpTransportIcon(item),
                  size: 18,
                  color: item.enabled
                      ? tokens.textPrimary
                      : tokens.textTertiary,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    if (endpoint.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        endpoint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontFamily: 'monospace',
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Text(
                          '${mcpAccessLabel(item)} · $toolCount 个工具',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11.5,
                            color: tokens.textTertiary,
                          ),
                        ),
                        if (hasError) ...[
                          Text(
                            ' · ',
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11.5,
                              color: tokens.textTertiary,
                            ),
                          ),
                          Flexible(
                            child: Text(
                              '连接异常',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                                color: tokens.dangerText,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Transform.scale(
                scale: 0.68,
                alignment: Alignment.centerRight,
                child: FSwitch(
                  key: Key('shell.mcps.toggle.${item.id}'),
                  value: item.enabled,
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
