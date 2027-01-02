import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/search/structured_search_query.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/list_page_scaffold.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../state/artifact_search_query.dart';
import '../../state/ticket_board_cubit.dart';
import '../../state/ticket_detail_bloc.dart';
import '../inspector/artifact_detail_dialog.dart';
import '../inspector/artifact_search_bar.dart';

/// Cross-ticket Deliverables Library (`NavSection.artifacts`) aligned with the
/// Tasks & Plans list shell (`maxWidth: 1020`, quiet status summary, single-row
/// toolbar, and hairline-separated table rows).
///
/// Aggregates formal deliverables across tickets and plans (excluding internal
/// `handoff` records), supports GitHub-style structured query search & faceted
/// autocomplete via [ArtifactSearchBar], previews files in Right Dock, and
/// jumps back to originating tickets or plans.
class DeliverablesLibraryView extends StatefulWidget {
  final TicketBoardState board;
  final TicketDetailState detail;
  final String? Function(String roleName)? avatarForRole;
  final FocusNode? searchFocusNode;

  const DeliverablesLibraryView({
    super.key,
    required this.board,
    required this.detail,
    this.avatarForRole,
    this.searchFocusNode,
  });

  @override
  State<DeliverablesLibraryView> createState() =>
      _DeliverablesLibraryViewState();
}

/// Test-only counters for verifying memoization hit rates in widget tests.
/// Incremented only inside `assert(...)` so release builds have zero overhead.
@visibleForTesting
int debugDeliverablesProjectMapComputeCount = 0;

@visibleForTesting
int debugDeliverablesSearchMergeComputeCount = 0;

@visibleForTesting
int debugDeliverablesKindCountsComputeCount = 0;

@visibleForTesting
int debugDeliverablesFilterComputeCount = 0;

@visibleForTesting
void debugResetDeliverablesMemoCounters() {
  debugDeliverablesProjectMapComputeCount = 0;
  debugDeliverablesSearchMergeComputeCount = 0;
  debugDeliverablesKindCountsComputeCount = 0;
  debugDeliverablesFilterComputeCount = 0;
}

class _DeliverablesLibraryViewState extends State<DeliverablesLibraryView> {
  String _searchQuery = '';
  String _kindFilter = 'all'; // 'all' | 'curated' | 'doc' | 'code' | 'pr'
  bool _requestScheduled = false;
  bool _searchSyncScheduled = false;
  String _lastDispatchedRemoteQuery = '';
  String _lastDispatchedProjectScope = '';

  // Instance-level memoization caches for derived collections in build().
  List<TicketSummary>? _cachedTickets;
  Map<String, String>? _cachedTicketProjectById;

  List<DeliverableView>? _cachedGlobalDeliverables;
  List<DeliverableView>? _cachedNonHandoff;
  List<DeliverableView>? _cachedLibraryNonHandoff;
  String? _cachedLibraryScope;
  Map<String, String>? _cachedLibraryTicketProjectById;
  List<DeliverableView>? _cachedLibraryArtifacts;

  String? _cachedParsedQueryRaw;
  StructuredSearchQuery? _cachedParsedQuery;
  String? _cachedRemoteQuery;

  List<DeliverableView>? _cachedSearchLibraryArtifacts;
  List<DeliverableView>? _cachedSearchRemoteArtifacts;
  Map<String, String>? _cachedSearchTicketProjectById;
  String? _cachedSearchQuery;
  String? _cachedSearchScope;
  List<ArtifactSearchMatch>? _cachedSearchMatches;

  List<ArtifactSearchMatch>? _cachedCountsSearchMatches;
  ({int curated, int doc, int code, int pr})? _cachedKindCounts;

  List<ArtifactSearchMatch>? _cachedFilteredSearchMatches;
  String? _cachedFilteredKind;
  List<ArtifactSearchMatch>? _cachedFiltered;
  bool _cachedHasBodyMatches = false;

  @override
  void initState() {
    super.initState();
    _maybeRequestGlobalDeliverables();
  }

  @override
  void didUpdateWidget(covariant DeliverablesLibraryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _maybeRequestGlobalDeliverables();
  }

  static bool _isPr(DeliverableView d) => d.pr != null || d.kind == 'pr';

  static bool _isCodeOrFile(DeliverableView d) =>
      !_isPr(d) &&
      (d.kind == 'diff' ||
          d.hasDiffTargets ||
          d.kind == 'file' ||
          (d.allFilePaths.isNotEmpty &&
              d.kind != 'document' &&
              d.kind != 'report' &&
              d.kind != 'plan_doc'));

  static bool _isDoc(DeliverableView d) =>
      !_isPr(d) &&
      !_isCodeOrFile(d) &&
      (d.kind == 'summary' ||
          d.kind == 'plan_doc' ||
          d.kind == 'document' ||
          d.kind == 'report');

  static bool _matchesKindFilter(DeliverableView d, String filter) =>
      switch (filter) {
        'curated' => d.curated,
        'doc' => _isDoc(d),
        'code' => _isCodeOrFile(d),
        'pr' => _isPr(d),
        _ => true,
      };

