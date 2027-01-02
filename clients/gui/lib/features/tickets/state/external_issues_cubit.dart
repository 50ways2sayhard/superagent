import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/repositories/ticket_repository.dart';
import '../../../data/sync/connection_session_port.dart';

class ExternalIssuesState extends Equatable {
  final List<ExternalIssueItem> issues;
  final List<ExternalIssueProviderStatus> providers;
  final String sourceFilter; // 'all' | 'github' | 'linear'
  final String searchQuery;
  final String? projectFilter;
  final String? selectedIssueKey;
  final ExternalIssueItem? selectedIssueDetail;
  final bool loading;
  final bool loadingDetail;
  final bool fromCache;
  final int cachedAt;
  final String? error;
  final String? detailError;
  final bool hasLoadedOnce;

  const ExternalIssuesState({
    this.issues = const [],
    this.providers = const [],
    this.sourceFilter = 'all',
    this.searchQuery = '',
    this.projectFilter,
    this.selectedIssueKey,
    this.selectedIssueDetail,
    this.loading = false,
    this.loadingDetail = false,
    this.fromCache = false,
    this.cachedAt = 0,
    this.error,
    this.detailError,
    this.hasLoadedOnce = false,
  });

  bool get hasActiveFilters =>
      searchQuery.trim().isNotEmpty ||
      sourceFilter != 'all' ||
      (projectFilter != null && projectFilter!.trim().isNotEmpty);

  ExternalIssueItem? get selectedIssue {
    if (selectedIssueDetail != null &&
        selectedIssueDetail!.uniqueKey == selectedIssueKey) {
      return selectedIssueDetail;
    }
    if (selectedIssueKey != null) {
      for (final item in issues) {
        if (item.uniqueKey == selectedIssueKey) return item;
      }
    }
    return issues.isNotEmpty ? issues.first : null;
  }

  ExternalIssuesState copyWith({
    List<ExternalIssueItem>? issues,
    List<ExternalIssueProviderStatus>? providers,
    String? sourceFilter,
    String? searchQuery,
    String? projectFilter,
    bool clearProjectFilter = false,
    String? selectedIssueKey,
    bool clearSelectedIssueKey = false,
    ExternalIssueItem? selectedIssueDetail,
    bool clearSelectedIssueDetail = false,
    bool? loading,
    bool? loadingDetail,
    bool? fromCache,
    int? cachedAt,
    String? error,
    bool clearError = false,
    String? detailError,
    bool clearDetailError = false,
    bool? hasLoadedOnce,
  }) {
    return ExternalIssuesState(
      issues: issues ?? this.issues,
      providers: providers ?? this.providers,
      sourceFilter: sourceFilter ?? this.sourceFilter,
      searchQuery: searchQuery ?? this.searchQuery,
      projectFilter: clearProjectFilter
          ? null
          : (projectFilter ?? this.projectFilter),
      selectedIssueKey: clearSelectedIssueKey
          ? null
          : (selectedIssueKey ?? this.selectedIssueKey),
      selectedIssueDetail: clearSelectedIssueDetail
          ? null
          : (selectedIssueDetail ?? this.selectedIssueDetail),
      loading: loading ?? this.loading,
      loadingDetail: loadingDetail ?? this.loadingDetail,
      fromCache: fromCache ?? this.fromCache,
      cachedAt: cachedAt ?? this.cachedAt,
      error: clearError ? null : (error ?? this.error),
      detailError: clearDetailError ? null : (detailError ?? this.detailError),
      hasLoadedOnce: hasLoadedOnce ?? this.hasLoadedOnce,
    );
  }

  @override
  List<Object?> get props => [
    issues,
    providers,
    sourceFilter,
    searchQuery,
    projectFilter,
    selectedIssueKey,
    selectedIssueDetail,
    loading,
    loadingDetail,
    fromCache,
    cachedAt,
    error,
    detailError,
    hasLoadedOnce,
  ];
}

