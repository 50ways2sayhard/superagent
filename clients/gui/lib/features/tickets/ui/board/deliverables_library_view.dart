import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../state/artifact_search_query.dart';
import '../../state/ticket_board_cubit.dart';
import '../../state/ticket_detail_bloc.dart';
import '../inspector/artifact_detail_dialog.dart';
import '../inspector/artifact_search_bar.dart';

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

  Widget _buildTruncationFooter(BuildContext context, FThemeData theme) {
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
          FButton(
            key: const Key('shell.rightPanel.artifactsLoadMore'),
            variant: FButtonVariant.outline,
            size: FButtonSizeVariant.xs,
            mainAxisSize: MainAxisSize.min,
            onPress: widget.detail.loadingGlobalDeliverables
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

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final ticketProjectById = buildTicketProjectMap(widget.board.tickets);
    String? resolveProject(DeliverableView d) =>
        resolveDeliverableProject(d, ticketProjectById: ticketProjectById);

    final scope = widget.board.selectedProjectScope?.trim();
    final nonHandoff = widget.detail.globalDeliverables
        .where((d) => d.kind != 'handoff')
        .toList();
    final libraryArtifacts = (scope == null || scope.isEmpty)
        ? nonHandoff
        : nonHandoff
              .where(
                (d) =>
                    (resolveProject(d) ?? '').toLowerCase() ==
                    scope.toLowerCase(),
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
    }

    final parsedQuery = parseArtifactSearchQuery(activeQuery);
    final filtered = libraryArtifacts
        .where(
          (d) => matchesArtifactSearchQuery(
            parsedQuery,
            d,
            resolvedProject: resolveProject(d),
          ),
        )
        .toList();
    final deliverablesError = widget.detail.globalDeliverablesError;
    void retryDeliverables() => context.read<TicketDetailBloc?>()?.add(
      const GlobalDeliverablesRequested(),
    );

    return Column(
      key: const Key('shell.rightPanel.artifactsTab'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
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
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: widget.detail.loadingGlobalDeliverables
                        ? null
                        : () => context.read<TicketDetailBloc?>()?.add(
                            const GlobalDeliverablesRequested(),
                          ),
                    child: const Icon(FLucideIcons.refreshCw, size: 13),
                  ),
                ],
              ),
              if (parsedQuery.hasActiveFilters) ...[
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: SearchResultStatus(
                    message: widget.detail.globalDeliverablesHasMore
                        ? '匹配 ${filtered.length} / ${libraryArtifacts.length}（仅含最近 ${widget.detail.globalDeliverables.length} 条）'
                        : '匹配 ${filtered.length} / ${libraryArtifacts.length}',
                    textKey: const Key('shell.rightPanel.artifactsMatchCount'),
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      color: theme.colors.mutedForeground,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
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
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (libraryArtifacts.isEmpty)
                            widget.detail.globalDeliverablesHasMore
                                ? SearchResultStatus(
                                    message:
                                        '最近 ${widget.detail.globalDeliverables.length} 条产物中暂无匹配项',
                                    style: theme.typography.body.xs.copyWith(
                                      color: theme.colors.mutedForeground,
                                    ),
                                  )
                                : Text(
                                    '还没有产物',
                                    style: theme.typography.body.xs.copyWith(
                                      color: theme.colors.mutedForeground,
                                    ),
                                  )
                          else
                            SearchResultStatus(
                              message: widget.detail.globalDeliverablesHasMore
                                  ? '最近 ${widget.detail.globalDeliverables.length} 条产物中暂无匹配项'
                                  : '没有匹配当前筛选条件的产物',
                              style: theme.typography.body.xs.copyWith(
                                color: theme.colors.mutedForeground,
                              ),
                            ),
                          if (libraryArtifacts.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            FButton(
                              key: const Key(
                                'shell.rightPanel.artifactsClearFilters',
                              ),
                              variant: FButtonVariant.outline,
                              size: FButtonSizeVariant.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPress: () => updateQuery(''),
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
                      (deliverablesError != null ? 1 : 0) +
                      (widget.detail.globalDeliverablesHasMore ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (deliverablesError != null && index == 0) {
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
                    final itemIndex =
                        index - (deliverablesError != null ? 1 : 0);
                    if (itemIndex == filtered.length) {
                      return _buildTruncationFooter(context, theme);
                    }
                    final d = filtered[itemIndex];
                    return ArtifactListRow(
                      key: ValueKey(d.reportId),
                      deliverable: d,
                      showTicketId: true,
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
    );
  }
}
