import 'dart:math' as math;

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
import '../../../core/widgets/stage_scaffold.dart';
import '../../../core/widgets/structured_search_bar.dart';
import 'memory_editor_dialog.dart';

/// Unified 记忆 (Layered Memory + legacy Decision Log) management stage.
class DecisionsStage extends StatefulWidget {
  const DecisionsStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.insights,
    required this.scrollController,
    this.topicController,
    this.quoteController,
  });

  final HubConnectionState conn;
  final GovernanceState gov;
  final InsightsState insights;
  final ScrollController scrollController;
  final TextEditingController? topicController;
  final TextEditingController? quoteController;

  @override
  State<DecisionsStage> createState() => _DecisionsStageState();
}

class _DecisionsStageState extends State<DecisionsStage> {
  TextEditingController? _ownedTopicController;
  TextEditingController? _ownedQuoteController;

  bool _awaitingSave = false;

  // Legacy decision_log edit state
  int? _editingLegacyId;
  String _selectedLegacyScope = '';
  String? _legacyFormError;

  // List filter query
  String _searchQuery = '';
  final Set<int> _expandedContentIds = {};

  TextEditingController get _topicController =>
      widget.topicController ??
      (_ownedTopicController ??= TextEditingController());
  TextEditingController get _quoteController =>
      widget.quoteController ??
      (_ownedQuoteController ??= TextEditingController());