class ExternalIssuesCubit extends Cubit<ExternalIssuesState> {
  final ConnectionSessionPort connection;
  int _loadEpoch = 0;
  int _detailEpoch = 0;

  ExternalIssuesCubit({required this.connection})
    : super(const ExternalIssuesState());

  TicketRepository? get _repo =>
      connection.currentSession.repositories?.tickets;

  static String _formatError(Object error, {String? fallbackPrefix}) {
    final formatted = formatHubError(error, fallbackPrefix: fallbackPrefix);
    return formatted.replaceFirst(
      RegExp(
        r'(^|：)(Exception|StateError|FormatException|ArgumentError|SuperAgentApiException\(\d+\)):\s*',
      ),
      r'$1',
    );
  }

  static ExternalIssueItem _mergeRefreshedDetail(
    ExternalIssueItem existing,
    ExternalIssueItem refreshed,
  ) {
    final updatedAtChanged =
        refreshed.updatedAt != null &&
        existing.updatedAt != null &&
        refreshed.updatedAt != existing.updatedAt;
    final mergedBody = updatedAtChanged || refreshed.body.trim().isNotEmpty
        ? refreshed.body
        : existing.body;
    return ExternalIssueItem(
      provider: refreshed.provider,
      identifier: refreshed.identifier,
      title: refreshed.title,
      body: mergedBody,
      url: refreshed.url,
      state: refreshed.state,
      labels: refreshed.labels,
      priority: refreshed.priority ?? existing.priority,
      teamKey: refreshed.teamKey ?? existing.teamKey,
      teamName: refreshed.teamName ?? existing.teamName,
      repo: refreshed.repo ?? existing.repo,
      author: refreshed.author ?? existing.author,
      assignee: refreshed.assignee ?? existing.assignee,
      updatedAt: refreshed.updatedAt ?? existing.updatedAt,
      linkedTickets: refreshed.linkedTickets,
    );
  }

  Future<void> loadIssues({bool refresh = false}) async {
    final repo = _repo;
    if (repo == null) {
      emit(state.copyWith(loading: false, error: '尚未连接到 Hub，请检查连接后重试'));
      return;
    }
    final epoch = ++_loadEpoch;
    emit(state.copyWith(loading: true, clearError: true));
    try {
      final res = await repo.listExternalIssues(
        source: state.sourceFilter,
        project: state.projectFilter,
        query: state.searchQuery.trim().isEmpty
            ? null
            : state.searchQuery.trim(),
        refresh: refresh,
      );
      if (isClosed || epoch != _loadEpoch) return;
      final existingKey = state.selectedIssueKey;
      ExternalIssueItem? refreshedSelected;
      if (existingKey != null) {
        for (final item in res.issues) {
          if (item.uniqueKey == existingKey) {
            refreshedSelected = item;
            break;
          }
        }
      }
      final stillPresent = refreshedSelected != null;
      final nextSelectedKey = stillPresent
          ? existingKey
          : (res.issues.isNotEmpty ? res.issues.first.uniqueKey : null);
      final existingDetail = state.selectedIssueDetail;
      final nextSelectedDetail =
          stillPresent &&
              existingDetail != null &&
              existingDetail.uniqueKey == existingKey
          ? _mergeRefreshedDetail(existingDetail, refreshedSelected)
          : null;
      emit(
        state.copyWith(
          issues: res.issues,
          providers: res.providers,
          fromCache: res.fromCache,
          cachedAt: res.cachedAt,
          selectedIssueKey: nextSelectedKey,
          clearSelectedIssueKey: nextSelectedKey == null,
          selectedIssueDetail: nextSelectedDetail,
          clearSelectedIssueDetail: nextSelectedDetail == null,
          loading: false,
          clearError: true,
          clearDetailError: !stillPresent,
          hasLoadedOnce: true,
        ),
      );
    } catch (e) {
      if (isClosed || epoch != _loadEpoch) return;
      emit(
        state.copyWith(
          loading: false,
          error: _formatError(e, fallbackPrefix: '加载外部 Issue 失败'),
          hasLoadedOnce: true,
        ),
      );
    }
  }

