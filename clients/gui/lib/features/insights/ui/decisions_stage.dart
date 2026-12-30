import 'dart:math' as math;

import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/ui_labels.dart';
import '../../connect/state/connection_bloc.dart';
import '../../governance/state/governance_bloc.dart';
import '../state/insights_bloc.dart';
import '../state/memory_search_query.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/async_state_widgets.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/semantic_heading.dart';
import '../../../core/widgets/stage_scaffold.dart';
import '../../../core/widgets/structured_search_bar.dart';
import 'memory_editor_dialog.dart';
import '../../../core/platform/system_fonts.dart';

/// Unified 记忆 (Layered Memory + legacy Decision Log) management stage.
class DecisionsStage extends StatefulWidget {
  const DecisionsStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.insights,
    required this.scrollController,
  });

  final HubConnectionState conn;
  final GovernanceState gov;
  final InsightsState insights;
  final ScrollController scrollController;

  @override
  State<DecisionsStage> createState() => _DecisionsStageState();
}

class _DecisionsStageState extends State<DecisionsStage> {
  // List filter query
  String _searchQuery = '';
  final Set<int> _expandedContentIds = {};
  InsightsBloc? _insightsBloc;
  bool _activated = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bloc = context.read<InsightsBloc>();
    _insightsBloc = bloc;
    if (!_activated) {
      _activated = true;
      bloc.add(const InsightsDecisionsStageActivated());
    }
  }

  @override
  void dispose() {
    final bloc = _insightsBloc;
    if (bloc != null && !bloc.isClosed) {
      bloc.add(const InsightsDecisionsStageDeactivated());
    }
    super.dispose();
  }

  void _onSearchQueryChanged(String q) {
    setState(() => _searchQuery = q);
    final parsed = parseMemorySearchQuery(q);
    context.read<InsightsBloc>().add(
      InsightsMemorySearchChanged(extractMemoryFreeTextTerms(parsed)),
    );
  }

  bool _sameTermList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> _openMemoryEditor([MemoryEntryView? memory]) {
    return showMemoryEditorDialog(
      context,
      memory: memory,
      projects: widget.gov.projects,
      roles: widget.gov.roles,
      profiles: widget.gov.profiles,
    );
  }

  Future<void> _confirmDeleteMemory(MemoryEntryView m) async {
    final bloc = context.read<InsightsBloc>();
    final confirmed = await showConfirmActionDialog(
      context,
      title: '删除记忆「${m.key}」？',
      description: '作用域 ${m.scopeTag} · ${m.abstractText}\n删除后将不再注入任何会话。',
      confirmLabel: '确认删除',
      destructive: true,
    );
    if (!confirmed) return;
    bloc.add(InsightsMemoryDeleted(m.id));
  }

  Future<void> _openPromoteDialog(MemoryEntryView m) async {
    final bloc = context.read<InsightsBloc>();
    bloc.add(const InsightsMemorySaveErrorCleared());
    await showFDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext, style, animation) => BlocProvider.value(
        value: bloc,
        child: Semantics(
          role: SemanticsRole.dialog,
          container: true,
          explicitChildNodes: true,
          scopesRoute: true,
          namesRoute: true,
          label: '提炼为长期确认记忆',
          child: FDialog(
            style: style,
            animation: animation,
            constraints: responsiveDialogConstraints(
              dialogContext,
              minWidth: 340,
              maxWidth: 500,
              maxHeight: 640,
            ),
            builder: (_, _) => _PromoteMemoryDialogShell(
              memory: m,
              projects: widget.gov.projects,
              roles: widget.gov.roles,
              profiles: widget.gov.profiles,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openLegacyDecisionEditor(DecisionLogEntryView entry) async {
    final insightsBloc = context.read<InsightsBloc>();
    insightsBloc.add(const InsightsSaveErrorCleared());
    final availableScopes = <String>{
      for (final p in widget.gov.projects) p.name,
      for (final d in widget.insights.decisionLog)
        if (d.scope != null && d.scope!.trim().isNotEmpty) d.scope!.trim(),
      if (entry.scope != null && entry.scope!.trim().isNotEmpty)
        entry.scope!.trim(),
    }.toList()..sort();

    await showFDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx, style, animation) => BlocProvider.value(
        value: insightsBloc,
        child: Semantics(
          role: SemanticsRole.dialog,
          container: true,
          explicitChildNodes: true,
          scopesRoute: true,
          namesRoute: true,
          label: '编辑历史定论 #${entry.id}',
          child: FDialog(
            style: style,
            animation: animation,
            constraints: responsiveDialogConstraints(
              dialogCtx,
              minWidth: 420,
              maxWidth: 560,
            ),
            builder: (_, _) => _LegacyDecisionEditorDialogShell(
              entry: entry,
              availableScopes: availableScopes,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmDeleteLegacy(DecisionLogEntryView entry) async {
    final bloc = context.read<InsightsBloc>();
    final confirmed = await showConfirmActionDialog(
      context,
      title: '删除历史定论「${entry.topic}」？',
      description: '删除后该定论将不再对后续任务生效。',
      confirmLabel: '确认删除',
      destructive: true,
    );
    if (!confirmed) return;
    bloc.add(InsightsDecisionDeleted(entry.id));
  }

  String _scopeLabel(String scopeKind, [String scopeId = '']) =>
      formatMemoryScopeTag(scopeKind, scopeId);

  @override
  Widget build(BuildContext context) {
    final conn = widget.conn;
    final insights = widget.insights;
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isAdmin = conn.user?.admin == true;

    final pendingPromotions = insights.memories
        .where((m) => m.hasPendingPromotion)
        .toList();

    final parsedQuery = parseMemorySearchQuery(_searchQuery);
    final freeTextTerms = extractMemoryFreeTextTerms(parsedQuery);
    final List<MemoryEntryView> visibleMemories;
    if (freeTextTerms.isEmpty) {
      visibleMemories = insights.memories
          .where(
            (m) => matchesMemoryEntry(
              parsedQuery,
              m,
              hydratedContent: insights.resolvedMemoryContent(m),
            ),
          )
          .toList();
    } else {
      final seenIds = <int>{};
      final combined = <MemoryEntryView>[];
      final serverResults =
          _sameTermList(insights.memorySearchTerms, freeTextTerms)
          ? insights.memorySearchResults
          : null;
      if (serverResults != null) {
        for (final m in serverResults) {
          if (seenIds.contains(m.id)) continue;
          if (matchesMemoryQualifiers(
            parsedQuery,
            m,
            hydratedContent: insights.resolvedMemoryContent(m),
          )) {
            seenIds.add(m.id);
            combined.add(m);
          }
        }
      }
      for (final m in insights.memories) {
        if (seenIds.contains(m.id)) continue;
        if (matchesMemoryEntry(
          parsedQuery,
          m,
          hydratedContent: insights.resolvedMemoryContent(m),
        )) {
          seenIds.add(m.id);
          combined.add(m);
        }
      }
      visibleMemories = combined;
    }
    final visibleLegacy = insights.decisionLog
        .where((d) => matchesLegacyDecision(parsedQuery, d))
        .toList();

    return StageScrollBody(
      scrollKey: const Key('shell.decisionsStage'),
      controller: widget.scrollController,
      children: [
        // Stage header: the list is the page, the editor is on demand.
        StageHeader(
          title: '记忆',
          subtitle: memoryScopePriorityHint,
          statusIndicator: insights.isSaving
              ? const StageSavingIndicator(
                  key: Key('shell.decisions.savingIndicator'),
                )
              : null,
          primaryAction: isAdmin
              ? StageHeaderAction(
                  key: const Key('shell.memories.openEditorButton'),
                  label: '新建记忆',
                  onPress: insights.isSaving ? null : _openMemoryEditor,
                )
              : null,
        ),
        const SizedBox(height: 14),

        if (!isAdmin)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: StageReadOnlyBanner(message: '当前为只读视图（仅管理员可新增、编辑、提炼或删除记忆）'),
          ),

        // Pending promotion candidates from Plans / Agent notes
        if (pendingPromotions.isNotEmpty) ...[
          Container(
            key: const Key('shell.memories.pendingPromotions'),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: tokens.softCard,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      FLucideIcons.brain,
                      size: 15,
                      color: theme.colors.primary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '待确认提炼建议 (${pendingPromotions.length})',
                        style: theme.typography.body.sm.copyWith(
                          fontWeight: FontWeight.w600,
                          color: theme.colors.foreground,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final m in pendingPromotions) ...[
                  () {
                    final prop = m.promotionProposal!;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: tokens.card,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusSm,
                          ),
                          border: Border.all(color: tokens.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                FBadge(
                                  variant: FBadgeVariant.outline,
                                  child: Text(m.scopeTag),
                                ),
                                const Icon(FLucideIcons.arrowRight, size: 12),
                                FBadge(
                                  variant: FBadgeVariant.secondary,
                                  child: Text('${prop.targetScopeTag}（长期规则）'),
                                ),
                                Text(
                                  prop.key,
                                  style: buildMonoTextStyle(
                                    base: theme.typography.body.xs,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              prop.abstractText,
                              style: theme.typography.body.sm.copyWith(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            if (prop.reason != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                '原因：${prop.reason}',
                                style: theme.typography.body.xs.copyWith(
                                  color: theme.colors.mutedForeground,
                                ),
                              ),
                            ],
                            if (isAdmin) ...[
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  FButton(
                                    key: Key(
                                      'shell.memories.dismissPromotion.${m.id}',
                                    ),
                                    variant: FButtonVariant.ghost,
                                    size: FButtonSizeVariant.xs,
                                    mainAxisSize: MainAxisSize.min,
                                    onPress: insights.isSaving
                                        ? null
                                        : () => context.read<InsightsBloc>().add(
                                            InsightsMemoryPromotionDismissed(
                                              m.id,
                                            ),
                                          ),
                                    child: const Text('忽略'),
                                  ),
                                  const SizedBox(width: 6),
                                  FButton(
                                    key: Key('shell.memories.promote.${m.id}'),
                                    size: FButtonSizeVariant.xs,
                                    mainAxisSize: MainAxisSize.min,
                                    onPress: insights.isSaving
                                        ? null
                                        : () =>
                                              context.read<InsightsBloc>().add(
                                                InsightsMemoryPromoted(
                                                  id: m.id,
                                                ),
                                              ),
                                    child: const Text('确认提炼'),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  }(),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        // Unified GitHub Issues-style search and qualifier filter bar.
        StructuredSearchBar(
          query: _searchQuery,
          schema: kMemorySearchSchema,
          facets: buildMemorySearchFacets(
            insights.memories,
            insights.decisionLog,
          ),
          fieldKey: const Key('shell.memories.searchField'),
          clearButtonKey: const Key('shell.memories.searchField.clear'),
          filterToggleKey: const Key('shell.memories.filterToggle'),
          suggestionsKey: const Key('shell.memories.suggestions'),
          activeFiltersKey: const Key('shell.memories.activeFilters'),
          suggestionKeyPrefix: 'shell.memories.suggestion',
          chipKeyPrefix: 'shell.memories.chip',
          hint: '搜索记忆，或输入 scope: trust: is:archived…',
          onQueryChanged: _onSearchQueryChanged,
        ),
        const SizedBox(height: 12),

        if ((insights.isLoading || insights.isDecisionsLoading) &&
            insights.memories.isEmpty &&
            insights.decisionLog.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: AsyncLoadingIndicator(label: '正在加载记忆与定论…')),
          )
        else if (insights.loadError != null &&
            insights.memories.isEmpty &&
            insights.decisionLog.isEmpty)
          AsyncErrorCard(
            key: const Key('shell.memories.loadError'),
            title: '加载记忆与定论失败',
            message: insights.loadError!,
            retryLabel: '重试',
            retryButtonKey: const Key('shell.memories.retry'),
            onRetry: () => context.read<InsightsBloc>().add(
              const InsightsRefreshRequested(),
            ),
          )
        else ...[
          if (insights.loadError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: AsyncErrorCard(
                key: const Key('shell.memories.loadError'),
                title: '加载记忆与定论失败',
                message: insights.loadError!,
                inlineAction: true,
                retryLabel: '重试',
                retryButtonKey: const Key('shell.memories.retry'),
                onRetry: () => context.read<InsightsBloc>().add(
                  const InsightsRefreshRequested(),
                ),
              ),
            ),
          if (insights.isSearchingMemories &&
              freeTextTerms.isNotEmpty &&
              visibleMemories.isEmpty &&
              visibleLegacy.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: AsyncLoadingIndicator(label: '正在搜索记忆…')),
            )
          else if (visibleMemories.isEmpty && visibleLegacy.isEmpty)
            parsedQuery.hasActiveFilters
                ? StageEmptyCard(
                    icon: FLucideIcons.brain,
                    title: '没有匹配的记忆记录',
                    description: '当前筛选条件下未找到匹配的记忆或定论，可清除筛选条件后重试。',
                    liveStatus: true,
                    action: FButton(
                      key: const Key('shell.memories.clearFilters'),
                      variant: FButtonVariant.outline,
                      size: FButtonSizeVariant.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => _onSearchQueryChanged(''),
                      child: const Text('清除筛选'),
                    ),
                  )
                : StageEmptyCard.roleAware(
                    icon: FLucideIcons.brain,
                    title: '当前暂无记忆或定论',
                    isAdmin: isAdmin,
                    adminDescription:
                        '可将跨任务规范、验证设备偏好或工作流约定记录于此；计划执行中的阶段性共识也会在结项时供你提炼留存。',
                    readOnlyDescription: '暂未记录记忆或定论；请联系管理员添加跨任务规范或提炼阶段性共识。',
                    adminAction: FButton(
                      key: const Key('shell.memories.emptyCreateButton'),
                      variant: FButtonVariant.outline,
                      size: FButtonSizeVariant.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPress: insights.isSaving ? null : _openMemoryEditor,
                      child: const Text('+ 新建记忆'),
                    ),
                  )
          else ...[
            for (final m in visibleMemories)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: FCard(
                  key: Key('shell.memories.item.${m.id}'),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                m.key,
                                style: buildMonoTextStyle(
                                  base: theme.typography.body.sm,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (isAdmin) ...[
                              FButton(
                                key: Key('shell.memories.edit.${m.id}'),
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPress: insights.isSaving
                                    ? null
                                    : () => _openMemoryEditor(m),
                                child: const Text('编辑'),
                              ),
                              FPopoverMenu(
                                menuAnchor: Alignment.topRight,
                                childAnchor: Alignment.bottomRight,
                                spacing: const FPortalSpacing(4),
                                divider: FItemDivider.none,
                                menuBuilder: (menuContext, controller, _) => [
                                  FItemGroup(
                                    divider: FItemDivider.none,
                                    children: [
                                      if (m.status != 'promoted' &&
                                          (m.scopeKind == 'plan' ||
                                              m.isShort ||
                                              !m.isConfirmed))
                                        FItem(
                                          key: Key(
                                            'shell.memories.openPromote.${m.id}',
                                          ),
                                          prefix: const Icon(
                                            FLucideIcons.brain,
                                            size: 14,
                                          ),
                                          title: const Text('提炼为长期'),
                                          onPress: insights.isSaving
                                              ? null
                                              : () {
                                                  controller.hide();
                                                  _openPromoteDialog(m);
                                                },
                                        ),
                                      FItem(
                                        key: Key(
                                          'shell.memories.delete.${m.id}',
                                        ),
                                        variant: FItemVariant.destructive,
                                        prefix: const Icon(
                                          FLucideIcons.trash2,
                                          size: 14,
                                        ),
                                        title: const Text('删除'),
                                        onPress: insights.isSaving
                                            ? null
                                            : () {
                                                controller.hide();
                                                _confirmDeleteMemory(m);
                                              },
                                      ),
                                    ],
                                  ),
                                ],
                                builder: (context, controller, _) =>
                                    AppIconButton(
                                      key: Key(
                                        'shell.memories.moreMenu.${m.id}',
                                      ),
                                      semanticLabel: '更多操作',
                                      variant: FButtonVariant.ghost,
                                      size: FButtonSizeVariant.xs,
                                      onPress: insights.isSaving
                                          ? null
                                          : controller.toggle,
                                      child: const Icon(
                                        FLucideIcons.ellipsis,
                                        size: 15,
                                      ),
                                    ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(m.abstractText, style: theme.typography.body.sm),
                        if (m.hasContent) ...[
                          const SizedBox(height: 6),
                          AnimatedDisclosure(
                            key: ValueKey('memory-content-${m.id}'),
                            expanded: _expandedContentIds.contains(m.id),
                            builder: (_) {
                              final detailContent = insights
                                  .resolvedMemoryContent(m);
                              final isDetailLoading = insights
                                  .loadingMemoryDetailIds
                                  .contains(m.id);
                              final detailError =
                                  insights.memoryDetailErrors[m.id];
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: tokens.hover,
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusXs,
                                    ),
                                  ),
                                  child: isDetailLoading
                                      ? const AsyncLoadingIndicator(
                                          label: '正在加载详细内容…',
                                        )
                                      : detailError != null
                                      ? Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                detailError,
                                                style: theme.typography.body.xs
                                                    .copyWith(
                                                      color: tokens.dangerText,
                                                    ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            FButton(
                                              key: Key(
                                                'shell.memories.retryDetail.${m.id}',
                                              ),
                                              variant: FButtonVariant.outline,
                                              size: FButtonSizeVariant.xs,
                                              mainAxisSize: MainAxisSize.min,
                                              onPress: () => context
                                                  .read<InsightsBloc>()
                                                  .add(
                                                    InsightsMemoryDetailRequested(
                                                      m.id,
                                                    ),
                                                  ),
                                              child: const Text('重试'),
                                            ),
                                          ],
                                        )
                                      : Text(
                                          detailContent ?? '',
                                          style: theme.typography.body.xs
                                              .copyWith(height: 1.45),
                                        ),
                                ),
                              );
                            },
                          ),
                          FocusableInteractiveControl(
                            key: Key('shell.memories.contentToggle.${m.id}'),
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusXs,
                            ),
                            expanded: _expandedContentIds.contains(m.id),
                            onTap: () {
                              final wasExpanded = _expandedContentIds.contains(
                                m.id,
                              );
                              setState(() {
                                if (wasExpanded) {
                                  _expandedContentIds.remove(m.id);
                                } else {
                                  _expandedContentIds.add(m.id);
                                }
                              });
                              if (!wasExpanded &&
                                  !insights.isMemoryDetailLoaded(m)) {
                                context.read<InsightsBloc>().add(
                                  InsightsMemoryDetailRequested(m.id),
                                );
                              }
                            },
                            child: Text(
                              _expandedContentIds.contains(m.id)
                                  ? '收起细节'
                                  : '查看详细内容…',
                              style: theme.typography.body.xs.copyWith(
                                color: theme.colors.primary,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        // Scope/trust/status tags share the footer line with
                        // provenance so the key + abstract own the card body.
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            FBadge(
                              variant: FBadgeVariant.secondary,
                              child: Text(
                                '${_scopeLabel(m.scopeKind, m.scopeId)} · ${m.isShort ? "短期" : "长期"}',
                              ),
                            ),
                            FBadge(
                              variant: m.isConfirmed
                                  ? FBadgeVariant.secondary
                                  : FBadgeVariant.outline,
                              child: Text(m.isConfirmed ? '人工确认' : 'Agent 笔记'),
                            ),
                            if (m.status != 'active')
                              FBadge(
                                variant: FBadgeVariant.outline,
                                child: Text(switch (m.status) {
                                  'archived' => '已归档',
                                  'promoted' => '已提炼',
                                  'superseded' => '已覆盖',
                                  _ => m.status,
                                }),
                              ),
                            Text(
                              '来源 ${memorySourceKindLabel(m.sourceKind)} · @${m.createdBy}${m.updatedAt > 0 ? ' · ${formatTimestampShort(m.updatedAt, dateOnly: true)}' : ''}',
                              style: theme.typography.body.xs.copyWith(
                                color: theme.colors.mutedForeground,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Legacy decision_log records (projected into confirmed memory until edited/retired)
            for (final entry in visibleLegacy)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: FCard(
                  key: Key('shell.decisions.item.${entry.id}'),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            FBadge(
                              variant: entry.kind == 'wont_do'
                                  ? FBadgeVariant.destructive
                                  : FBadgeVariant.secondary,
                              child: Text(decisionKindLabel(entry.kind)),
                            ),
                            const SizedBox(width: 6),
                            FBadge(
                              variant: FBadgeVariant.outline,
                              child: const Text('历史定论'),
                            ),
                            if (entry.scope != null &&
                                entry.scope!.trim().isNotEmpty) ...[
                              const SizedBox(width: 6),
                              FBadge(
                                variant: FBadgeVariant.outline,
                                child: Text(entry.scope!.trim()),
                              ),
                            ],
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                entry.topic,
                                style: theme.typography.body.sm.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (entry.ticketId != null &&
                                entry.ticketId!.trim().isNotEmpty) ...[
                              FButton(
                                key: Key('shell.decisions.ticket.${entry.id}'),
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPress: () => openTicketInRightPanel(
                                  context,
                                  entry.ticketId!,
                                ),
                                child: Text('${entry.ticketId} →'),
                              ),
                              const SizedBox(width: 4),
                            ],
                            if (isAdmin) ...[
                              FButton(
                                key: Key('shell.decisions.edit.${entry.id}'),
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPress: insights.isSaving
                                    ? null
                                    : () => _openLegacyDecisionEditor(entry),
                                child: const Text('编辑'),
                              ),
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
                                        key: Key(
                                          'shell.decisions.delete.${entry.id}',
                                        ),
                                        variant: FItemVariant.destructive,
                                        prefix: const Icon(
                                          FLucideIcons.trash2,
                                          size: 14,
                                        ),
                                        title: const Text('删除'),
                                        onPress: insights.isSaving
                                            ? null
                                            : () {
                                                controller.hide();
                                                _confirmDeleteLegacy(entry);
                                              },
                                      ),
                                    ],
                                  ),
                                ],
                                builder: (context, controller, _) =>
                                    AppIconButton(
                                      key: Key(
                                        'shell.decisions.moreMenu.${entry.id}',
                                      ),
                                      semanticLabel: '更多操作',
                                      variant: FButtonVariant.ghost,
                                      size: FButtonSizeVariant.xs,
                                      onPress: insights.isSaving
                                          ? null
                                          : controller.toggle,
                                      child: const Icon(
                                        FLucideIcons.ellipsis,
                                        size: 15,
                                      ),
                                    ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(entry.quote, style: theme.typography.body.sm),
                        const SizedBox(height: 4),
                        Text(
                          '记录人 @${entry.by}${entry.at > 0 ? ' · ${formatTimestampShort(entry.at, dateOnly: true)}' : ''}',
                          style: theme.typography.body.xs.copyWith(
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ],
      ],
    );
  }
}

class _PromoteMemoryDialogShell extends StatefulWidget {
  final MemoryEntryView memory;
  final List<ProjectView> projects;
  final List<RoleView> roles;
  final List<FleetProfileView> profiles;

  const _PromoteMemoryDialogShell({
    required this.memory,
    required this.projects,
    required this.roles,
    required this.profiles,
  });

  @override
  State<_PromoteMemoryDialogShell> createState() =>
      _PromoteMemoryDialogShellState();
}

class _PromoteMemoryDialogShellState extends State<_PromoteMemoryDialogShell> {
  bool _awaitingSave = false;
  int? _saveStartNonce;
  int? _saveErrorStartNonce;
  String? _expectedAction;
  String? _expectedTargetId;
  String? _scopedMemorySaveError;

  bool _markAwaitingSave({required String action, String? targetId}) {
    final insightsState = context.read<InsightsBloc>().state;
    if (_awaitingSave || insightsState.isSaving) {
      return false;
    }
    setState(() {
      _awaitingSave = true;
      _saveStartNonce = insightsState.saveSuccessNonce;
      _saveErrorStartNonce = insightsState.saveErrorNonce;
      _expectedAction = action;
      _expectedTargetId = targetId;
      _scopedMemorySaveError = null;
    });
    return true;
  }

  bool _matchesExpectedMutation(InsightsState insights) {
    if (_expectedAction != null && insights.lastSaveAction != _expectedAction) {
      return false;
    }
    if (_expectedTargetId != null &&
        insights.lastSaveTargetId != _expectedTargetId) {
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = math.min(680.0, MediaQuery.sizeOf(context).height * 0.88);

    return BlocListener<InsightsBloc, InsightsState>(
      listener: (ctx, insights) {
        if (_scopedMemorySaveError != null &&
            insights.memorySaveError == null) {
          setState(() => _scopedMemorySaveError = null);
        }
        if (!_awaitingSave) {
          return;
        }
        final successAdvanced =
            _saveStartNonce != null &&
            insights.saveSuccessNonce != _saveStartNonce;
        if (successAdvanced) {
          if (_matchesExpectedMutation(insights)) {
            _awaitingSave = false;
            _saveStartNonce = null;
            _saveErrorStartNonce = null;
            _expectedAction = null;
            _expectedTargetId = null;
            _scopedMemorySaveError = null;
            Navigator.of(ctx).pop();
            return;
          }
          _saveStartNonce = insights.saveSuccessNonce;
        }
        final errorAdvanced =
            _saveErrorStartNonce != null &&
            insights.saveErrorNonce != _saveErrorStartNonce;
        if (errorAdvanced) {
          if (_matchesExpectedMutation(insights) &&
              insights.memorySaveError != null) {
            setState(() {
              _awaitingSave = false;
              _saveStartNonce = null;
              _saveErrorStartNonce = null;
              _expectedAction = null;
              _expectedTargetId = null;
              _scopedMemorySaveError = insights.memorySaveError;
            });
          } else {
            _saveErrorStartNonce = insights.saveErrorNonce;
          }
        }
      },
      child: BlocBuilder<InsightsBloc, InsightsState>(
        builder: (ctx, insights) {
          final isBusy = insights.isSaving || _awaitingSave;
          final effectiveInsights = insights.copyWith(
            isSaving: isBusy,
            memorySaveError: _scopedMemorySaveError,
            clearMemorySaveError: _scopedMemorySaveError == null,
          );
          return PopScope(
            canPop: !isBusy,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) {
                ctx.read<InsightsBloc>().add(
                  const InsightsMemorySaveErrorCleared(),
                );
              }
            },
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
                child: _PromoteMemoryDialogBody(
                  memory: widget.memory,
                  projects: widget.projects,
                  roles: widget.roles,
                  profiles: widget.profiles,
                  insights: effectiveInsights,
                  onCancel: () {
                    if (!isBusy) {
                      ctx.read<InsightsBloc>().add(
                        const InsightsMemorySaveErrorCleared(),
                      );
                      Navigator.of(ctx).pop();
                    }
                  },
                  onSubmit: (event) {
                    if (!_markAwaitingSave(
                      action: 'memory.promote',
                      targetId: '${event.id}',
                    )) {
                      return;
                    }
                    ctx.read<InsightsBloc>().add(event);
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _PromoteMemoryDialogBody extends StatefulWidget {
  final MemoryEntryView memory;
  final List<ProjectView> projects;
  final List<RoleView> roles;
  final List<FleetProfileView> profiles;
  final InsightsState insights;
  final VoidCallback onCancel;
  final ValueChanged<InsightsMemoryPromoted> onSubmit;

  const _PromoteMemoryDialogBody({
    required this.memory,
    required this.projects,
    required this.roles,
    required this.profiles,
    required this.insights,
    required this.onCancel,
    required this.onSubmit,
  });

  @override
  State<_PromoteMemoryDialogBody> createState() =>
      _PromoteMemoryDialogBodyState();
}

class _PromoteMemoryDialogBodyState extends State<_PromoteMemoryDialogBody> {
  late String _targetKind;
  late final TextEditingController _scopeIdCtrl;
  late final TextEditingController _keyCtrl;
  late final TextEditingController _abstractCtrl;

  @override
  void initState() {
    super.initState();
    final p = widget.memory.promotionProposal;
    _targetKind = p?.targetScopeKind ?? 'global';
    _scopeIdCtrl = TextEditingController(text: p?.targetScopeId ?? '');
    _keyCtrl = TextEditingController(text: p?.key ?? widget.memory.key);
    _abstractCtrl = TextEditingController(
      text: p?.abstractText ?? widget.memory.abstractText,
    );
  }

  @override
  void dispose() {
    _scopeIdCtrl.dispose();
    _keyCtrl.dispose();
    _abstractCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final quickIds = switch (_targetKind) {
      'project' => widget.projects.map((p) => p.name).toList(),
      'role' => widget.roles.map((r) => r.name).toList(),
      'worker' => widget.profiles.map((p) => p.id).toList(),
      _ => const <String>[],
    };

    return KeyedSubtree(
      key: Key('shell.memories.promoteDialog.${widget.memory.id}'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SemanticHeading(
              level: 2,
              child: Text(
                '提炼为长期确认记忆',
                style: theme.typography.body.md.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final opt in const [
                  (kind: 'global', label: '全局'),
                  (kind: 'project', label: '项目'),
                  (kind: 'role', label: '角色'),
                  (kind: 'worker', label: executorLabel),
                ])
                  FButton(
                    variant: _targetKind == opt.kind
                        ? FButtonVariant.secondary
                        : FButtonVariant.outline,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => setState(() {
                      _targetKind = opt.kind;
                      if (opt.kind == 'global') _scopeIdCtrl.clear();
                    }),
                    child: Text(opt.label),
                  ),
              ],
            ),
            if (_targetKind != 'global') ...[
              const SizedBox(height: 8),
              FTextField(
                control: FTextFieldControl.managed(controller: _scopeIdCtrl),
                label: const Text(memoryScopeTargetLabel),
                hint: memoryPromoteScopeIdHint,
              ),
              if (quickIds.isNotEmpty) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final id in quickIds)
                      FButton(
                        variant: _scopeIdCtrl.text.trim() == id
                            ? FButtonVariant.secondary
                            : FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => setState(() => _scopeIdCtrl.text = id),
                        child: Text(id),
                      ),
                  ],
                ),
              ],
            ],
            const SizedBox(height: 8),
            FTextField(
              control: FTextFieldControl.managed(controller: _keyCtrl),
              label: const Text('Key'),
            ),
            const SizedBox(height: 8),
            FTextField(
              control: FTextFieldControl.managed(controller: _abstractCtrl),
              label: const Text('精简摘要（≤100 字符）'),
            ),
            if (widget.insights.memorySaveError != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: tokens.dangerSurface,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                ),
                child: Text(
                  widget.insights.memorySaveError!,
                  key: Key('shell.memories.promoteError.${widget.memory.id}'),
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.dangerText,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                FButton(
                  key: Key('shell.memories.promoteCancel.${widget.memory.id}'),
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: widget.insights.isSaving ? null : widget.onCancel,
                  child: const Text('取消'),
                ),
                FButton(
                  key: Key('shell.memories.promoteConfirm.${widget.memory.id}'),
                  size: FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: widget.insights.isSaving
                      ? null
                      : () => widget.onSubmit(
                          InsightsMemoryPromoted(
                            id: widget.memory.id,
                            scopeKind: _targetKind,
                            scopeId: _targetKind == 'global'
                                ? ''
                                : _scopeIdCtrl.text.trim(),
                            key: _keyCtrl.text.trim(),
                            abstractText: _abstractCtrl.text.trim(),
                          ),
                        ),
                  child: Text(widget.insights.isSaving ? '提炼中…' : '确认提炼'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _LegacyDecisionEditorDialogShell extends StatefulWidget {
  final DecisionLogEntryView entry;
  final List<String> availableScopes;

  const _LegacyDecisionEditorDialogShell({
    required this.entry,
    required this.availableScopes,
  });

  @override
  State<_LegacyDecisionEditorDialogShell> createState() =>
      _LegacyDecisionEditorDialogShellState();
}

class _LegacyDecisionEditorDialogShellState
    extends State<_LegacyDecisionEditorDialogShell> {
  bool _awaitingSave = false;
  int? _saveStartNonce;
  int? _saveErrorStartNonce;
  String? _expectedAction;
  String? _expectedTargetId;
  String? _scopedSaveError;

  bool _markAwaitingSave({required String action, String? targetId}) {
    final insightsState = context.read<InsightsBloc>().state;
    if (_awaitingSave || insightsState.isSaving) {
      return false;
    }
    setState(() {
      _awaitingSave = true;
      _saveStartNonce = insightsState.saveSuccessNonce;
      _saveErrorStartNonce = insightsState.saveErrorNonce;
      _expectedAction = action;
      _expectedTargetId = targetId;
      _scopedSaveError = null;
    });
    return true;
  }

  bool _matchesExpectedMutation(InsightsState insights) {
    if (_expectedAction != null && insights.lastSaveAction != _expectedAction) {
      return false;
    }
    if (_expectedTargetId != null &&
        insights.lastSaveTargetId != _expectedTargetId) {
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = responsiveDialogMaxHeight(
      context,
      maxHeight: 620,
      viewportFraction: 0.85,
    );

    return BlocListener<InsightsBloc, InsightsState>(
      listener: (ctx, insights) {
        if (_scopedSaveError != null && insights.saveError == null) {
          setState(() => _scopedSaveError = null);
        }
        if (!_awaitingSave) {
          return;
        }
        final successAdvanced =
            _saveStartNonce != null &&
            insights.saveSuccessNonce != _saveStartNonce;
        if (successAdvanced) {
          if (_matchesExpectedMutation(insights)) {
            _awaitingSave = false;
            _saveStartNonce = null;
            _saveErrorStartNonce = null;
            _expectedAction = null;
            _expectedTargetId = null;
            _scopedSaveError = null;
            Navigator.of(ctx).pop();
            return;
          }
          _saveStartNonce = insights.saveSuccessNonce;
        }
        final errorAdvanced =
            _saveErrorStartNonce != null &&
            insights.saveErrorNonce != _saveErrorStartNonce;
        if (errorAdvanced) {
          if (_matchesExpectedMutation(insights) &&
              insights.saveError != null) {
            setState(() {
              _awaitingSave = false;
              _saveStartNonce = null;
              _saveErrorStartNonce = null;
              _expectedAction = null;
              _expectedTargetId = null;
              _scopedSaveError = insights.saveError;
            });
          } else {
            _saveErrorStartNonce = insights.saveErrorNonce;
          }
        }
      },
      child: BlocBuilder<InsightsBloc, InsightsState>(
        builder: (ctx, insights) {
          final isBusy = insights.isSaving || _awaitingSave;
          final effectiveInsights = insights.copyWith(
            isSaving: isBusy,
            saveError: _scopedSaveError,
            clearSaveError: _scopedSaveError == null,
          );
          return PopScope(
            canPop: !isBusy,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) {
                ctx.read<InsightsBloc>().add(const InsightsSaveErrorCleared());
              }
            },
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: SingleChildScrollView(
                key: const Key('shell.decisions.legacyEditorDialog'),
                padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
                child: _LegacyDecisionEditorForm(
                  entry: widget.entry,
                  availableScopes: widget.availableScopes,
                  insights: effectiveInsights,
                  onCancel: () {
                    if (!isBusy) {
                      ctx.read<InsightsBloc>().add(
                        const InsightsSaveErrorCleared(),
                      );
                      Navigator.of(ctx).pop();
                    }
                  },
                  onSubmit: (event) {
                    if (!_markAwaitingSave(
                      action: 'decision.update',
                      targetId: '${event.id}',
                    )) {
                      return;
                    }
                    ctx.read<InsightsBloc>().add(event);
                  },
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _LegacyDecisionEditorForm extends StatefulWidget {
  final DecisionLogEntryView entry;
  final List<String> availableScopes;
  final InsightsState insights;
  final VoidCallback onCancel;
  final ValueChanged<InsightsDecisionUpdated> onSubmit;

  const _LegacyDecisionEditorForm({
    required this.entry,
    required this.availableScopes,
    required this.insights,
    required this.onCancel,
    required this.onSubmit,
  });

  @override
  State<_LegacyDecisionEditorForm> createState() =>
      _LegacyDecisionEditorFormState();
}

class _LegacyDecisionEditorFormState extends State<_LegacyDecisionEditorForm> {
  late final TextEditingController _topicCtrl;
  late final TextEditingController _quoteCtrl;
  late String _selectedScope;
  String? _formError;

  @override
  void initState() {
    super.initState();
    _topicCtrl = TextEditingController(text: widget.entry.topic);
    _quoteCtrl = TextEditingController(text: widget.entry.quote);
    _selectedScope = widget.entry.scope ?? '';
  }

  @override
  void dispose() {
    _topicCtrl.dispose();
    _quoteCtrl.dispose();
    super.dispose();
  }

  void _submit(String kind) {
    final topic = _topicCtrl.text.trim();
    final quote = _quoteCtrl.text.trim();
    if (topic.isEmpty) {
      setState(() => _formError = '请填写定论主题');
      return;
    }
    if (quote.isEmpty) {
      setState(() => _formError = '请填写定论内容');
      return;
    }
    setState(() => _formError = null);
    widget.onSubmit(
      InsightsDecisionUpdated(
        id: widget.entry.id,
        kind: kind,
        topic: topic,
        quote: quote,
        scope: _selectedScope.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final insights = widget.insights;
    final scopeItems = <String, String>{
      '全局（所有项目适用）': '',
      for (final s in widget.availableScopes) s: s,
    };
    final effectiveError = _formError ?? insights.saveError;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SemanticHeading(
          level: 2,
          child: Text(
            '编辑历史定论 #${widget.entry.id}',
            style: theme.typography.body.md.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 12),
        FTextField(
          key: const Key('shell.decisions.topicField'),
          control: FTextFieldControl.managed(controller: _topicCtrl),
          label: const Text('定论主题'),
          hint: '例如：接口鉴权规范 / 错误处理要求',
        ),
        const SizedBox(height: 10),
        FTextField.multiline(
          key: const Key('shell.decisions.quoteField'),
          control: FTextFieldControl.managed(controller: _quoteCtrl),
          label: const Text('定论内容'),
          hint: '输入明确的约定规则或禁止事项…',
          minLines: 2,
          maxLines: 4,
        ),
        const SizedBox(height: 10),
        FSelect<String>(
          key: const Key('shell.decisions.scopeSelect'),
          label: const Text('适用项目范围'),
          items: scopeItems,
          control: FSelectControl.lifted(
            value: scopeItems.containsValue(_selectedScope)
                ? _selectedScope
                : '',
            onChange: (v) {
              if (v != null) {
                setState(() => _selectedScope = v);
              }
            },
          ),
        ),
        const SizedBox(height: 12),
        if (effectiveError != null) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: tokens.dangerSurface,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              border: Border.all(color: tokens.alertBorder),
            ),
            child: Text(
              effectiveError,
              key: const Key('shell.decisions.formError'),
              style: theme.typography.body.xs.copyWith(
                color: tokens.dangerText,
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FButton(
              key: const Key('shell.decisions.addDecidedButton'),
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: insights.isSaving ? null : () => _submit('decided'),
              child: Text(insights.isSaving ? '保存中…' : '保存为「已定论」'),
            ),
            FButton(
              key: const Key('shell.decisions.addWontDoButton'),
              variant: FButtonVariant.outline,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: insights.isSaving ? null : () => _submit('wont_do'),
              child: const Text('保存为「明确不做」'),
            ),
            FButton(
              key: const Key('shell.decisions.cancelEditButton'),
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: insights.isSaving ? null : widget.onCancel,
              child: const Text('取消编辑'),
            ),
          ],
        ),
      ],
    );
  }
}