  @override
  void didUpdateWidget(covariant DecisionsStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_awaitingSave &&
        widget.insights.saveSuccessNonce !=
            oldWidget.insights.saveSuccessNonce) {
      _awaitingSave = false;
      _resetForms();
    } else if (_awaitingSave &&
        !widget.insights.isSaving &&
        (widget.insights.memorySaveError != null ||
            widget.insights.saveError != null)) {
      _awaitingSave = false;
    }
  }

  void _resetForms() {
    _editingLegacyId = null;
    _selectedLegacyScope = '';
    _topicController.clear();
    _quoteController.clear();
    _legacyFormError = null;
    setState(() {});
  }

  @override
  void dispose() {
    _ownedTopicController?.dispose();
    _ownedQuoteController?.dispose();
    super.dispose();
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
        child: FDialog(
          style: style,
          animation: animation,
          constraints: const BoxConstraints(minWidth: 340, maxWidth: 500),
          builder: (_, _) => _PromoteMemoryDialogShell(
            memory: m,
            projects: widget.gov.projects,
            roles: widget.gov.roles,
            profiles: widget.gov.profiles,
          ),
        ),
      ),
    );
  }

  void _startLegacyEdit(DecisionLogEntryView entry) {
    setState(() {
      _editingLegacyId = entry.id;
      _topicController.text = entry.topic;
      _quoteController.text = entry.quote;
      _selectedLegacyScope = entry.scope ?? '';
      _legacyFormError = null;
    });
  }

  void _cancelLegacyEdit() {
    setState(() {
      _editingLegacyId = null;
      _topicController.clear();
      _quoteController.clear();
      _selectedLegacyScope = '';
      _legacyFormError = null;
    });
  }

  void _submitLegacy(String kind) {
    final topic = _topicController.text.trim();
    final quote = _quoteController.text.trim();
    if (topic.isEmpty) {
      setState(() => _legacyFormError = '请填写定论主题');
      return;
    }
    if (quote.isEmpty) {
      setState(() => _legacyFormError = '请填写定论内容');
      return;
    }
    setState(() {
      _legacyFormError = null;
      _awaitingSave = true;
    });
    final scopeVal = _selectedLegacyScope.trim();
    if (_editingLegacyId != null) {
      context.read<InsightsBloc>().add(
        InsightsDecisionUpdated(
          id: _editingLegacyId!,
          kind: kind,
          topic: topic,
          quote: quote,
          scope: scopeVal,
        ),
      );
    } else {
      context.read<InsightsBloc>().add(
        InsightsDecisionAdded(
          kind: kind,
          topic: topic,
          quote: quote,
          scope: scopeVal.isEmpty ? null : scopeVal,
        ),
      );
    }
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
    final visibleMemories = insights.memories
        .where((m) => matchesMemoryEntry(parsedQuery, m))
        .toList();
    final visibleLegacy = insights.decisionLog
        .where((d) => matchesLegacyDecision(parsedQuery, d))
        .toList();

    final availableLegacyScopes = <String>{
      for (final p in widget.gov.projects) p.name,
      for (final d in insights.decisionLog)
        if (d.scope != null && d.scope!.trim().isNotEmpty) d.scope!.trim(),
    }.toList()..sort();
    final legacyScopeItems = <String, String>{
      '全局（所有项目适用）': '',
      for (final s in availableLegacyScopes) s: s,
    };

    return StageScrollBody(
      scrollKey: const Key('shell.decisionsStage'),
      controller: widget.scrollController,
      children: [
        // Stage header: the list is the page, the editor is on demand.
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '记忆',
                    style: theme.typography.body.md.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    memoryScopePriorityHint,
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
            if (isAdmin)
              FButton(
                key: const Key('shell.memories.openEditorButton'),
                variant: FButtonVariant.outline,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: _openMemoryEditor,
                child: const Text('+ 新建记忆'),
              ),
          ],
        ),
        const SizedBox(height: 14),

        if (!isAdmin)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Container(
              key: const Key('shell.readOnlyHint'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.card,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Text(
                '当前为只读视图（仅管理员可新增、编辑、提炼或删除记忆）',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
            ),
          ),

        // Pending promotion candidates from Plans / Agent notes
        if (pendingPromotions.isNotEmpty) ...[
          Container(
            key: const Key('shell.memories.pendingPromotions'),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: theme.colors.primary.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: theme.colors.primary.withValues(alpha: 0.25),
              ),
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
                    Text(
                      '待确认提炼建议 (${pendingPromotions.length})',
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: theme.colors.foreground,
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
                          borderRadius: BorderRadius.circular(8),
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
                                  style: theme.typography.body.xs.copyWith(
                                    fontFamily: 'monospace',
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
                                    onPress: () =>
                                        context.read<InsightsBloc>().add(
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
                                    onPress: () => context
                                        .read<InsightsBloc>()
                                        .add(InsightsMemoryPromoted(id: m.id)),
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

        // Admin Editor: either Legacy decision_log edit mode OR Structured Memory mode
        if (isAdmin && _editingLegacyId != null) ...[
          FCard(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '编辑历史定论 #$_editingLegacyId',
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  FTextField(
                    key: const Key('shell.decisions.topicField'),
                    control: FTextFieldControl.managed(
                      controller: _topicController,
                    ),
                    label: const Text('定论主题'),
                    hint: '例如：接口鉴权规范 / 错误处理要求',
                  ),
                  const SizedBox(height: 8),
                  FTextField.multiline(
                    key: const Key('shell.decisions.quoteField'),
                    control: FTextFieldControl.managed(
                      controller: _quoteController,
                    ),
                    label: const Text('定论内容'),
                    hint: '输入明确的约定规则或禁止事项…',
                    minLines: 2,
                    maxLines: 4,
                  ),
                  const SizedBox(height: 8),
                  FSelect<String>(
                    key: const Key('shell.decisions.scopeSelect'),
                    label: const Text('适用项目范围'),
                    items: legacyScopeItems,
                    control: FSelectControl.lifted(
                      value:
                          legacyScopeItems.containsValue(_selectedLegacyScope)
                          ? _selectedLegacyScope
                          : '',
                      onChange: (v) {
                        if (v != null) {
                          setState(() => _selectedLegacyScope = v);
                        }
                      },
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_legacyFormError != null ||
                      insights.saveError != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colors.destructive.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: theme.colors.destructive.withValues(
                            alpha: 0.35,
                          ),
                        ),
                      ),
                      child: Text(
                        _legacyFormError ?? insights.saveError!,
                        key: const Key('shell.decisions.formError'),
                        style: theme.typography.body.xs.copyWith(
                          color: theme.colors.destructive,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      FButton(
                        key: const Key('shell.decisions.addDecidedButton'),
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: insights.isSaving
                            ? null
                            : () => _submitLegacy('decided'),
                        child: Text(insights.isSaving ? '保存中…' : '保存为「已定论」'),
                      ),
                      const SizedBox(width: 8),
                      FButton(
                        key: const Key('shell.decisions.addWontDoButton'),
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: insights.isSaving
                            ? null
                            : () => _submitLegacy('wont_do'),
                        child: const Text('保存为「明确不做」'),
                      ),
                      const SizedBox(width: 8),
                      FButton(
                        key: const Key('shell.decisions.cancelEditButton'),
                        variant: FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: insights.isSaving ? null : _cancelLegacyEdit,
                        child: const Text('取消编辑'),
                      ),
                    ],
                  ),
                ],
              ),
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
          onQueryChanged: (q) => setState(() => _searchQuery = q),
        ),
        const SizedBox(height: 12),

        if (insights.isLoading &&
            insights.memories.isEmpty &&
            insights.decisionLog.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: FCircularProgress()),
          )
        else if (visibleMemories.isEmpty && visibleLegacy.isEmpty)
          StageEmptyCard(
            icon: FLucideIcons.brain,
            title: parsedQuery.hasActiveFilters ? '没有匹配的记忆记录' : '当前暂无记忆或定论',
            description: '可将跨任务规范、验证设备偏好或工作流约定记录于此；计划执行中的阶段性共识也会在结项时供你提炼留存。',
            action: parsedQuery.hasActiveFilters
                ? FButton(
                    key: const Key('shell.memories.clearFilters'),
                    variant: FButtonVariant.outline,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => setState(() => _searchQuery = ''),
                    child: const Text('清除筛选'),
                  )
                : (isAdmin
                      ? FButton(
                          key: const Key('shell.memories.emptyCreateButton'),
                          variant: FButtonVariant.outline,
                          size: FButtonSizeVariant.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPress: _openMemoryEditor,
                          child: const Text('+ 新建记忆'),
                        )
                      : null),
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
                              style: theme.typography.body.sm.copyWith(
                                fontFamily: 'monospace',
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
                              onPress: () => _openMemoryEditor(m),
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
                                        onPress: () {
                                          controller.hide();
                                          _openPromoteDialog(m);
                                        },
                                      ),
                                    FItem(
                                      key: Key('shell.memories.delete.${m.id}'),
                                      variant: FItemVariant.destructive,
                                      prefix: const Icon(
                                        FLucideIcons.trash2,
                                        size: 14,
                                      ),
                                      title: const Text('删除'),
                                      onPress: () {
                                        controller.hide();
                                        _confirmDeleteMemory(m);
                                      },
                                    ),
                                  ],
                                ),
                              ],
                              builder: (context, controller, _) =>
                                  AppIconButton(
                                    key: Key('shell.memories.moreMenu.${m.id}'),
                                    semanticLabel: '更多操作',
                                    variant: FButtonVariant.ghost,
                                    size: FButtonSizeVariant.xs,
                                    onPress: controller.toggle,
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
                      if (m.content != null && m.content!.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        AnimatedDisclosure(
                          key: ValueKey('memory-content-${m.id}'),
                          expanded: _expandedContentIds.contains(m.id),
                          builder: (_) => Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: tokens.hover,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                m.content!,
                                style: theme.typography.body.xs.copyWith(
                                  height: 1.45,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            onTap: () => setState(() {
                              if (_expandedContentIds.contains(m.id)) {
                                _expandedContentIds.remove(m.id);
                              } else {
                                _expandedContentIds.add(m.id);
                              }
                            }),
                            child: Text(
                              _expandedContentIds.contains(m.id)
                                  ? '收起细节'
                                  : '查看详细内容…',
                              style: theme.typography.body.xs.copyWith(
                                color: theme.colors.primary,
                              ),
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
                            '来源 ${m.sourceKind} · @${m.createdBy}${m.updatedAt > 0 ? ' · ${formatTimestampShort(m.updatedAt, dateOnly: true)}' : ''}',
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
                              onPress: () => _startLegacyEdit(entry),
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
                                      onPress: () {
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
                                    onPress: controller.toggle,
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '提炼为长期确认记忆',
            style: theme.typography.body.md.copyWith(
              fontWeight: FontWeight.w600,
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
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.dangerSurface,
                borderRadius: BorderRadius.circular(6),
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
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              FButton(
                key: Key('shell.memories.promoteCancel.${widget.memory.id}'),
                variant: FButtonVariant.outline,
                size: FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: widget.insights.isSaving ? null : widget.onCancel,
                child: const Text('取消'),
              ),
              const SizedBox(width: 8),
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
    );
  }
}