  Future<void> setSourceFilter(String source) async {
    final normalized = source.trim().toLowerCase();
    if (normalized == state.sourceFilter && state.hasLoadedOnce) return;
    emit(state.copyWith(sourceFilter: normalized));
    await loadIssues();
  }

  Future<void> setProjectFilter(String? project) async {
    final normalized = (project == null || project.trim().isEmpty)
        ? null
        : project.trim();
    if (normalized == state.projectFilter && state.hasLoadedOnce) return;
    emit(
      state.copyWith(
        projectFilter: normalized,
        clearProjectFilter: normalized == null,
      ),
    );
    await loadIssues();
  }

  Future<void> setSearchQuery(String query) async {
    if (query == state.searchQuery && state.hasLoadedOnce) return;
    emit(state.copyWith(searchQuery: query));
    await loadIssues();
  }

  Future<void> clearFilters() async {
    emit(
      state.copyWith(
        sourceFilter: 'all',
        searchQuery: '',
        clearProjectFilter: true,
      ),
    );
    await loadIssues();
  }

  Future<void> selectIssue(
    ExternalIssueItem issue, {
    bool fetchDetail = false,
  }) async {
    emit(
      state.copyWith(
        selectedIssueKey: issue.uniqueKey,
        selectedIssueDetail: issue,
        clearDetailError: true,
      ),
    );
    if (!fetchDetail) return;
    final repo = _repo;
    if (repo == null) {
      emit(
        state.copyWith(loadingDetail: false, detailError: '尚未连接到 Hub，请检查连接后重试'),
      );
      return;
    }
    final epoch = ++_detailEpoch;
    emit(state.copyWith(loadingDetail: true, clearDetailError: true));
    try {
      final ref = issue.isGithub && issue.repo != null
          ? '${issue.repo}${issue.identifier}'
          : issue.identifier;
      final detail = await repo.getExternalIssue(
        ref: ref,
        source: issue.provider,
        project: state.projectFilter,
      );
      if (isClosed || epoch != _detailEpoch) return;
      if (state.selectedIssueKey == issue.uniqueKey) {
        emit(
          state.copyWith(
            selectedIssueDetail: detail,
            loadingDetail: false,
            clearDetailError: true,
          ),
        );
      }
    } catch (e) {
      if (!isClosed &&
          epoch == _detailEpoch &&
          state.selectedIssueKey == issue.uniqueKey) {
        emit(
          state.copyWith(
            loadingDetail: false,
            detailError: _formatError(e, fallbackPrefix: '加载 Issue 详情失败'),
          ),
        );
      }
    }
  }

  void reset() {
    _loadEpoch++;
    _detailEpoch++;
    emit(const ExternalIssuesState());
  }
}

/// Builds a concise, structured SuperAgent task prompt from an external issue
/// reference and metadata without splicing untrusted issue body text.
String buildExternalIssueTaskPrompt(ExternalIssueItem issue) {
  final providerLabel = issue.isGithub ? 'GitHub' : 'Linear';
  final safeTitle = issue.title.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  final boundedTitle = safeTitle.length > 300
      ? safeTitle.substring(0, 300)
      : safeTitle;
  final lines = <String>[
    'Work on $providerLabel issue ${issue.identifier}: $boundedTitle',
    'Issue URL: ${issue.url}',
  ];
  final repo = issue.repo?.trim();
  if (repo != null && repo.isNotEmpty) {
    lines.add('Repository: $repo');
  }
  final teamKey = issue.teamKey?.trim();
  if (teamKey != null && teamKey.isNotEmpty) {
    lines.add('Team: $teamKey');
  }
  if (issue.labels.isNotEmpty) {
    lines.add('Labels: ${issue.labels.join(', ')}');
  }
  final priority = issue.priority?.trim();
  if (priority != null && priority.isNotEmpty) {
    lines.add('Priority: $priority');
  }
  return lines.join('\n');
}
