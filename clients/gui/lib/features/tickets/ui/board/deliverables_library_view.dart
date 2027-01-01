import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../state/artifact_search_query.dart';
import '../../state/ticket_board_cubit.dart';
import '../../state/ticket_detail_bloc.dart';
import '../inspector/artifact_detail_dialog.dart';
import '../inspector/artifact_search_bar.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Cross-ticket Deliverables Library (`P8b`) hosted inside the unified Work
/// stage (`boardViewMode == 'artifacts'`).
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

class _DeliverablesLibraryViewState extends State<DeliverablesLibraryView> {
  String _searchQuery = '';
  bool _requestScheduled = false;
  bool _searchSyncScheduled = false;
  String _lastDispatchedRemoteQuery = '';
  String _lastDispatchedProjectScope = '';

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
    return Padding(
      key: const Key('shell.rightPanel.artifactsTruncated'),
      padding: const EdgeInsets.only(top: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              '仅显示最近 ${widget.detail.globalDeliverables.length} 条产物',
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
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
    AppThemeData theme,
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

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final ticketProjectById = buildTicketProjectMap(widget.board.tickets);
    String? resolveProject(DeliverableView d) =>
        resolveDeliverableProject(d, ticketProjectById: ticketProjectById);

    final scope = widget.board.selectedProjectScope?.trim();
    final normalizedScope = (scope != null && scope.isNotEmpty) ? scope : null;
    final nonHandoff = widget.detail.globalDeliverables
        .where((d) => d.kind != 'handoff')
        .toList();
    final libraryArtifacts = normalizedScope == null
        ? nonHandoff
        : nonHandoff
              .where(
                (d) =>
                    (resolveProject(d) ?? '').toLowerCase() ==
                    normalizedScope.toLowerCase(),
              )
              .toList();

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

    final parsedQuery = parseArtifactSearchQuery(activeQuery);
    final remoteQuery = extractDeliverableRemoteSearchQuery(parsedQuery);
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

    final filtered = mergeArtifactSearchMatches(
      query: parsedQuery,
      localArtifacts: libraryArtifacts,
      remoteArtifacts: remoteArtifacts,
      resolveProject: resolveProject,
      projectScope: normalizedScope,
    );
    final hasBodyMatches = filtered.any((m) => m.matchedByBody);
    final totalCount = math.max(libraryArtifacts.length, filtered.length);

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

    final leadingBannerCount =
        (deliverablesError != null ? 1 : 0) +
        (remoteSearchError != null ? 1 : 0);

    final sa = context.saTokens;
    return ColoredBox(
      color: sa.surface,
      child: Column(
        key: const Key('shell.rightPanel.artifactsTab'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 14, 24, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: ArtifactSearchBar(
                        query: activeQuery,
                        artifacts: libraryArtifacts,
                        resolveProject: resolveProject,
                        avatarForRole: widget.avatarForRole,
                        focusNode: widget.searchFocusNode,
                        onQueryChanged: updateQuery,
                      ),
                    ),
                    const SizedBox(width: 8),
                    AppIconButton(
                      key: const Key('shell.rightPanel.artifactsRefresh'),
                      semanticLabel: '刷新交付物库',
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      onPress: widget.detail.loadingGlobalDeliverables
                          ? null
                          : () {
                              context.read<TicketDetailBloc?>()?.add(
                                const GlobalDeliverablesRequested(),
                              );
                              if (remoteQuery != null) {
                                retryRemoteSearch();
                              }
                            },
                      child: const Icon(LucideIcons.refreshCw, size: 13),
                    ),
                  ],
                ),
                if (parsedQuery.hasActiveFilters) ...[
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Row(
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
                            textKey: const Key(
                              'shell.rightPanel.artifactsMatchCount',
                            ),
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: theme.colors.mutedForeground,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        if (hasBodyMatches && !isRemoteSearchInFlight) ...[
                          const SizedBox(width: 8),
                          Container(
                            key: const Key(
                              'shell.rightPanel.artifactsBodyMatchBadge',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.statusInfoSurface,
                              borderRadius: BorderRadius.circular(
                                AppVisualTokens.radiusFull,
                              ),
                              border: Border.all(
                                color: tokens.statusInfoBorder,
                              ),
                            ),
                            child: Text(
                              '正文匹配',
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 10.5,
                                height: 1.2,
                                fontWeight: FontWeight.w500,
                                color: tokens.statusInfo,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child:
                widget.detail.loadingGlobalDeliverables &&
                    libraryArtifacts.isEmpty
                ? ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: const [
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: 28),
                        child: Center(
                          child: AsyncLoadingIndicator(label: '正在加载产物库…'),
                        ),
                      ),
                    ],
                  )
                : deliverablesError != null && libraryArtifacts.isEmpty
                ? ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: AsyncErrorCard(
                          key: const Key('shell.rightPanel.artifactsError'),
                          title: '加载产物库失败',
                          message: deliverablesError,
                          retryButtonKey: const Key(
                            'shell.rightPanel.artifactsRetry',
                          ),
                          onRetry: retryDeliverables,
                        ),
                      ),
                    ],
                  )
                : filtered.isEmpty
                ? ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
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
                          theme,
                          remoteSearchError,
                          retryRemoteSearch,
                        ),
                      if (isRemoteSearchInFlight)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 28),
                          child: Center(
                            child: AsyncLoadingIndicator(label: '正在搜索产物正文…'),
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (libraryArtifacts.isEmpty &&
                                  !parsedQuery.hasActiveFilters)
                                widget.detail.globalDeliverablesHasMore
                                    ? SearchResultStatus(
                                        message:
                                            '最近 ${widget.detail.globalDeliverables.length} 条产物中暂无匹配项',
                                        style: theme.typography.body.xs
                                            .copyWith(
                                              color:
                                                  theme.colors.mutedForeground,
                                            ),
                                      )
                                    : Text(
                                        '还没有产物',
                                        style: theme.typography.body.xs
                                            .copyWith(
                                              color:
                                                  theme.colors.mutedForeground,
                                            ),
                                      )
                              else
                                SearchResultStatus(
                                  message: remoteQuery != null
                                      ? (remoteSearchError != null
                                            ? '本地元数据中暂无匹配项（产物正文搜索失败）'
                                            : '没有匹配当前筛选条件的产物（已包含产物正文搜索）')
                                      : (widget.detail.globalDeliverablesHasMore
                                            ? '最近 ${widget.detail.globalDeliverables.length} 条产物中暂无匹配项'
                                            : '没有匹配当前筛选条件的产物'),
                                  style: theme.typography.body.xs.copyWith(
                                    color: theme.colors.mutedForeground,
                                  ),
                                ),
                              if (libraryArtifacts.isNotEmpty ||
                                  parsedQuery.hasActiveFilters) ...[
                                const SizedBox(height: 8),
                                SaButton.custom(
                                  key: const Key(
                                    'shell.rightPanel.artifactsClearFilters',
                                  ),
                                  variant: SaButtonVariant.outline,
                                  size: SaButtonSize.xs,
                                  mainAxisSize: MainAxisSize.min,
                                  onPressed: () => updateQuery(''),
                                  child: const Text('清除筛选'),
                                ),
                              ],
                              if (widget.detail.globalDeliverablesHasMore)
                                _buildTruncationFooter(context, theme),
                            ],
                          ),
                        ),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount:
                        filtered.length +
                        leadingBannerCount +
                        (widget.detail.globalDeliverablesHasMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      var cursor = index;
                      if (deliverablesError != null) {
                        if (cursor == 0) {
                          return Padding(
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
                          );
                        }
                        cursor--;
                      }
                      if (remoteSearchError != null) {
                        if (cursor == 0) {
                          return _buildRemoteSearchErrorBanner(
                            context,
                            theme,
                            remoteSearchError,
                            retryRemoteSearch,
                          );
                        }
                        cursor--;
                      }
                      if (cursor == filtered.length) {
                        return _buildTruncationFooter(context, theme);
                      }
                      final match = filtered[cursor];
                      final d = match.deliverable;
                      return ArtifactListRow(
                        key: ValueKey(d.reportId),
                        deliverable: d,
                        showTicketId: true,
                        matchedByBody: match.matchedByBody,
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
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
