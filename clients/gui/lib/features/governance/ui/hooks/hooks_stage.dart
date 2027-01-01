import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/collapsible_command_preview.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../state/governance_search_query.dart';
import 'hook_editor_dialog.dart';
import 'hook_test_result_panel.dart';
import '../../../../core/platform/system_fonts.dart';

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
  static const _requiredSlices = {
    GovernanceSlice.hooks,
    GovernanceSlice.hookRuns,
  };
  String _searchQuery = '';
  String? _testedHookId;
  GovernanceBloc? _govBloc;
  bool _slicesActivated = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bloc = context.read<GovernanceBloc?>();
    _govBloc = bloc;
    if (!_slicesActivated && bloc != null) {
      _slicesActivated = true;
      bloc.add(const GovernanceSlicesActivated(_requiredSlices));
    }
  }

  @override
  void dispose() {
    final bloc = _govBloc;
    if (_slicesActivated && bloc != null && !bloc.isClosed) {
      bloc.add(const GovernanceSlicesDeactivated(_requiredSlices));
    }
    super.dispose();
  }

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
                      style: buildMonoTextStyle(
                        base: innerCtx.theme.typography.body.xs,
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
    final isSaving = widget.gov.isSaving;
    final hooksSupported = widget.gov.hooksSupported;
    final parsedQuery = parseHookSearchQuery(_searchQuery);
    final hooks = widget.gov.hooks;
    final filtered = hooks
        .where((h) => matchesHookSearchQuery(parsedQuery, h))
        .toList();
    final activeTestingHookId =
        _testedHookId != null && widget.gov.testingHookId == _testedHookId
        ? _testedHookId
        : null;
    final rawTestResult = widget.gov.lastHookTestResult;
    final matchedTestResult =
        rawTestResult != null &&
            _testedHookId != null &&
            rawTestResult.hookId == _testedHookId
        ? rawTestResult
        : null;
    final matchedTestHookId = matchedTestResult?.hookId;
    final runs = widget.gov.hookRuns;
    final filteredRuns = runs
        .where((r) => matchesHookRunSearchQuery(parsedQuery, r))
        .toList();
    final countLabel = parsedQuery.hasActiveFilters
        ? '已配置 · ${filtered.length} / ${hooks.length}'
        : '已配置 · ${hooks.length}';
    final runsHeading = parsedQuery.hasActiveFilters
        ? '最近执行记录（${filteredRuns.length} / ${runs.length}）'
        : '最近执行记录（${runs.length}）';

    return StageScrollBody(
      scrollKey: const Key('shell.hooksStage'),
      controller: widget.scrollController,
      children: [
        StageHeader(
          title: lifecycleHooksLabel,
          itemCount: hooks.length,
          subtitle: '配置工作区默认生命周期规则（全局或项目默认），在计划验收通过或取消后自动执行清理脚本。',
          statusIndicator: isSaving
              ? const StageSavingIndicator(
                  key: Key('shell.hooks.savingIndicator'),
                )
              : null,
          primaryAction: isAdmin && hooksSupported
              ? StageHeaderAction(
                  key: const Key('shell.hooks.createButton'),
                  label: '新建$hookTabLabel',
                  onPress: isSaving ? null : () => _openEditor(),
                )
              : null,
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
        LayoutBuilder(
          builder: (context, constraints) {
            final effectiveWidth = constraints.hasBoundedWidth
                ? constraints.maxWidth
                : MediaQuery.sizeOf(context).width;
            final compactToolbar = effectiveWidth < 520;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.softCard,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusLg,
                    ),
                  ),
                  child: Text(
                    countLabel,
                    key: const Key('shell.hooks.countPill'),
                    style: theme.typography.body.xs.copyWith(
                      fontWeight: FontWeight.w500,
                      color: tokens.textPrimary,
                    ),
                  ),
                ),
                SizedBox(width: compactToolbar ? 8 : 12),
                Expanded(
                  child: StructuredSearchBar(
                    query: _searchQuery,
                    schema: kHookSearchSchema,
                    facets: buildHookSearchFacets(hooks, runs),
                    fieldKey: const Key('shell.hooks.search'),
                    clearButtonKey: const Key('shell.hooks.search.clear'),
                    filterToggleKey: const Key('shell.hooks.filterToggle'),
                    suggestionsKey: const Key('shell.hooks.suggestions'),
                    activeFiltersKey: const Key('shell.hooks.activeFilters'),
                    suggestionKeyPrefix: 'shell.hooks.suggestion',
                    chipKeyPrefix: 'shell.hooks.chip',
                    hint: compactToolbar
                        ? '搜索$hookTabLabel…'
                        : '搜索$hookTabLabel或执行记录，或输入 scope: status: plan:…',
                    onQueryChanged: (q) => setState(() => _searchQuery = q),
                  ),
                ),
                const SizedBox(width: 8),
                if (compactToolbar)
                  AppIconButton(
                    key: const Key('shell.hooks.refreshRuns'),
                    semanticLabel: '刷新运行记录',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: () => context.read<GovernanceBloc>().add(
                      const GovernanceHookRunsRequested(),
                    ),
                    child: const Icon(FLucideIcons.refreshCw, size: 14),
                  )
                else
                  FButton(
                    key: const Key('shell.hooks.refreshRuns'),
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
            );
          },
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
        AsyncSliceSection<List<HookConfigView>>(
          slice: widget.gov.hooksSlice,
          isEmpty: (items) => items.isEmpty,
          errorTitle: '加载$hookTabLabel失败',
          staleErrorTitle: '$hookTabLabel刷新失败',
          errorCardKey: const Key('shell.hooks.loadError'),
          retryButtonKey: const Key('shell.hooks.retry'),
          staleBannerKey: const Key('shell.hooks.staleError'),
          onRetry: () => context.read<GovernanceBloc>().add(
            const GovernanceHooksReloadRequested(),
          ),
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
          contentBuilder: (_, _) => filtered.isEmpty
              ? StageEmptyCard(
                  cardKey: const Key('shell.hooks.emptyFiltered'),
                  icon: FLucideIcons.webhook,
                  title: '没有匹配的$hookTabLabel配置',
                  description: '当前筛选条件下未找到匹配的$hookTabLabel规则，可清除筛选条件后重试。',
                  liveStatus: true,
                  action: FButton(
                    key: const Key('shell.hooks.clearFilters'),
                    variant: FButtonVariant.outline,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => setState(() => _searchQuery = ''),
                    child: const Text('清除筛选'),
                  ),
                )
              : Column(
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
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusMd,
                            ),
                            border: Border.all(color: tokens.borderSubtle),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CompactActionCluster(
                                collapseBelowWidth: 480,
                                overflowButtonKey: Key(
                                  'shell.hooks.card.${hook.id}.moreMenu',
                                ),
                                leading: Wrap(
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
                                primaryAction: isAdmin
                                    ? CompactActionItem(
                                        key: Key(
                                          'shell.hooks.card.${hook.id}.test',
                                        ),
                                        label:
                                            widget.gov.testingHookId == hook.id
                                            ? '测试中…'
                                            : '测试',
                                        onPress:
                                            widget.gov.testingHookId != null
                                            ? null
                                            : () {
                                                setState(
                                                  () => _testedHookId = hook.id,
                                                );
                                                context
                                                    .read<GovernanceBloc>()
                                                    .add(
                                                      GovernanceHookTested(
                                                        id: hook.id,
                                                      ),
                                                    );
                                              },
                                      )
                                    : null,
                                secondaryActions: isAdmin
                                    ? [
                                        CompactActionItem(
                                          key: Key(
                                            'shell.hooks.card.${hook.id}.toggle',
                                          ),
                                          label: hook.enabled ? '停用' : '启用',
                                          icon: hook.enabled
                                              ? FLucideIcons.circlePause
                                              : FLucideIcons.circlePlay,
                                          onPress: isSaving
                                              ? null
                                              : () => context
                                                    .read<GovernanceBloc>()
                                                    .add(
                                                      GovernanceHookSaved(
                                                        hook: hook.copyWith(
                                                          enabled:
                                                              !hook.enabled,
                                                        ),
                                                      ),
                                                    ),
                                        ),
                                        CompactActionItem(
                                          key: Key(
                                            'shell.hooks.card.${hook.id}.edit',
                                          ),
                                          label: '编辑',
                                          icon: FLucideIcons.pencil,
                                          onPress: isSaving
                                              ? null
                                              : () => _openEditor(hook),
                                        ),
                                        CompactActionItem(
                                          key: Key(
                                            'shell.hooks.card.${hook.id}.delete',
                                          ),
                                          label: '删除',
                                          icon: FLucideIcons.trash2,
                                          destructive: true,
                                          onPress: isSaving
                                              ? null
                                              : () => _confirmDelete(hook),
                                        ),
                                      ]
                                    : const [],
                              ),
                              const SizedBox(height: 8),
                              CollapsibleCommandPreview(
                                command: hook.action.command,
                                backgroundColor: tokens.sidebar,
                                toggleKey: Key(
                                  'shell.hooks.card.${hook.id}.commandToggle',
                                ),
                              ),
                              if (activeTestingHookId == hook.id) ...[
                                const SizedBox(height: 8),
                                buildHookTestingIndicator(
                                  context,
                                  key: Key(
                                    'shell.hooks.card.${hook.id}.testing',
                                  ),
                                  dimension: 13,
                                ),
                              ] else if (matchedTestResult != null &&
                                  matchedTestHookId == hook.id) ...[
                                const SizedBox(height: 8),
                                HookTestResultPanel(
                                  key: Key(
                                    'shell.hooks.card.${hook.id}.testResult',
                                  ),
                                  result: matchedTestResult,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 20),
        Text(
          runsHeading,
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
        else if (filteredRuns.isEmpty)
          StageEmptyCard(
            cardKey: const Key('shell.hooks.runs.emptyFiltered'),
            icon: FLucideIcons.webhook,
            title: '没有匹配的执行记录',
            description: '当前筛选条件下未找到匹配的$hookTabLabel执行记录，可清除筛选条件后重试。',
            liveStatus: true,
            action: FButton(
              key: const Key('shell.hooks.runs.clearFilters'),
              variant: FButtonVariant.outline,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: () => setState(() => _searchQuery = ''),
              child: const Text('清除筛选'),
            ),
          )
        else
          for (final run in filteredRuns)
            _buildHookRunRow(
              context,
              run: run,
              isAdmin: isAdmin,
              isSaving: isSaving,
              theme: theme,
              tokens: tokens,
            ),
      ],
    );
  }

  Widget _buildHookRunRow(
    BuildContext context, {
    required HookRunView run,
    required bool isAdmin,
    required bool isSaving,
    required FThemeData theme,
    required AppVisualTokens tokens,
  }) {
    final runActions = <CompactActionItem>[
      if (run.logPath != null)
        CompactActionItem(
          key: Key('shell.hooks.run.${run.id}.log'),
          label: '日志',
          icon: FLucideIcons.fileText,
          onPress: () => _showLog(run),
        ),
      if (run.canRetry && isAdmin)
        CompactActionItem(
          key: Key('shell.hooks.run.${run.id}.retry'),
          label: '重试',
          icon: FLucideIcons.rotateCcw,
          onPress: isSaving
              ? null
              : () => context.read<GovernanceBloc>().add(
                  GovernanceHookRunRetried(run.id),
                ),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        key: Key('shell.hooks.run.${run.id}'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: tokens.panel,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          border: Border.all(color: tokens.borderSubtle),
        ),
        child: CompactActionCluster(
          collapseBelowWidth: 420,
          overflowButtonKey: Key('shell.hooks.run.${run.id}.moreMenu'),
          leading: Row(
            children: [
              FBadge(
                variant: run.status == 'failed' || run.status == 'timed_out'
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
            ],
          ),
          primaryAction: runActions.isNotEmpty ? runActions.first : null,
          secondaryActions: runActions.length > 1
              ? runActions.sublist(1)
              : const [],
        ),
      ),
    );
  }
}