  void _dispatchRemoteSearch(
    String? remoteQuery,
    String? projectScope, {
    bool immediate = false,
    bool force = false,
  }) {
    final normQuery = remoteQuery?.trim() ?? '';
    final normProject = projectScope?.trim() ?? '';
    _lastDispatchedRemoteQuery = normQuery;
    _lastDispatchedProjectScope = normProject;
    final bloc = context.read<TicketDetailBloc?>();
    if (bloc == null) return;
    if (normQuery.isEmpty) {
      bloc.add(const DeliverableSearchCleared());
    } else {
      bloc.add(
        DeliverableSearchChanged(
          query: normQuery,
          project: normProject.isEmpty ? null : normProject,
          immediate: immediate,
          force: force,
        ),
      );
    }
  }

  void _scheduleRemoteSearchSync(String? remoteQuery, String? projectScope) {
    final normQuery = remoteQuery?.trim() ?? '';
    final normProject = projectScope?.trim() ?? '';
    if (normQuery == _lastDispatchedRemoteQuery &&
        (normQuery.isEmpty || normProject == _lastDispatchedProjectScope)) {
      return;
    }
    if (_searchSyncScheduled) return;
    _searchSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _searchSyncScheduled = false;
      if (!mounted) return;
      final boardCubit = context.read<TicketBoardCubit?>();
      final currentRaw = boardCubit?.state.artifactsSearchQuery ?? _searchQuery;
      final currentParsed = parseArtifactSearchQuery(currentRaw);
      final currentRemote = extractDeliverableRemoteSearchQuery(currentParsed);
      final currentScope = widget.board.selectedProjectScope?.trim();
      final nextQuery = currentRemote?.trim() ?? '';
      final nextProject = currentScope?.trim() ?? '';
      if (nextQuery == _lastDispatchedRemoteQuery &&
          (nextQuery.isEmpty || nextProject == _lastDispatchedProjectScope)) {
        return;
      }
      _dispatchRemoteSearch(currentRemote, currentScope);
    });
  }

  void _maybeRequestGlobalDeliverables() {
    final detail = widget.detail;
    final hasLoaded =
        detail.globalDeliverablesLoaded || detail.globalDeliverables.isNotEmpty;
    final needsLoad = !hasLoaded || detail.globalDeliverablesStale;
    if (_requestScheduled ||
        detail.loadingGlobalDeliverables ||
        detail.globalDeliverablesError != null ||
        !needsLoad) {
      return;
    }
    _requestScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _requestScheduled = false;
      if (!mounted) return;
      final d = widget.detail;
      final loaded =
          d.globalDeliverablesLoaded || d.globalDeliverables.isNotEmpty;
      if (d.loadingGlobalDeliverables ||
          d.globalDeliverablesError != null ||
          (loaded && !d.globalDeliverablesStale)) {
        return;
      }
      context.read<TicketDetailBloc?>()?.add(
        const GlobalDeliverablesRequested(),
      );
    });
  }

  Widget _buildTruncationFooter(BuildContext context, AppThemeData theme) {
    final sa = context.saTokens;
    return Container(
      key: const Key('shell.rightPanel.artifactsTruncated'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              '仅显示最近 ${widget.detail.globalDeliverables.length} 条产物',
              style: buildMonoTextStyle(
                fontSize: 11.5,
                color: sa.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          SaButton.custom(
            key: const Key('shell.rightPanel.artifactsLoadMore'),
            variant: SaButtonVariant.outline,
            size: SaButtonSize.xs,
            mainAxisSize: MainAxisSize.min,
            onPressed: widget.detail.loadingGlobalDeliverables
                ? null
                : () => context.read<TicketDetailBloc?>()?.add(
                    GlobalDeliverablesRequested(
                      limit:
                          widget.detail.globalDeliverables.length +
                          TicketDetailBloc.globalDeliverablesLimit,
                    ),
                  ),
            child: const Text('加载更多'),
          ),
        ],
      ),
    );
  }

  Widget _buildRemoteSearchErrorBanner(
    BuildContext context,
    String errorMessage,
    VoidCallback onRetry,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AsyncErrorCard(
        key: const Key('shell.rightPanel.artifactsSearchError'),
        title: '产物正文搜索失败（已保留本地元数据匹配）',
        message: errorMessage,
        inlineAction: true,
        retryButtonKey: const Key('shell.rightPanel.artifactsSearchRetry'),
        onRetry: onRetry,
      ),
    );
  }

  Map<String, String> _resolveTicketProjectMap(List<TicketSummary> tickets) {
    final cached = _cachedTicketProjectById;
    if (cached != null && identical(_cachedTickets, tickets)) {
      return cached;
    }
    assert(() {
      debugDeliverablesProjectMapComputeCount++;
      return true;
    }());
    final computed = buildTicketProjectMap(tickets);
    _cachedTickets = tickets;
    _cachedTicketProjectById = computed;
    return computed;
  }

  List<DeliverableView> _resolveLibraryArtifacts({
    required List<DeliverableView> globalDeliverables,
    required String? normalizedScope,
    required Map<String, String> ticketProjectById,
    required String? Function(DeliverableView) resolveProject,
  }) {
    final List<DeliverableView> nonHandoff;
    final cachedNonHandoff = _cachedNonHandoff;
    if (cachedNonHandoff != null &&
        identical(_cachedGlobalDeliverables, globalDeliverables)) {
      nonHandoff = cachedNonHandoff;
    } else {
      nonHandoff = globalDeliverables
          .where((d) => d.kind != 'handoff')
          .toList();
      _cachedGlobalDeliverables = globalDeliverables;
      _cachedNonHandoff = nonHandoff;
    }

    final cachedLibrary = _cachedLibraryArtifacts;
    if (cachedLibrary != null &&
        identical(_cachedLibraryNonHandoff, nonHandoff) &&
        _cachedLibraryScope == normalizedScope &&
        identical(_cachedLibraryTicketProjectById, ticketProjectById)) {
      return cachedLibrary;
    }

    final computed = normalizedScope == null
        ? nonHandoff
        : nonHandoff
              .where(
                (d) =>
                    (resolveProject(d) ?? '').toLowerCase() ==
                    normalizedScope.toLowerCase(),
              )
              .toList();
    _cachedLibraryNonHandoff = nonHandoff;
    _cachedLibraryScope = normalizedScope;
    _cachedLibraryTicketProjectById = ticketProjectById;
    _cachedLibraryArtifacts = computed;
    return computed;
  }

  (StructuredSearchQuery, String?) _resolveParsedQuery(String activeQuery) {
    final cached = _cachedParsedQuery;
    if (cached != null && _cachedParsedQueryRaw == activeQuery) {
      return (cached, _cachedRemoteQuery);
    }
    final parsed = parseArtifactSearchQuery(activeQuery);
    final remote = extractDeliverableRemoteSearchQuery(parsed);
    _cachedParsedQueryRaw = activeQuery;
    _cachedParsedQuery = parsed;
    _cachedRemoteQuery = remote;
    return (parsed, remote);
  }

  List<ArtifactSearchMatch> _resolveSearchMatches({
    required StructuredSearchQuery parsedQuery,
    required String activeQuery,
    required List<DeliverableView> libraryArtifacts,
    required List<DeliverableView> remoteArtifacts,
    required Map<String, String> ticketProjectById,
    required String? normalizedScope,
    required String? Function(DeliverableView) resolveProject,
  }) {
    final cached = _cachedSearchMatches;
    if (cached != null &&
        identical(_cachedSearchLibraryArtifacts, libraryArtifacts) &&
        identical(_cachedSearchRemoteArtifacts, remoteArtifacts) &&
        identical(_cachedSearchTicketProjectById, ticketProjectById) &&
        _cachedSearchQuery == activeQuery &&
        _cachedSearchScope == normalizedScope) {
      return cached;
    }
    assert(() {
      debugDeliverablesSearchMergeComputeCount++;
      return true;
    }());
    final computed = mergeArtifactSearchMatches(
      query: parsedQuery,
      localArtifacts: libraryArtifacts,
      remoteArtifacts: remoteArtifacts,
      resolveProject: resolveProject,
      projectScope: normalizedScope,
    );
    _cachedSearchLibraryArtifacts = libraryArtifacts;
    _cachedSearchRemoteArtifacts = remoteArtifacts;
    _cachedSearchTicketProjectById = ticketProjectById;
    _cachedSearchQuery = activeQuery;
    _cachedSearchScope = normalizedScope;
    _cachedSearchMatches = computed;
    return computed;
  }

  ({int curated, int doc, int code, int pr}) _resolveKindCounts(
    List<ArtifactSearchMatch> searchMatches,
  ) {
    final cached = _cachedKindCounts;
    if (cached != null &&
        identical(_cachedCountsSearchMatches, searchMatches)) {
      return cached;
    }
    assert(() {
      debugDeliverablesKindCountsComputeCount++;
      return true;
    }());
    var curated = 0;
    var doc = 0;
    var code = 0;
    var pr = 0;
    for (final match in searchMatches) {
      final d = match.deliverable;
      if (d.curated) curated++;
      if (_isPr(d)) {
        pr++;
      } else if (_isCodeOrFile(d)) {
        code++;
      } else if (_isDoc(d)) {
        doc++;
      }
    }
    final computed = (curated: curated, doc: doc, code: code, pr: pr);
    _cachedCountsSearchMatches = searchMatches;
    _cachedKindCounts = computed;
    return computed;
  }

  (List<ArtifactSearchMatch>, bool) _resolveFiltered(
    List<ArtifactSearchMatch> searchMatches,
    String kindFilter,
  ) {
    final cached = _cachedFiltered;
    if (cached != null &&
        identical(_cachedFilteredSearchMatches, searchMatches) &&
        _cachedFilteredKind == kindFilter) {
      return (cached, _cachedHasBodyMatches);
    }
    assert(() {
      debugDeliverablesFilterComputeCount++;
      return true;
    }());
    final List<ArtifactSearchMatch> filtered;
    var hasBodyMatches = false;
    if (kindFilter == 'all') {
      filtered = searchMatches;
      for (final match in filtered) {
        if (match.matchedByBody) {
          hasBodyMatches = true;
          break;
        }
      }
    } else {
      filtered = <ArtifactSearchMatch>[];
      for (final match in searchMatches) {
        if (_matchesKindFilter(match.deliverable, kindFilter)) {
          filtered.add(match);
          if (match.matchedByBody) {
            hasBodyMatches = true;
          }
        }
      }
    }
    _cachedFilteredSearchMatches = searchMatches;
    _cachedFilteredKind = kindFilter;
    _cachedFiltered = filtered;
    _cachedHasBodyMatches = hasBodyMatches;
    return (filtered, hasBodyMatches);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final sa = context.saTokens;
    final ticketProjectById = _resolveTicketProjectMap(widget.board.tickets);
    String? resolveProject(DeliverableView d) =>
        resolveDeliverableProject(d, ticketProjectById: ticketProjectById);

    final scope = widget.board.selectedProjectScope?.trim();
    final normalizedScope = (scope != null && scope.isNotEmpty) ? scope : null;
    final libraryArtifacts = _resolveLibraryArtifacts(
      globalDeliverables: widget.detail.globalDeliverables,
      normalizedScope: normalizedScope,
      ticketProjectById: ticketProjectById,
      resolveProject: resolveProject,
    );

    final boardCubit = context.read<TicketBoardCubit?>();
    final cubitArtifactsQuery = context.select(
      (TicketBoardCubit? c) => c?.state.artifactsSearchQuery,
    );
    final activeQuery = cubitArtifactsQuery ?? _searchQuery;
    void updateQuery(String q) {
      if (boardCubit != null) {
        boardCubit.artifactsSearchChanged(q);
      } else {
        setState(() => _searchQuery = q);
      }
      final nextParsed = parseArtifactSearchQuery(q);
      final nextRemote = extractDeliverableRemoteSearchQuery(nextParsed);
      _dispatchRemoteSearch(nextRemote, normalizedScope);
    }

    void clearAllFilters() {
      if (_kindFilter != 'all') {
        setState(() => _kindFilter = 'all');
      }
      updateQuery('');
    }

    final (parsedQuery, remoteQuery) = _resolveParsedQuery(activeQuery);
    _scheduleRemoteSearchSync(remoteQuery, normalizedScope);

    final remoteMatchesActiveQuery =
        remoteQuery != null &&
        widget.detail.deliverableSearchQuery == remoteQuery &&
        (widget.detail.deliverableSearchProject ?? '') ==
            (normalizedScope ?? '');
    final isRemoteSearchInFlight =
        remoteQuery != null &&
        (!remoteMatchesActiveQuery || widget.detail.searchingDeliverables);
    final remoteSearchError = remoteMatchesActiveQuery
        ? widget.detail.deliverableSearchError
        : null;
    final remoteArtifacts = remoteMatchesActiveQuery
        ? widget.detail.deliverableSearchResults
        : const <DeliverableView>[];

    final searchMatches = _resolveSearchMatches(
      parsedQuery: parsedQuery,
      activeQuery: activeQuery,
      libraryArtifacts: libraryArtifacts,
      remoteArtifacts: remoteArtifacts,
      ticketProjectById: ticketProjectById,
      normalizedScope: normalizedScope,
      resolveProject: resolveProject,
    );
    final (filtered, hasBodyMatches) = _resolveFiltered(
      searchMatches,
      _kindFilter,
    );
    final hasAnyFilter = parsedQuery.hasActiveFilters || _kindFilter != 'all';
    final totalCount = math.max(libraryArtifacts.length, searchMatches.length);

    final kindCounts = _resolveKindCounts(searchMatches);
    final curatedCount = kindCounts.curated;
    final docCount = kindCounts.doc;
    final codeCount = kindCounts.code;
    final prCount = kindCounts.pr;

    final deliverablesError = widget.detail.globalDeliverablesError;
    void retryDeliverables() => context.read<TicketDetailBloc?>()?.add(
      const GlobalDeliverablesRequested(),
    );
    void retryRemoteSearch() {
      if (remoteQuery == null) return;
      _dispatchRemoteSearch(
        remoteQuery,
        normalizedScope,
        immediate: true,
        force: true,
      );
    }

    String buildMatchStatusMessage() {
      final base = widget.detail.globalDeliverablesHasMore
          ? '匹配 ${filtered.length} / $totalCount（仅含最近 ${widget.detail.globalDeliverables.length} 条）'
          : '匹配 ${filtered.length} / $totalCount';
      if (remoteQuery == null) return base;
      if (isRemoteSearchInFlight) {
        return filtered.isEmpty ? '正在搜索产物正文…' : '$base · 正在搜索产物正文…';
      }
      if (remoteSearchError != null) {
        return '$base · 正文搜索失败';
      }
      return '$base · 已包含产物正文搜索';
    }

    final monoMuted = buildMonoTextStyle(
      fontSize: 11.5,
      height: 1.3,
      color: sa.onSurfaceVariant,
    );

    final searchBar = ArtifactSearchBar(
      query: activeQuery,
      artifacts: libraryArtifacts,
      resolveProject: resolveProject,
      avatarForRole: widget.avatarForRole,
      focusNode: widget.searchFocusNode,
      onQueryChanged: updateQuery,
    );

    final kindFilterBar = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SegmentedPillControl<String>(
        items: const [
          SegmentedPillItem<String>(
            value: 'all',
            label: '全部',
            key: Key('artifacts.kindFilter.all'),
          ),
          SegmentedPillItem<String>(
            value: 'curated',
            label: '精选',
            key: Key('artifacts.kindFilter.curated'),
          ),
          SegmentedPillItem<String>(
            value: 'doc',
            label: '文档',
            key: Key('artifacts.kindFilter.doc'),
          ),
          SegmentedPillItem<String>(
            value: 'code',
            label: '代码与文件',
            key: Key('artifacts.kindFilter.code'),
          ),
          SegmentedPillItem<String>(
            value: 'pr',
            label: 'PR',
            key: Key('artifacts.kindFilter.pr'),
          ),
        ],
        selected: _kindFilter,
        onSelected: (v) => setState(() => _kindFilter = v),
      ),
    );

    final refreshButton = AppTooltip(
      message: '刷新交付物库',
      child: FocusableInteractiveControl(
        key: const Key('shell.rightPanel.artifactsRefresh'),
        semanticLabel: '刷新交付物库',
        borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
        onTap: widget.detail.loadingGlobalDeliverables
            ? null
            : () {
                context.read<TicketDetailBloc?>()?.add(
                  const GlobalDeliverablesRequested(),
                );
                if (remoteQuery != null) {
                  retryRemoteSearch();
                }
              },
        builder: (_, hovered, focused) => SaAnimatedSurface(
          baseColor: sa.surface,
          color: hovered ? sa.surfaceContainerHigh : sa.surfaceContainer,
          borderColor: focused ? sa.outline : sa.outlineVariant,
          borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
          width: 30,
          height: 30,
          child: Center(
            child: Icon(
              LucideIcons.refreshCw,
              size: 13.5,
              color: hovered ? sa.onSurface : sa.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );

    final leadingBannerCount =
        (deliverablesError != null ? 1 : 0) +
        (remoteSearchError != null ? 1 : 0);

    const colKindWidth = 96.0;
    const colRoleWidth = 104.0;
    const colActionsWidth = 80.0;
    const colUpdatedWidth = 84.0;
    const colGap = 16.0;

    final headerStyle = SaTypography.labelSm.copyWith(
      fontSize: 12,
      color: sa.onSurfaceVariant,
      fontWeight: SaTypography.weightMedium,
    );

    return ListPageScaffold(
      key: const Key('shell.rightPanel.artifactsTab'),
      title: '产物',
      subtitle: '跨任务与计划沉淀的正式交付物与产出文档。',
      headerTrailing: refreshButton,
      metrics: [
        ListPageMetric(
          dotKind: curatedCount > 0 ? SaStatusKind.pending : SaStatusKind.idle,
          count: curatedCount,
          label: '精选',
          countColor: sa.tertiary,
        ),
        ListPageMetric(
          dotKind: codeCount > 0 ? SaStatusKind.verified : null,
          count: codeCount,
          label: '代码与文件',
          countColor: sa.secondary,
        ),
        ListPageMetric(
          count: docCount,
          label: '文档与报告',
          countColor: sa.onSurface,
        ),
        ListPageMetric(count: prCount, label: 'PR', countColor: sa.onSurface),
      ],
      summaryTrailing: hasAnyFilter
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isRemoteSearchInFlight) ...[
                  const SizedBox(
                    key: Key('shell.rightPanel.artifactsSearching'),
                    width: 10,
                    height: 10,
                    child: ExcludeSemantics(
                      child: SaSpinner(size: SaSpinnerSize.sm),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: SearchResultStatus(
                    message: buildMatchStatusMessage(),
                    textKey: const Key('shell.rightPanel.artifactsMatchCount'),
                    style: monoMuted.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (hasBodyMatches && !isRemoteSearchInFlight) ...[
                  const SizedBox(width: 8),
                  const SaBadge(
                    key: Key('shell.rightPanel.artifactsBodyMatchBadge'),
                    label: '正文匹配',
                    variant: SaBadgeVariant.neutral,
                  ),
                ],
              ],
            )
          : Text(
              '共 ${libraryArtifacts.length} 项',
              style: monoMuted.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
      searchBar: searchBar,
      filterBar: kindFilterBar,
      tableHeaderBuilder: (_, layout) {
        if (!layout.showHeaderAndPrimaryCol ||
            filtered.isEmpty ||
            (widget.detail.loadingGlobalDeliverables &&
                libraryArtifacts.isEmpty)) {
          return const SizedBox.shrink();
        }
        final colSourceWidth = layout.innerWidth >= 840 ? 168.0 : 140.0;
        return Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: sa.outlineVariant)),
          ),
          child: Row(
            children: [
              Expanded(child: Text('产物', style: headerStyle)),
              const SizedBox(width: colGap),
              SizedBox(
                width: colKindWidth,
                child: Text('类型', style: headerStyle),
              ),
              const SizedBox(width: colGap),
              SizedBox(
                width: colSourceWidth,
                child: Text('来源', style: headerStyle),
              ),
              if (layout.showSecondaryCol) ...[
                const SizedBox(width: colGap),
                SizedBox(
                  width: colRoleWidth,
                  child: Text('角色', style: headerStyle),
                ),
              ],
              if (layout.showMetaCols) ...[
                const SizedBox(width: colGap),
                SizedBox(
                  width: colActionsWidth,
                  child: Text(
                    '操作',
                    textAlign: TextAlign.right,
                    style: headerStyle,
                  ),
                ),
                const SizedBox(width: colGap),
                SizedBox(
                  width: colUpdatedWidth,
                  child: Text(
                    '更新',
                    textAlign: TextAlign.right,
                    style: headerStyle,
                  ),
                ),
              ],
            ],
          ),
        );
      },
      bodyBuilder: (_, layout) {
        final colSourceWidth = layout.innerWidth >= 840 ? 168.0 : 140.0;
        if (widget.detail.loadingGlobalDeliverables &&
            libraryArtifacts.isEmpty) {
          return ListView(
            padding: EdgeInsets.fromLTRB(
              layout.outerPad,
              0,
              layout.outerPad,
              layout.outerPad,
            ),
            children: [
              ListPageScaffold.centered(
                1020,
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 36),
                  child: Center(
                    child: AsyncLoadingIndicator(label: '正在加载产物库…'),
                  ),
                ),
              ),
            ],
          );
        }
        if (deliverablesError != null && libraryArtifacts.isEmpty) {
          return ListView(
            padding: EdgeInsets.fromLTRB(
              layout.outerPad,
              0,
              layout.outerPad,
              layout.outerPad,
            ),
            children: [
              ListPageScaffold.centered(
                1020,
                AsyncErrorCard(
                  key: const Key('shell.rightPanel.artifactsError'),
                  title: '加载产物库失败',
                  message: deliverablesError,
                  retryButtonKey: const Key('shell.rightPanel.artifactsRetry'),
                  onRetry: retryDeliverables,
                ),
              ),
            ],
          );
        }
        if (filtered.isEmpty) {
          return ListView(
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
                    if (deliverablesError != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: AsyncErrorCard(
                          key: const Key('shell.rightPanel.artifactsError'),
                          title: '刷新产物库失败',
                          message: deliverablesError,
                          inlineAction: true,
                          retryButtonKey: const Key(
                            'shell.rightPanel.artifactsRetry',
                          ),
                          onRetry: retryDeliverables,
                        ),
                      ),
                    if (remoteSearchError != null)
                      _buildRemoteSearchErrorBanner(
                        context,
                        remoteSearchError,
                        retryRemoteSearch,
                      ),
                    if (isRemoteSearchInFlight)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 36),
                        child: Center(
                          child: AsyncLoadingIndicator(label: '正在搜索产物正文…'),
                        ),
                      )
                    else
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ListPageEmptyState(
                            title: libraryArtifacts.isEmpty && !hasAnyFilter
                                ? (widget.detail.globalDeliverablesHasMore
                                      ? '最近 ${widget.detail.globalDeliverables.length} 条产物中暂无匹配项'
                                      : '还没有产物')
                                : (remoteQuery != null
                                      ? (remoteSearchError != null
                                            ? '本地元数据中暂无匹配项（产物正文搜索失败）'
                                            : '没有匹配当前筛选条件的产物（已包含产物正文搜索）')
                                      : (widget.detail.globalDeliverablesHasMore
                                            ? '最近 ${widget.detail.globalDeliverables.length} 条产物中暂无匹配项'
                                            : '没有匹配当前筛选条件的产物')),
                            action:
                                (libraryArtifacts.isNotEmpty || hasAnyFilter)
                                ? SaButton.custom(
                                    key: const Key(
                                      'shell.rightPanel.artifactsClearFilters',
                                    ),
                                    variant: SaButtonVariant.outline,
                                    size: SaButtonSize.xs,
                                    mainAxisSize: MainAxisSize.min,
                                    onPressed: clearAllFilters,
                                    child: const Text('清除筛选'),
                                  )
                                : null,
                          ),
                          if (widget.detail.globalDeliverablesHasMore)
                            _buildTruncationFooter(context, theme),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          );
        }
        return ListView.builder(
          padding: EdgeInsets.fromLTRB(
            layout.outerPad,
            0,
            layout.outerPad,
            layout.outerPad,
          ),
          itemCount:
              filtered.length +
              leadingBannerCount +
              (widget.detail.globalDeliverablesHasMore ? 1 : 0),
          itemBuilder: (context, index) {
            var cursor = index;
            if (deliverablesError != null) {
              if (cursor == 0) {
                return ListPageScaffold.centered(
                  1020,
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: AsyncErrorCard(
                      key: const Key('shell.rightPanel.artifactsError'),
                      title: '刷新产物库失败',
                      message: deliverablesError,
                      inlineAction: true,
                      retryButtonKey: const Key(
                        'shell.rightPanel.artifactsRetry',
                      ),
                      onRetry: retryDeliverables,
                    ),
                  ),
                );
              }
              cursor--;
            }
            if (remoteSearchError != null) {
              if (cursor == 0) {
                return ListPageScaffold.centered(
                  1020,
                  _buildRemoteSearchErrorBanner(
                    context,
                    remoteSearchError,
                    retryRemoteSearch,
                  ),
                );
              }
              cursor--;
            }
            if (cursor == filtered.length) {
              return ListPageScaffold.centered(
                1020,
                _buildTruncationFooter(context, theme),
              );
            }
            final match = filtered[cursor];
            final d = match.deliverable;
            return ListPageScaffold.centered(
              1020,
              Container(
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: sa.outlineVariant)),
                ),
                child: _DeliverableTableRow(
                  key: ValueKey(d.reportId),
                  deliverable: d,
                  matchedByBody: match.matchedByBody,
                  colKindWidth: colKindWidth,
                  colSourceWidth: colSourceWidth,
                  colRoleWidth: colRoleWidth,
                  colActionsWidth: colActionsWidth,
                  colUpdatedWidth: colUpdatedWidth,
                  colGap: colGap,
                  showHeaderAndSource: layout.showHeaderAndPrimaryCol,
                  showRoleCol: layout.showSecondaryCol,
                  showMetaCols: layout.showMetaCols,
                  onOpenFilePath: (p) => openArtifactFileInDock(
                    context,
                    d,
                    p,
                    project: resolveProject(d),
                  ),
                  onJumpToSource: d.canJumpToSource
                      ? () => jumpToArtifactSource(context, d)
                      : null,
                  onTap: () => showArtifactDetailDialog(
                    context,
                    d,
                    onOpenFilePath: (p) => openArtifactFileInDock(
                      context,
                      d,
                      p,
                      project: resolveProject(d),
                    ),
                    onJumpToSource: d.canJumpToSource
                        ? () => jumpToArtifactSource(context, d)
                        : null,
                    onJumpToPlan: (d.hasSourceTicket && d.hasSourcePlan)
                        ? () => jumpToArtifactPlan(context, d)
                        : null,
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _DeliverableTableRow extends StatelessWidget {
  final DeliverableView deliverable;
  final bool matchedByBody;
  final double colKindWidth;
  final double colSourceWidth;
  final double colRoleWidth;
  final double colActionsWidth;
  final double colUpdatedWidth;
  final double colGap;
  final bool showHeaderAndSource;
  final bool showRoleCol;
  final bool showMetaCols;
  final ValueChanged<String>? onOpenFilePath;
  final VoidCallback? onJumpToSource;
  final VoidCallback onTap;

  const _DeliverableTableRow({
    super.key,
    required this.deliverable,
    this.matchedByBody = false,
    required this.colKindWidth,
    required this.colSourceWidth,
    required this.colRoleWidth,
    required this.colActionsWidth,
    required this.colUpdatedWidth,
    required this.colGap,
    required this.showHeaderAndSource,
    required this.showRoleCol,
    required this.showMetaCols,
    this.onOpenFilePath,
    this.onJumpToSource,
    required this.onTap,
  });

  static IconData _iconFor(DeliverableView d) {
    if (d.pr != null || d.kind == 'pr') return LucideIcons.gitPullRequest;
    if (d.kind == 'diff' || d.hasDiffTargets) return LucideIcons.fileDiff;
    if (d.kind == 'summary') return LucideIcons.sparkles;
    if (d.kind == 'file' ||
        (d.allFilePaths.isNotEmpty &&
            d.kind != 'document' &&
            d.kind != 'report' &&
            d.kind != 'plan_doc')) {
      return LucideIcons.fileCode;
    }
    if (d.kind == 'link') return LucideIcons.externalLink;
    return LucideIcons.fileText;
  }

  static String _kindLabelFor(DeliverableView d) {
    if (d.pr != null || d.kind == 'pr') return 'PR';
    if (d.hasDiffTargets) {
      return d.diffTargets.length > 1 ? '${d.diffTargets.length} 仓库' : '代码变更';
    }
    if (d.allFilePaths.isNotEmpty &&
        d.kind != 'document' &&
        d.kind != 'report' &&
        d.kind != 'plan_doc') {
      return '${d.allFilePaths.length} 文件';
    }
    return switch (d.kind) {
      'summary' => '结项总结',
      'plan_doc' => '计划文档',
      'document' => '文档',
      'report' => '报告',
      'file' => '文件',
      'link' => '链接',
      'diff' => '代码变更',
      _ => d.curated ? '精选' : '产物',
    };
  }

  static SaBadgeVariant _kindVariantFor(DeliverableView d) {
    if (d.curated) return SaBadgeVariant.warning;
    if (d.pr != null || d.kind == 'pr') return SaBadgeVariant.success;
    if (d.hasDiffTargets || d.kind == 'diff') return SaBadgeVariant.neutral;
    return SaBadgeVariant.neutral;
  }

  static (String, SaBadgeVariant)? _statusBadgeFor(String status) =>
      switch (status) {
        'waiting' => ('等待确认', SaBadgeVariant.outline),
        'blocked' => ('阻塞', SaBadgeVariant.outline),
        'failed' => ('失败', SaBadgeVariant.error),
        'dropped' => ('已丢弃', SaBadgeVariant.outline),
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final d = deliverable;
    final files = d.allFilePaths;
    final statusBadge = d.status != 'ready' ? _statusBadgeFor(d.status) : null;
    final sourceLabel =
        d.ticketTitle ??
        (d.hasSourceTicket ? d.ticketId : null) ??
        d.planTitle ??
        (d.planSlug != null && d.planSlug!.isNotEmpty
            ? '@plan:${d.planSlug}'
            : null) ??
        '—';
    final metaParts = <String>[
      if (d.project != null && d.project!.isNotEmpty) '@${d.project!}',
      if (d.curated && d.kind != null) _kindLabelFor(d),
      if (!showHeaderAndSource && sourceLabel != '—') sourceLabel,
    ];
    final hoverBg = t.isDark ? t.surfaceContainer : t.surfaceContainerLow;
    final showFolderButton = files.isNotEmpty && onOpenFilePath != null;

    return FocusableInteractiveControl(
      key: Key('shell.inspector.deliverable.${d.reportId}'),
      onTap: onTap,
      borderRadius: BorderRadius.zero,
      builder: (context, hovered, _) => SaAnimatedSurface(
        baseColor: t.surface,
        color: hovered ? hoverBg : t.surface,
        borderWidth: 0,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        child: SelectionContainer.disabled(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Col 1: Icon + title + meta line
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Icon(
                        _iconFor(d),
                        size: 14,
                        color: t.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Flexible(
                                child: Text(
                                  d.title ?? '产物 #${d.reportId}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textHeightBehavior:
                                      SaTypography.textHeightBehavior,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: SaTypography.weightMedium,
                                    color: t.onSurface,
                                    height: 1.35,
                                  ),
                                ),
                              ),
                              if (matchedByBody) ...[
                                const SizedBox(width: 8),
                                SaBadge(
                                  key: Key(
                                    'shell.inspector.deliverable.${d.reportId}.bodyMatch',
                                  ),
                                  label: '正文匹配',
                                  variant: SaBadgeVariant.primary,
                                ),
                              ],
                              if (statusBadge != null) ...[
                                const SizedBox(width: 6),
                                SaBadge(
                                  label: statusBadge.$1,
                                  variant: statusBadge.$2,
                                ),
                              ],
                            ],
                          ),
                          if (metaParts.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              metaParts.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: buildMonoTextStyle(
                                fontSize: 11.5,
                                color: t.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: colGap),
              // Col 2: Kind / curated badge
              SizedBox(
                width: colKindWidth,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: SaBadge(
                    label: d.curated ? '精选' : _kindLabelFor(d),
                    variant: _kindVariantFor(d),
                  ),
                ),
              ),
              // Col 3: Source ticket/plan
              if (showHeaderAndSource) ...[
                SizedBox(width: colGap),
                SizedBox(
                  width: colSourceWidth,
                  child: Text(
                    sourceLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: t.onSurfaceVariant,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
              // Col 4: Role
              if (showRoleCol) ...[
                SizedBox(width: colGap),
                SizedBox(
                  width: colRoleWidth,
                  child: d.role != null && d.role!.isNotEmpty
                      ? Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: SaBadge(
                            label: d.role!,
                            variant: SaBadgeVariant.neutral,
                          ),
                        )
                      : Text(
                          '—',
                          style: buildMonoTextStyle(
                            fontSize: 11.5,
                            color: t.onSurfaceVariant,
                          ),
                        ),
                ),
              ],
              // Col 5: Quick actions & Col 6: Updated
              if (showMetaCols) ...[
                SizedBox(width: colGap),
                SizedBox(
                  width: colActionsWidth,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (d.hasDiffTargets)
                        AppIconButton.compact(
                          key: Key(
                            'shell.inspector.deliverable.${d.reportId}.openDiff',
                          ),
                          semanticLabel: '查看代码变更',
                          tooltip: d.diffTargets.length > 1
                              ? '打开 ${d.diffTargets.length} 个仓库 Diff'
                              : '打开 ${d.diffTargets.first.displayName} Diff',
                          padding: const EdgeInsets.all(4),
                          backgroundColor: t.isDark
                              ? const Color(0x00FFFFFF)
                              : const Color(0x00000000),
                          hoverBackgroundColor: t.isDark
                              ? const Color(0x22FFFFFF)
                              : const Color(0x14000000),
                          onPress: () => openArtifactPrInDiffPanel(
                            context,
                            d,
                            project: d.project,
                          ),
                          child: Icon(
                            LucideIcons.fileDiff,
                            size: 13,
                            color: t.onSurfaceVariant,
                          ),
                        ),
                      if (d.hasDiffTargets &&
                          (showFolderButton || onJumpToSource != null))
                        const SizedBox(width: 4),
                      if (showFolderButton)
                        AppIconButton.compact(
                          key: Key(
                            'shell.inspector.deliverable.${d.reportId}.openFile',
                          ),
                          semanticLabel: '打开关联文件',
                          tooltip:
                              '在右侧面板打开 ${artifactFileBasename(files.first)}',
                          padding: const EdgeInsets.all(4),
                          backgroundColor: t.isDark
                              ? const Color(0x00FFFFFF)
                              : const Color(0x00000000),
                          hoverBackgroundColor: t.isDark
                              ? const Color(0x22FFFFFF)
                              : const Color(0x14000000),
                          onPress: () => onOpenFilePath!(files.first),
                          child: Icon(
                            LucideIcons.folderOpen,
                            size: 13,
                            color: t.onSurfaceVariant,
                          ),
                        ),
                      if (showFolderButton && onJumpToSource != null)
                        const SizedBox(width: 4),
                      if (onJumpToSource != null)
                        AppIconButton.compact(
                          key: Key(
                            'shell.inspector.deliverable.${d.reportId}.jumpToSource',
                          ),
                          semanticLabel: d.hasSourceTicket
                              ? '跳转到原任务会话'
                              : '跳转到所属计划',
                          padding: const EdgeInsets.all(4),
                          backgroundColor: t.isDark
                              ? const Color(0x00FFFFFF)
                              : const Color(0x00000000),
                          hoverBackgroundColor: t.isDark
                              ? const Color(0x22FFFFFF)
                              : const Color(0x14000000),
                          onPress: onJumpToSource,
                          child: Icon(
                            LucideIcons.arrowUpRight,
                            size: 13,
                            color: t.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                SizedBox(width: colGap),
                SizedBox(
                  width: colUpdatedWidth,
                  child: Text(
                    formatTimestampShort(d.at),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    softWrap: false,
                    style: buildMonoTextStyle(
                      fontSize: 12,
                      color: t.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
