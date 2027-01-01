import 'dart:math' as math;

import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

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
import '../../../core/widgets/list_page_scaffold.dart';
import '../../../core/widgets/motion_preferences.dart';
import '../../../core/widgets/search_result_status.dart';
import '../../../core/widgets/semantic_heading.dart';
import '../../../core/widgets/stage_scaffold.dart';
import '../../../core/widgets/structured_search_bar.dart';
import 'memory_editor_dialog.dart';
import '../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/widgets/app_dialog.dart';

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
  // List filter query & quick tab filter
  String _searchQuery = '';
  String _trustFilter = 'all'; // 'all' | 'confirmed' | 'notes' | 'legacy'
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
    await showAppDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => BlocProvider.value(
        value: bloc,
        child: Semantics(
          role: SemanticsRole.dialog,
          container: true,
          explicitChildNodes: true,
          scopesRoute: true,
          namesRoute: true,
          label: '提炼为长期确认记忆',
          child: SaDialog.custom(
            constraints: responsiveDialogConstraints(
              dialogContext,
              minWidth: 340,
              maxWidth: 500,
              maxHeight: 640,
            ),
            child: _PromoteMemoryDialogShell(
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

    await showAppDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => BlocProvider.value(
        value: insightsBloc,
        child: Semantics(
          role: SemanticsRole.dialog,
          container: true,
          explicitChildNodes: true,
          scopesRoute: true,
          namesRoute: true,
          label: '编辑历史定论 #${entry.id}',
          child: SaDialog.custom(
            constraints: responsiveDialogConstraints(
              dialogCtx,
              minWidth: 420,
              maxWidth: 560,
            ),
            child: _LegacyDecisionEditorDialogShell(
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
    final sa = context.saTokens;
    final reducedMotion = !shouldRunRepeatingMotion(context);
    final isAdmin = conn.user?.admin == true;

    final pendingPromotions = insights.memories
        .where((m) => m.hasPendingPromotion)
        .toList();

    final parsedQuery = parseMemorySearchQuery(_searchQuery);
    final freeTextTerms = extractMemoryFreeTextTerms(parsedQuery);
    final List<MemoryEntryView> searchedMemories;
    if (freeTextTerms.isEmpty) {
      searchedMemories = insights.memories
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
      searchedMemories = combined;
    }
    final searchedLegacy = insights.decisionLog
        .where((d) => matchesLegacyDecision(parsedQuery, d))
        .toList();

    final confirmedCount = searchedMemories.where((m) => m.isConfirmed).length;
    final notesCount = searchedMemories.length - confirmedCount;
    final visibleMemories = switch (_trustFilter) {
      'confirmed' => searchedMemories.where((m) => m.isConfirmed).toList(),
      'notes' => searchedMemories.where((m) => !m.isConfirmed).toList(),
      'legacy' => const <MemoryEntryView>[],
      _ => searchedMemories,
    };
    final visibleLegacy = (_trustFilter == 'all' || _trustFilter == 'legacy')
        ? searchedLegacy
        : const <DecisionLogEntryView>[];
    final hasAnyFilter = parsedQuery.hasActiveFilters || _trustFilter != 'all';
    final totalMatched = searchedMemories.length + searchedLegacy.length;
    final totalVisible = visibleMemories.length + visibleLegacy.length;
    final monoMuted = buildMonoTextStyle(
      fontSize: 11.5,
      height: 1.3,
      color: sa.onSurfaceVariant,
    );

    void clearAllFilters() {
      if (_trustFilter != 'all') {
        setState(() => _trustFilter = 'all');
      }
      if (_searchQuery.isNotEmpty) {
        _onSearchQueryChanged('');
      }
    }

    final searchBar = StructuredSearchBar(
      query: _searchQuery,
      schema: kMemorySearchSchema,
      facets: buildMemorySearchFacets(insights.memories, insights.decisionLog),
      fieldKey: const Key('shell.memories.searchField'),
      clearButtonKey: const Key('shell.memories.searchField.clear'),
      filterToggleKey: const Key('shell.memories.filterToggle'),
      suggestionsKey: const Key('shell.memories.suggestions'),
      activeFiltersKey: const Key('shell.memories.activeFilters'),
      suggestionKeyPrefix: 'shell.memories.suggestion',
      chipKeyPrefix: 'shell.memories.chip',
      hint: '搜索记忆，或输入 scope: trust: is:archived…',
      onQueryChanged: _onSearchQueryChanged,
    );

    final trustFilterBar = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SegmentedPillControl<String>(
        items: const [
          SegmentedPillItem<String>(
            value: 'all',
            label: '全部',
            key: Key('shell.memories.filter.all'),
          ),
          SegmentedPillItem<String>(
            value: 'confirmed',
            label: '人工确认',
            key: Key('shell.memories.filter.confirmed'),
          ),
          SegmentedPillItem<String>(
            value: 'notes',
            label: 'Agent 笔记',
            key: Key('shell.memories.filter.notes'),
          ),
          SegmentedPillItem<String>(
            value: 'legacy',
            label: '历史定论',
            key: Key('shell.memories.filter.legacy'),
          ),
        ],
        selected: _trustFilter,
        onSelected: (v) => setState(() => _trustFilter = v),
      ),
    );

    final hoverBg = sa.isDark ? sa.surfaceContainer : sa.surfaceContainerLow;

    return ListPageScaffold(
      header: StageHeader(
        title: '记忆',
        headingLevel: 1,
        titleStyle: TextStyle(
          fontSize: 24,
          fontWeight: SaTypography.weightSemibold,
          height: 30 / 24,
          letterSpacing: -0.36,
          color: sa.onSurface,
        ),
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
      metrics: [
        ListPageMetric(
          dotKind: pendingPromotions.isNotEmpty ? SaStatusKind.pending : null,
          count: pendingPromotions.length,
          label: '待提炼',
          countColor: sa.tertiary,
        ),
        ListPageMetric(
          dotKind: confirmedCount > 0 ? SaStatusKind.verified : null,
          count: confirmedCount,
          label: '人工确认',
          countColor: sa.secondary,
        ),
        ListPageMetric(
          count: notesCount,
          label: 'Agent 笔记',
          countColor: sa.onSurface,
        ),
        if (insights.decisionLog.isNotEmpty || searchedLegacy.isNotEmpty)
          ListPageMetric(
            count: searchedLegacy.length,
            label: '历史定论',
            countColor: sa.onSurfaceVariant,
          ),
      ],
      summaryTrailing: hasAnyFilter
          ? SearchResultStatus(
              message: '筛选 $totalVisible / $totalMatched 项',
              style: monoMuted.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            )
          : Text(
              '共 $totalMatched 项',
              style: monoMuted.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
      searchBar: searchBar,
      filterBar: trustFilterBar,
      bodyBuilder: (_, layout) => ListView(
        key: const Key('shell.decisionsStage'),
        controller: widget.scrollController,
        padding: EdgeInsets.fromLTRB(
          layout.outerPad,
          0,
          layout.outerPad,
          layout.outerPad,
        ),
        children: [
          ListPageScaffold.centered(
            1020,
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!isAdmin)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: StageReadOnlyBanner(
                      message: '当前为只读视图（仅管理员可新增、编辑、提炼或删除记忆）',
                    ),
                  ),

                // Pending promotion candidates from Plans / Agent notes
                if (pendingPromotions.isNotEmpty) ...[
                  Container(
                    key: const Key('shell.memories.pendingPromotions'),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: sa.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(
                        SaTokens.radiusDefault,
                      ),
                      border: Border.all(color: sa.outlineVariant),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            SaStatusDot(
                              kind: SaStatusKind.pending,
                              size: 7,
                              reducedMotionOverride: reducedMotion,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '待确认提炼建议 (${pendingPromotions.length})',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: SaTypography.weightSemibold,
                                  color: sa.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        for (final m in pendingPromotions) ...[
                          () {
                            final prop = m.promotionProposal!;
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: sa.surface,
                                  borderRadius: BorderRadius.circular(
                                    SaTokens.radiusSm,
                                  ),
                                  border: Border.all(color: sa.outlineVariant),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        SaBadge(
                                          label: m.scopeTag,
                                          variant: SaBadgeVariant.outline,
                                        ),
                                        Icon(
                                          LucideIcons.arrowRight,
                                          size: 12,
                                          color: sa.onSurfaceVariant,
                                        ),
                                        SaBadge(
                                          label: '${prop.targetScopeTag}（长期规则）',
                                          variant: SaBadgeVariant.neutral,
                                        ),
                                        Text(
                                          prop.key,
                                          style: buildMonoTextStyle(
                                            fontSize: 12,
                                            color: sa.onSurface,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      prop.abstractText,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: SaTypography.weightMedium,
                                        color: sa.onSurface,
                                        height: 1.4,
                                      ),
                                    ),
                                    if (prop.reason != null) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        '原因：${prop.reason}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: sa.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                    if (isAdmin) ...[
                                      const SizedBox(height: 8),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.end,
                                        children: [
                                          SaButton.custom(
                                            key: Key(
                                              'shell.memories.dismissPromotion.${m.id}',
                                            ),
                                            variant: SaButtonVariant.ghost,
                                            size: SaButtonSize.xs,
                                            mainAxisSize: MainAxisSize.min,
                                            onPressed: insights.isSaving
                                                ? null
                                                : () => context
                                                      .read<InsightsBloc>()
                                                      .add(
                                                        InsightsMemoryPromotionDismissed(
                                                          m.id,
                                                        ),
                                                      ),
                                            child: const Text('忽略'),
                                          ),
                                          const SizedBox(width: 6),
                                          SaButton.custom(
                                            key: Key(
                                              'shell.memories.promote.${m.id}',
                                            ),
                                            size: SaButtonSize.xs,
                                            mainAxisSize: MainAxisSize.min,
                                            onPressed: insights.isSaving
                                                ? null
                                                : () => context
                                                      .read<InsightsBloc>()
                                                      .add(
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
                  const SizedBox(height: 16),
                ],

                if ((insights.isLoading || insights.isDecisionsLoading) &&
                    insights.memories.isEmpty &&
                    insights.decisionLog.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 36),
                    child: Center(
                      child: AsyncLoadingIndicator(label: '正在加载记忆与定论…'),
                    ),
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
                      padding: EdgeInsets.symmetric(vertical: 36),
                      child: Center(
                        child: AsyncLoadingIndicator(label: '正在搜索记忆…'),
                      ),
                    )
                  else if (visibleMemories.isEmpty && visibleLegacy.isEmpty)
                    hasAnyFilter
                        ? ListPageEmptyState(
                            title: '没有匹配的记忆记录',
                            description: '当前筛选条件下未找到匹配的记忆或定论。',
                            action: SaButton.custom(
                              key: const Key('shell.memories.clearFilters'),
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPressed: clearAllFilters,
                              child: const Text('清除筛选'),
                            ),
                          )
                        : StageEmptyCard.roleAware(
                            icon: LucideIcons.brain,
                            title: '当前暂无记忆或定论',
                            borderless: true,
                            isAdmin: isAdmin,
                            adminDescription:
                                '可将跨任务规范、验证设备偏好或工作流约定记录于此；计划阶段性共识也会在结项时供你提炼。',
                            readOnlyDescription:
                                '暂未记录记忆或定论；请联系管理员添加跨任务规范或提炼阶段性共识。',
                            adminAction: SaButton.custom(
                              key: const Key(
                                'shell.memories.emptyCreateButton',
                              ),
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPressed: insights.isSaving
                                  ? null
                                  : _openMemoryEditor,
                              child: const Text('+ 新建记忆'),
                            ),
                          )
                  else ...[
                    for (final m in visibleMemories)
                      _MemoryHairlineRow(
                        key: Key('shell.memories.item.${m.id}'),
                        memory: m,
                        scopeLabel: _scopeLabel(m.scopeKind, m.scopeId),
                        isAdmin: isAdmin,
                        isSaving: insights.isSaving,
                        expanded: _expandedContentIds.contains(m.id),
                        detailContent: insights.resolvedMemoryContent(m),
                        isDetailLoading: insights.loadingMemoryDetailIds
                            .contains(m.id),
                        detailError: insights.memoryDetailErrors[m.id],
                        hoverBg: hoverBg,
                        onEdit: () => _openMemoryEditor(m),
                        onPromote: () => _openPromoteDialog(m),
                        onDelete: () => _confirmDeleteMemory(m),
                        onRetryDetail: () => context.read<InsightsBloc>().add(
                          InsightsMemoryDetailRequested(m.id),
                        ),
                        onToggleExpand: () {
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
                      ),
                    for (final entry in visibleLegacy)
                      Container(
                        key: Key('shell.decisions.item.${entry.id}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: sa.outlineVariant),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                SaBadge(
                                  label: decisionKindLabel(entry.kind),
                                  variant: entry.kind == 'wont_do'
                                      ? SaBadgeVariant.error
                                      : SaBadgeVariant.neutral,
                                ),
                                const SizedBox(width: 6),
                                const SaBadge(
                                  label: '历史定论',
                                  variant: SaBadgeVariant.outline,
                                ),
                                if (entry.scope != null &&
                                    entry.scope!.trim().isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  SaBadge(
                                    label: entry.scope!.trim(),
                                    variant: SaBadgeVariant.outline,
                                  ),
                                ],
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    entry.topic,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: SaTypography.weightMedium,
                                      color: sa.onSurface,
                                    ),
                                  ),
                                ),
                                if (entry.ticketId != null &&
                                    entry.ticketId!.trim().isNotEmpty) ...[
                                  SaButton.custom(
                                    key: Key(
                                      'shell.decisions.ticket.${entry.id}',
                                    ),
                                    variant: SaButtonVariant.ghost,
                                    size: SaButtonSize.xs,
                                    mainAxisSize: MainAxisSize.min,
                                    onPressed: () => openTicketInRightPanel(
                                      context,
                                      entry.ticketId!,
                                    ),
                                    child: Text('${entry.ticketId} →'),
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                if (isAdmin) ...[
                                  SaButton.custom(
                                    key: Key(
                                      'shell.decisions.edit.${entry.id}',
                                    ),
                                    variant: SaButtonVariant.ghost,
                                    size: SaButtonSize.xs,
                                    mainAxisSize: MainAxisSize.min,
                                    onPressed: insights.isSaving
                                        ? null
                                        : () =>
                                              _openLegacyDecisionEditor(entry),
                                    child: const Text('编辑'),
                                  ),
                                  SaMenu(
                                    alignEnd: true,
                                    popupGap: 4,
                                    entriesBuilder: (_) => <SaMenuEntry>[
                                      SaMenuItem(
                                        key: Key(
                                          'shell.decisions.delete.${entry.id}',
                                        ),
                                        destructive: true,
                                        enabled: !insights.isSaving,
                                        icon: const Icon(
                                          LucideIcons.trash2,
                                          size: 14,
                                        ),
                                        label: '删除',
                                        onSelected: () =>
                                            _confirmDeleteLegacy(entry),
                                      ),
                                    ],
                                    triggerBuilder: (context, _, toggle) =>
                                        AppIconButton(
                                          key: Key(
                                            'shell.decisions.moreMenu.${entry.id}',
                                          ),
                                          semanticLabel: '更多操作',
                                          variant: SaButtonVariant.ghost,
                                          size: SaButtonSize.xs,
                                          onPress: insights.isSaving
                                              ? null
                                              : toggle,
                                          child: const Icon(
                                            LucideIcons.ellipsis,
                                            size: 15,
                                          ),
                                        ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              entry.quote,
                              style: TextStyle(
                                fontSize: 13,
                                color: sa.onSurface,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '记录人 @${entry.by}${entry.at > 0 ? ' · ${formatTimestampShort(entry.at, dateOnly: true)}' : ''}',
                              style: monoMuted,
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MemoryHairlineRow extends StatefulWidget {
  final MemoryEntryView memory;
  final String scopeLabel;
  final bool isAdmin;
  final bool isSaving;
  final bool expanded;
  final String? detailContent;
  final bool isDetailLoading;
  final String? detailError;
  final Color hoverBg;
  final VoidCallback onEdit;
  final VoidCallback onPromote;
  final VoidCallback onDelete;
  final VoidCallback onRetryDetail;
  final VoidCallback onToggleExpand;

  const _MemoryHairlineRow({
    super.key,
    required this.memory,
    required this.scopeLabel,
    required this.isAdmin,
    required this.isSaving,
    required this.expanded,
    required this.detailContent,
    required this.isDetailLoading,
    required this.detailError,
    required this.hoverBg,
    required this.onEdit,
    required this.onPromote,
    required this.onDelete,
    required this.onRetryDetail,
    required this.onToggleExpand,
  });

  @override
  State<_MemoryHairlineRow> createState() => _MemoryHairlineRowState();
}

class _MemoryHairlineRowState extends State<_MemoryHairlineRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final m = widget.memory;
    final sa = context.saTokens;
    final tokens = context.visualTokens;
    final monoMuted = buildMonoTextStyle(
      fontSize: 11.5,
      color: sa.onSurfaceVariant,
    );

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: sa.outlineVariant)),
        ),
        child: SaAnimatedSurface(
          baseColor: sa.surface,
          color: _hovered ? widget.hoverBg : sa.surface,
          borderWidth: 0,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      m.key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: buildMonoTextStyle(
                        fontSize: 13,
                        color: sa.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (widget.isAdmin) ...[
                    SaButton.custom(
                      key: Key('shell.memories.edit.${m.id}'),
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: widget.isSaving ? null : widget.onEdit,
                      child: const Text('编辑'),
                    ),
                    SaMenu(
                      alignEnd: true,
                      popupGap: 4,
                      entriesBuilder: (_) => <SaMenuEntry>[
                        if (m.status != 'promoted' &&
                            (m.scopeKind == 'plan' ||
                                m.isShort ||
                                !m.isConfirmed))
                          SaMenuItem(
                            key: Key('shell.memories.openPromote.${m.id}'),
                            icon: const Icon(LucideIcons.brain, size: 14),
                            label: '提炼为长期',
                            enabled: !widget.isSaving,
                            onSelected: widget.onPromote,
                          ),
                        SaMenuItem(
                          key: Key('shell.memories.delete.${m.id}'),
                          destructive: true,
                          enabled: !widget.isSaving,
                          icon: const Icon(LucideIcons.trash2, size: 14),
                          label: '删除',
                          onSelected: widget.onDelete,
                        ),
                      ],
                      triggerBuilder: (context, _, toggle) => AppIconButton(
                        key: Key('shell.memories.moreMenu.${m.id}'),
                        semanticLabel: '更多操作',
                        variant: SaButtonVariant.ghost,
                        size: SaButtonSize.xs,
                        onPress: widget.isSaving ? null : toggle,
                        child: const Icon(LucideIcons.ellipsis, size: 15),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 3),
              Text(
                m.abstractText,
                style: TextStyle(
                  fontSize: 13,
                  color: sa.onSurface,
                  height: 1.4,
                ),
              ),
              if (m.hasContent) ...[
                const SizedBox(height: 6),
                AnimatedDisclosure(
                  key: ValueKey('memory-content-${m.id}'),
                  expanded: widget.expanded,
                  builder: (_) => Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: sa.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                      ),
                      child: widget.isDetailLoading
                          ? const AsyncLoadingIndicator(label: '正在加载详细内容…')
                          : widget.detailError != null
                          ? Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    widget.detailError!,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: tokens.dangerText,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                SaButton.custom(
                                  key: Key(
                                    'shell.memories.retryDetail.${m.id}',
                                  ),
                                  variant: SaButtonVariant.outline,
                                  size: SaButtonSize.xs,
                                  mainAxisSize: MainAxisSize.min,
                                  onPressed: widget.onRetryDetail,
                                  child: const Text('重试'),
                                ),
                              ],
                            )
                          : Text(
                              widget.detailContent ?? '',
                              style: TextStyle(
                                fontSize: 12,
                                color: sa.onSurface,
                                height: 1.45,
                              ),
                            ),
                    ),
                  ),
                ),
                FocusableInteractiveControl(
                  key: Key('shell.memories.contentToggle.${m.id}'),
                  borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                  expanded: widget.expanded,
                  onTap: widget.onToggleExpand,
                  child: Text(
                    widget.expanded ? '收起细节' : '查看详细内容…',
                    style: TextStyle(
                      fontSize: 12,
                      color: tokens.link,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SaBadge(
                    label: '${widget.scopeLabel} · ${m.isShort ? "短期" : "长期"}',
                    variant: SaBadgeVariant.neutral,
                  ),
                  SaBadge(
                    label: m.isConfirmed ? '人工确认' : 'Agent 笔记',
                    variant: m.isConfirmed
                        ? SaBadgeVariant.success
                        : SaBadgeVariant.outline,
                  ),
                  if (m.status != 'active')
                    SaBadge(
                      label: switch (m.status) {
                        'archived' => '已归档',
                        'promoted' => '已提炼',
                        'superseded' => '已覆盖',
                        _ => m.status,
                      },
                      variant: SaBadgeVariant.outline,
                    ),
                  Text(
                    '来源 ${memorySourceKindLabel(m.sourceKind)} · @${m.createdBy}${m.updatedAt > 0 ? ' · ${formatTimestampShort(m.updatedAt, dateOnly: true)}' : ''}',
                    style: monoMuted,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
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
                  SaButton.custom(
                    variant: _targetKind == opt.kind
                        ? SaButtonVariant.secondary
                        : SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: () => setState(() {
                      _targetKind = opt.kind;
                      if (opt.kind == 'global') _scopeIdCtrl.clear();
                    }),
                    child: Text(opt.label),
                  ),
              ],
            ),
            if (_targetKind != 'global') ...[
              const SizedBox(height: 8),
              SaTextField(
                controller: _scopeIdCtrl,
                labelWidget: const Text(memoryScopeTargetLabel),
                hint: memoryPromoteScopeIdHint,
              ),
              if (quickIds.isNotEmpty) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final id in quickIds)
                      SaButton.custom(
                        variant: _scopeIdCtrl.text.trim() == id
                            ? SaButtonVariant.secondary
                            : SaButtonVariant.ghost,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () => setState(() => _scopeIdCtrl.text = id),
                        child: Text(id),
                      ),
                  ],
                ),
              ],
            ],
            const SizedBox(height: 8),
            SaTextField(controller: _keyCtrl, labelWidget: const Text('Key')),
            const SizedBox(height: 8),
            SaTextField(
              controller: _abstractCtrl,
              labelWidget: const Text('精简摘要（≤100 字符）'),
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
                SaButton.custom(
                  key: Key('shell.memories.promoteCancel.${widget.memory.id}'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.insights.isSaving ? null : widget.onCancel,
                  child: const Text('取消'),
                ),
                SaButton.custom(
                  key: Key('shell.memories.promoteConfirm.${widget.memory.id}'),
                  size: SaButtonSize.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.insights.isSaving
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
        SaTextField(
          key: const Key('shell.decisions.topicField'),
          controller: _topicCtrl,
          labelWidget: const Text('定论主题'),
          hint: '例如：接口鉴权规范 / 错误处理要求',
        ),
        const SizedBox(height: 10),
        SaTextField(
          key: const Key('shell.decisions.quoteField'),
          controller: _quoteCtrl,
          labelWidget: const Text('定论内容'),
          hint: '输入明确的约定规则或禁止事项…',
          minLines: 2,
          maxLines: 4,
        ),
        const SizedBox(height: 10),
        SaSelect<String>(
          key: const Key('shell.decisions.scopeSelect'),
          labelWidget: const Text('适用项目范围'),
          options: [
            for (final entry in (scopeItems).entries)
              SaSelectOption<String>(value: entry.value, label: entry.key),
          ],
          value: scopeItems.containsValue(_selectedScope) ? _selectedScope : '',
          onChangedNullable: (v) {
            if (v != null) {
              setState(() => _selectedScope = v);
            }
          },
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
            SaButton.custom(
              key: const Key('shell.decisions.addDecidedButton'),
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: insights.isSaving ? null : () => _submit('decided'),
              child: Text(insights.isSaving ? '保存中…' : '保存为「已定论」'),
            ),
            SaButton.custom(
              key: const Key('shell.decisions.addWontDoButton'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: insights.isSaving ? null : () => _submit('wont_do'),
              child: const Text('保存为「明确不做」'),
            ),
            SaButton.custom(
              key: const Key('shell.decisions.cancelEditButton'),
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: insights.isSaving ? null : widget.onCancel,
              child: const Text('取消编辑'),
            ),
          ],
        ),
      ],
    );
  }
}
