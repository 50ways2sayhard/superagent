import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/live_status_region.dart';
import '../../../../core/widgets/markdown_message_body.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../state/external_issues_cubit.dart';
import '../shared/ticket_actions.dart';

/// Right-anchored two-pane slide-over drawer for triaging and launching tasks
/// from read-only GitHub and Linear issues.
class ExternalIssuesDrawerOverlay extends StatefulWidget {
  const ExternalIssuesDrawerOverlay({
    super.key,
    required this.gov,
    required this.onClose,
    required this.onJumpToTicket,
  });

  final GovernanceState gov;
  final VoidCallback onClose;
  final ValueChanged<String> onJumpToTicket;

  @override
  State<ExternalIssuesDrawerOverlay> createState() =>
      _ExternalIssuesDrawerOverlayState();
}

class _ExternalIssuesDrawerOverlayState
    extends State<ExternalIssuesDrawerOverlay> {
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  String? _selectedProject;
  String _selectedRole = '';
  String? _lastMatchedIssueKey;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final cubit = context.read<ExternalIssuesCubit>();
    _searchController.text = cubit.state.searchQuery;
    _syncLaunchDefaultsForIssue(cubit.state.selectedIssue);
    if (!cubit.state.hasLoadedOnce && !cubit.state.loading) {
      unawaited(cubit.loadIssues());
    }
  }

  @override
  void didUpdateWidget(covariant ExternalIssuesDrawerOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.gov.projects != widget.gov.projects) {
      final selectedExists =
          _selectedProject != null &&
          widget.gov.projects.any((p) => p.name == _selectedProject);
      if (!selectedExists) {
        _selectedProject = null;
        _lastMatchedIssueKey = null;
        _syncLaunchDefaultsForIssue(
          context.read<ExternalIssuesCubit>().state.selectedIssue,
        );
      }
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _clearFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    unawaited(context.read<ExternalIssuesCubit>().clearFilters());
  }

  String _shortcutLabel() {
    final isApple =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.iOS);
    return isApple ? '⌘⇧N' : 'Ctrl+Shift+N';
  }

  void _onSearchChanged(String raw) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      unawaited(context.read<ExternalIssuesCubit>().setSearchQuery(raw));
    });
  }

  void _syncLaunchDefaultsForIssue(ExternalIssueItem? issue) {
    if (issue == null) {
      _lastMatchedIssueKey = null;
      _selectedProject = null;
      return;
    }
    if (_lastMatchedIssueKey == issue.uniqueKey) return;
    _lastMatchedIssueKey = issue.uniqueKey;

    final targetRepo = issue.repo?.trim().toLowerCase();
    final targetTeam = issue.teamKey?.trim().toUpperCase();
    String? matchedProject;
    for (final p in widget.gov.projects) {
      final projRepo = (p.resolvedGithubRepo ?? p.githubRepo)?.trim();
      if (issue.isGithub &&
          targetRepo != null &&
          targetRepo.isNotEmpty &&
          projRepo != null &&
          projRepo.isNotEmpty &&
          projRepo.toLowerCase() == targetRepo) {
        matchedProject = p.name;
        break;
      }
      final projTeam = p.linearTeamKey?.trim();
      if (issue.isLinear &&
          targetTeam != null &&
          targetTeam.isNotEmpty &&
          projTeam != null &&
          projTeam.isNotEmpty &&
          projTeam.toUpperCase() == targetTeam) {
        matchedProject = p.name;
        break;
      }
    }
    _selectedProject = matchedProject;
  }

  Future<void> _launchIssue(
    ExternalIssueItem issue, {
    required String startMode,
  }) async {
    if (_submitting) return;
    final scope = _selectedProject?.trim().isNotEmpty == true
        ? _selectedProject!.trim()
        : null;
    if (scope == null) return;
    final toast = ActionToastScope.maybeOf(context);
    final mainSession = context.read<MainSessionBloc>();
    final issuesCubit = context.read<ExternalIssuesCubit>();
    setState(() => _submitting = true);
    try {
      final role = _selectedRole.trim().isNotEmpty
          ? _selectedRole.trim()
          : null;
      final res = await mainSession.createTask(
        text: buildExternalIssueTaskPrompt(issue),
        scope: scope,
        role: role,
        startMode: startMode,
        externalIssue: issue.toRef(),
      );
      if (!mounted) return;
      if (res != null && res.ticketId != null && res.ticketId!.isNotEmpty) {
        toast?.showInfo(
          startMode == 'backlog'
              ? '已将 ${issue.identifier} 加入待办（${res.ticketId}）'
              : '已启动任务 ${res.ticketId}（${issue.identifier}）',
        );
      } else {
        toast?.showInfo(
          startMode == 'backlog'
              ? '已将 ${issue.identifier} 加入待办'
              : '已提交任务（${issue.identifier}）',
        );
      }
      unawaited(issuesCubit.loadIssues(refresh: false));
    } catch (e) {
      if (!mounted) return;
      toast?.showError(formatHubError(e, fallbackPrefix: '创建任务失败'));
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _openExternalUrl(String rawUrl, {String? provider}) async {
    if (!isAllowedExternalIssueUrl(rawUrl, provider: provider)) return;
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return;
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final monoFamilyOverride = context
        .read<ShellLayoutCubit?>()
        ?.state
        .monoFontFamily;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final drawerWidth = maxWidth < 680
            ? maxWidth
            : math.min(860.0, math.max(640.0, maxWidth * 0.72));
        final isSplit = drawerWidth >= 680;

        return Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: drawerWidth,
            height: double.infinity,
            child: BlockSemantics(
              child: Semantics(
                role: SemanticsRole.dialog,
                container: true,
                explicitChildNodes: true,
                scopesRoute: true,
                namesRoute: true,
                label: '外部 Issue',
                child: Material(
                  color: theme.colors.background,
                  elevation: 0,
                  child: DecoratedBox(
                    key: const Key('shell.externalIssues.drawer'),
                    decoration: BoxDecoration(
                      color: theme.colors.background,
                      boxShadow: tokens.floatingShadow,
                      border: Border(
                        left: BorderSide(color: tokens.borderSubtle, width: 1),
                      ),
                    ),
                    child:
                        BlocConsumer<ExternalIssuesCubit, ExternalIssuesState>(
                          listenWhen: (prev, curr) =>
                              prev.selectedIssue?.uniqueKey !=
                              curr.selectedIssue?.uniqueKey,
                          listener: (context, state) {
                            setState(
                              () => _syncLaunchDefaultsForIssue(
                                state.selectedIssue,
                              ),
                            );
                          },
                          builder: (context, state) {
                            final selected = state.selectedIssue;
                            final cubit = context.read<ExternalIssuesCubit>();

                            final listPane = _IssueListPane(
                              state: state,
                              projects: widget.gov.projects,
                              searchController: _searchController,
                              onSearchChanged: _onSearchChanged,
                              onSelectSource: cubit.setSourceFilter,
                              onSelectProject: cubit.setProjectFilter,
                              onSelectIssue: (issue) =>
                                  cubit.selectIssue(issue, fetchDetail: true),
                              onRetry: () => cubit.loadIssues(refresh: true),
                              onClearFilters: _clearFilters,
                              onJumpToTicket: (ticketId) {
                                widget.onClose();
                                widget.onJumpToTicket(ticketId);
                              },
                              monoFamilyOverride: monoFamilyOverride,
                            );

                            final detailPane = _IssueDetailPane(
                              issue: selected,
                              loadingDetail: state.loadingDetail,
                              detailError: state.detailError,
                              onRetryDetail: selected == null
                                  ? null
                                  : () => cubit.selectIssue(
                                      selected,
                                      fetchDetail: true,
                                    ),
                              projects: widget.gov.projects,
                              roles: widget.gov.roles,
                              selectedProject: _selectedProject,
                              selectedRole: _selectedRole,
                              submitting: _submitting,
                              onProjectChanged: (v) =>
                                  setState(() => _selectedProject = v),
                              onRoleChanged: (v) =>
                                  setState(() => _selectedRole = v),
                              onOpenExternalUrl: (url) => _openExternalUrl(
                                url,
                                provider: selected?.provider,
                              ),
                              onJumpToTicket: (ticketId) {
                                widget.onClose();
                                widget.onJumpToTicket(ticketId);
                              },
                              onAddToBacklog: selected == null
                                  ? null
                                  : () => _launchIssue(
                                      selected,
                                      startMode: 'backlog',
                                    ),
                              onLaunchTask: selected == null
                                  ? null
                                  : () => _launchIssue(
                                      selected,
                                      startMode: 'immediate',
                                    ),
                              monoFamilyOverride: monoFamilyOverride,
                            );

                            return Column(
                              children: [
                                _DrawerHeader(
                                  shortcutLabel: _shortcutLabel(),
                                  loading: state.loading,
                                  onRefresh: () =>
                                      cubit.loadIssues(refresh: true),
                                  onClose: widget.onClose,
                                  monoFamilyOverride: monoFamilyOverride,
                                ),
                                const AppDivider(),
                                Expanded(
                                  child: isSplit
                                      ? Row(
                                          children: [
                                            SizedBox(
                                              width: 320,
                                              child: listPane,
                                            ),
                                            VerticalDivider(
                                              width: 1,
                                              thickness: 1,
                                              color: tokens.borderSubtle,
                                            ),
                                            Expanded(child: detailPane),
                                          ],
                                        )
                                      : Column(
                                          children: [
                                            Expanded(flex: 5, child: listPane),
                                            const AppDivider(),
                                            Expanded(
                                              flex: 6,
                                              child: detailPane,
                                            ),
                                          ],
                                        ),
                                ),
                              ],
                            );
                          },
                        ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DrawerHeader extends StatelessWidget {
  const _DrawerHeader({
    required this.shortcutLabel,
    required this.loading,
    required this.onRefresh,
    required this.onClose,
    required this.monoFamilyOverride,
  });

  final String shortcutLabel;
  final bool loading;
  final VoidCallback onRefresh;
  final VoidCallback onClose;
  final String? monoFamilyOverride;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      color: theme.colors.background,
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Icon(
                  LucideIcons.inbox,
                  size: 16,
                  color: theme.colors.foreground,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: SemanticHeading(
                    level: 2,
                    child: Text(
                      '外部 Issue',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: theme.colors.foreground,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.softCard,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radius2xs,
                      ),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Text(
                      shortcutLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: buildMonoTextStyle(
                        fontFamilyOverride: monoFamilyOverride,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          AppIconButton(
            key: const Key('shell.externalIssues.refreshButton'),
            semanticLabel: '刷新外部 Issue',
            tooltip: '刷新外部 Issue（绕过缓存）',
            variant: SaButtonVariant.ghost,
            size: SaButtonSize.sm,
            onPress: loading ? null : onRefresh,
            child: loading
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: SaSpinner(size: SaSpinnerSize.sm),
                  )
                : Icon(
                    LucideIcons.refreshCw,
                    size: 15,
                    color: theme.colors.mutedForeground,
                  ),
          ),
          const SizedBox(width: 4),
          AppIconButton(
            key: const Key('shell.externalIssues.closeButton'),
            semanticLabel: '关闭外部 Issue 抽屉',
            tooltip: '关闭 (Esc)',
            variant: SaButtonVariant.ghost,
            size: SaButtonSize.sm,
            onPress: onClose,
            child: Icon(
              LucideIcons.x,
              size: 16,
              color: theme.colors.mutedForeground,
            ),
          ),
        ],
      ),
    );
  }
}

class _IssueListPane extends StatelessWidget {
  const _IssueListPane({
    required this.state,
    required this.projects,
    required this.searchController,
    required this.onSearchChanged,
    required this.onSelectSource,
    required this.onSelectProject,
    required this.onSelectIssue,
    required this.onRetry,
    required this.onClearFilters,
    required this.onJumpToTicket,
    required this.monoFamilyOverride,
  });

  final ExternalIssuesState state;
  final List<ProjectView> projects;
  final TextEditingController searchController;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<String> onSelectSource;
  final ValueChanged<String?> onSelectProject;
  final ValueChanged<ExternalIssueItem> onSelectIssue;
  final VoidCallback onRetry;
  final VoidCallback onClearFilters;
  final ValueChanged<String> onJumpToTicket;
  final String? monoFamilyOverride;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final notices = state.providers
        .where((p) => p.notice != null && p.notice!.isNotEmpty)
        .toList();

    final projectItems = <String, String>{
      '所有项目': '',
      for (final p in projects) p.name: p.name,
    };
    final currentProjectVal =
        state.projectFilter != null &&
            projectItems.containsValue(state.projectFilter)
        ? state.projectFilter!
        : '';

    return Container(
      color: tokens.panelSubtle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  label: '搜索外部 Issue',
                  child: SaTextField(
                    key: const Key('shell.externalIssues.searchField'),
                    semanticLabel: '搜索外部 Issue',
                    controller: searchController,
                    onChanged: onSearchChanged,
                    hint: '搜索 GitHub 与 Linear Issue...',
                    leading: Icon(
                      LucideIcons.search,
                      size: 14,
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    _ProviderFilterPill(
                      key: const Key('shell.externalIssues.filter.all'),
                      label: '全部',
                      active: state.sourceFilter == 'all',
                      onTap: () => onSelectSource('all'),
                    ),
                    const SizedBox(width: 6),
                    _ProviderFilterPill(
                      key: const Key('shell.externalIssues.filter.github'),
                      label: 'GitHub',
                      active: state.sourceFilter == 'github',
                      onTap: () => onSelectSource('github'),
                    ),
                    const SizedBox(width: 6),
                    _ProviderFilterPill(
                      key: const Key('shell.externalIssues.filter.linear'),
                      label: 'Linear',
                      active: state.sourceFilter == 'linear',
                      onTap: () => onSelectSource('linear'),
                    ),
                  ],
                ),
                if (projects.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    label: '按项目筛选外部 Issue',
                    child: SaSelect<String>(
                      key: const Key('shell.externalIssues.projectFilter'),
                      semanticLabel: '按项目筛选外部 Issue',
                      options: [
                        for (final e in projectItems.entries)
                          SaSelectOption<String>(value: e.value, label: e.key),
                      ],
                      value: currentProjectVal,
                      onChanged: (v) => onSelectProject(v.isEmpty ? null : v),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const AppDivider(),
          if (notices.isNotEmpty)
            LiveStatusRegion(
              kind: LiveStatusKind.alert,
              label: [
                for (final p in notices)
                  '${p.provider == 'github' ? 'GitHub' : 'Linear'}: ${p.notice}',
              ].join('；'),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: tokens.statusWarningSurface,
                  border: Border(
                    bottom: BorderSide(color: tokens.statusWarningBorder),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final p in notices)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1.5),
                        child: Text(
                          '${p.provider == 'github' ? 'GitHub' : 'Linear'}: ${p.notice}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          if (state.error != null && state.issues.isNotEmpty)
            Container(
              key: const Key('shell.externalIssues.listErrorBanner'),
              margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.dangerSurface,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                border: Border.all(color: tokens.dangerBorder),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: LiveStatusRegion(
                      label: state.error!,
                      kind: LiveStatusKind.alert,
                      child: Text(
                        state.error!,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.35,
                          color: tokens.dangerText,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SaButton.custom(
                    key: const Key('shell.externalIssues.listRetryButton'),
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: state.loading ? null : onRetry,
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          Expanded(child: _buildListBody(context)),
        ],
      ),
    );
  }

  Widget _buildListBody(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    if (state.loading && state.issues.isEmpty) {
      return const Center(
        child: LiveStatusRegion(
          kind: LiveStatusKind.status,
          label: '正在加载外部 Issue',
          child: SaSpinner(size: SaSpinnerSize.md),
        ),
      );
    }
    if (state.error != null && state.issues.isEmpty) {
      return Center(
        key: const Key('shell.externalIssues.emptyErrorView'),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LiveStatusRegion(
                kind: LiveStatusKind.alert,
                label: state.error!,
                child: Text(
                  state.error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: tokens.dangerText,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SaButton.custom(
                key: const Key('shell.externalIssues.listRetryButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.sm,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.refreshCw, size: 13),
                onPressed: state.loading ? null : onRetry,
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (state.issues.isEmpty) {
      if (state.hasActiveFilters) {
        const filteredEmptyMessage = '没有符合当前筛选条件的外部 Issue。';
        return Center(
          key: const Key('shell.externalIssues.filteredEmptyView'),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LiveStatusRegion(
                  kind: LiveStatusKind.status,
                  label: filteredEmptyMessage,
                  child: Text(
                    filteredEmptyMessage,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SaButton.custom(
                  key: const Key('shell.externalIssues.clearFiltersButton'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: state.loading ? null : onClearFilters,
                  child: const Text('清除筛选'),
                ),
              ],
            ),
          ),
        );
      }
      const setupEmptyMessage =
          '暂无匹配的外部 Issue。\n请在项目设置中绑定 GitHub 仓库或 Linear Team Key。';
      return Center(
        key: const Key('shell.externalIssues.setupEmptyView'),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: LiveStatusRegion(
            kind: LiveStatusKind.status,
            label: '暂无匹配的外部 Issue。请在项目设置中绑定 GitHub 仓库或 Linear Team Key。',
            child: Text(
              setupEmptyMessage,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: theme.colors.mutedForeground,
              ),
            ),
          ),
        ),
      );
    }

    final selectedKey = state.selectedIssue?.uniqueKey;
    return ListView.separated(
      itemCount: state.issues.length,
      separatorBuilder: (_, _) => const AppDivider(),
      itemBuilder: (context, index) {
        final item = state.issues[index];
        final selected = item.uniqueKey == selectedKey;
        return _IssueListRow(
          key: Key('shell.externalIssues.row.${item.identifier}'),
          issue: item,
          selected: selected,
          monoFamilyOverride: monoFamilyOverride,
          onTap: () => onSelectIssue(item),
          onJumpToTicket: onJumpToTicket,
        );
      },
    );
  }
}

class _ProviderFilterPill extends StatelessWidget {
  const _ProviderFilterPill({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Expanded(
      child: FocusableInteractiveControl(
        onTap: onTap,
        selected: active,
        semanticLabel: '筛选 $label Issues',
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        child: Container(
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? theme.colors.foreground : tokens.card,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            border: Border.all(
              color: active ? theme.colors.foreground : tokens.borderSubtle,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: active ? theme.colors.background : theme.colors.foreground,
            ),
          ),
        ),
      ),
    );
  }
}

class _IssueListRow extends StatelessWidget {
  const _IssueListRow({
    super.key,
    required this.issue,
    required this.selected,
    required this.monoFamilyOverride,
    required this.onTap,
    required this.onJumpToTicket,
  });

  final ExternalIssueItem issue;
  final bool selected;
  final String? monoFamilyOverride;
  final VoidCallback onTap;
  final ValueChanged<String> onJumpToTicket;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final primaryLinked = issue.linkedTickets.isNotEmpty
        ? issue.linkedTickets.first
        : null;
    final firstLabel = issue.labels.isNotEmpty ? issue.labels.first : null;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: selected ? theme.colors.background : Colors.transparent,
        border: Border(
          left: BorderSide(
            color: selected ? theme.colors.primary : Colors.transparent,
            width: 3,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxChipWidth = math.max(
            0.0,
            math.min(148.0, (constraints.maxWidth - 24) * 0.42),
          );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: FocusableInteractiveControl(
                  onTap: onTap,
                  selected: selected,
                  semanticLabel: '${issue.identifier} ${issue.title}',
                  borderRadius: BorderRadius.zero,
                  child: Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      12,
                      11,
                      primaryLinked != null ? 8 : 12,
                      11,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: primaryLinked != null ? 24 : 18,
                          ),
                          child: Row(
                            children: [
                              _ProviderMonogram(provider: issue.provider),
                              const SizedBox(width: 6),
                              if (primaryLinked == null && firstLabel != null)
                                Expanded(
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Flexible(
                                        child: Padding(
                                          padding:
                                              const EdgeInsetsDirectional.only(
                                                end: 8,
                                              ),
                                          child: Text(
                                            issue.identifier,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: buildMonoTextStyle(
                                              fontFamilyOverride:
                                                  monoFamilyOverride,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              color:
                                                  theme.colors.mutedForeground,
                                            ),
                                          ),
                                        ),
                                      ),
                                      Flexible(
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: tokens.softCard,
                                            borderRadius: BorderRadius.circular(
                                              AppVisualTokens.radius2xs,
                                            ),
                                          ),
                                          child: Text(
                                            firstLabel,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              color:
                                                  theme.colors.mutedForeground,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                Expanded(
                                  child: Text(
                                    issue.identifier,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: buildMonoTextStyle(
                                      fontFamilyOverride: monoFamilyOverride,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: theme.colors.mutedForeground,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          issue.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            height: 1.35,
                            color: theme.colors.foreground,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (primaryLinked != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 11, end: 12),
                  child: _LinkedTicketChip(
                    key: Key(
                      'shell.externalIssues.linkedChip.${primaryLinked.ticketId}',
                    ),
                    ticketId: primaryLinked.ticketId,
                    monoFamilyOverride: monoFamilyOverride,
                    maxWidth: maxChipWidth,
                    onTap: () => onJumpToTicket(primaryLinked.ticketId),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _ProviderMonogram extends StatelessWidget {
  const _ProviderMonogram({required this.provider});

  final String provider;

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final isLinear = provider == 'linear';
    return Container(
      width: 18,
      height: 18,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isLinear ? tokens.statusInfoSurface : tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
        border: Border.all(
          color: isLinear ? tokens.statusInfoBorder : tokens.borderSubtle,
        ),
      ),
      child: Text(
        isLinear ? 'L' : 'G',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: isLinear ? tokens.statusInfo : tokens.textPrimary,
        ),
      ),
    );
  }
}

class _LinkedTicketChip extends StatelessWidget {
  const _LinkedTicketChip({
    super.key,
    required this.ticketId,
    required this.monoFamilyOverride,
    required this.onTap,
    this.maxWidth,
  });

  final String ticketId;
  final String? monoFamilyOverride;
  final VoidCallback onTap;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      onTap: onTap,
      semanticLabel: '跳转到关联工单 $ticketId',
      borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
      child: Container(
        constraints: maxWidth != null
            ? BoxConstraints(maxWidth: maxWidth!)
            : null,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: tokens.statusWarningSurface,
          borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
          border: Border.all(color: tokens.statusWarningBorder),
        ),
        child: Text(
          '已关联: $ticketId',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          softWrap: false,
          style: buildMonoTextStyle(
            fontFamilyOverride: monoFamilyOverride,
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: tokens.statusWarning,
          ),
        ),
      ),
    );
  }
}

class _IssueDetailPane extends StatelessWidget {
  const _IssueDetailPane({
    required this.issue,
    required this.loadingDetail,
    required this.detailError,
    required this.onRetryDetail,
    required this.projects,
    required this.roles,
    required this.selectedProject,
    required this.selectedRole,
    required this.submitting,
    required this.onProjectChanged,
    required this.onRoleChanged,
    required this.onOpenExternalUrl,
    required this.onJumpToTicket,
    required this.onAddToBacklog,
    required this.onLaunchTask,
    required this.monoFamilyOverride,
  });

  final ExternalIssueItem? issue;
  final bool loadingDetail;
  final String? detailError;
  final VoidCallback? onRetryDetail;
  final List<ProjectView> projects;
  final List<RoleView> roles;
  final String? selectedProject;
  final String selectedRole;
  final bool submitting;
  final ValueChanged<String?> onProjectChanged;
  final ValueChanged<String> onRoleChanged;
  final ValueChanged<String> onOpenExternalUrl;
  final ValueChanged<String> onJumpToTicket;
  final VoidCallback? onAddToBacklog;
  final VoidCallback? onLaunchTask;
  final String? monoFamilyOverride;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;

    if (issue == null) {
      return Center(
        child: Text(
          '选择左侧 Issue 查看详情并一键启动任务',
          style: TextStyle(fontSize: 13, color: theme.colors.mutedForeground),
        ),
      );
    }

    final item = issue!;
    final projectNames = projects.map((p) => p.name).toSet();
    final effectiveProject =
        selectedProject != null && projectNames.contains(selectedProject)
        ? selectedProject
        : null;
    final hasSelectedProject =
        effectiveProject != null && effectiveProject.isNotEmpty;
    final canLaunch = !submitting && hasSelectedProject;

    final roleItems = <String, String>{
      '自动分配': '',
      for (final r in roles) r.name: r.name,
    };
    final effectiveRole = roleItems.containsValue(selectedRole)
        ? selectedRole
        : '';

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          _ProviderMonogram(provider: item.provider),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              item.identifier,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: buildMonoTextStyle(
                                fontFamilyOverride: monoFamilyOverride,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: theme.colors.mutedForeground,
                              ),
                            ),
                          ),
                          if (item.state.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Flexible(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: tokens.softCard,
                                  borderRadius: BorderRadius.circular(
                                    AppVisualTokens.radius2xs,
                                  ),
                                ),
                                child: Text(
                                  item.state,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                    color: theme.colors.mutedForeground,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (loadingDetail)
                      const Padding(
                        padding: EdgeInsets.only(right: 8),
                        child: SizedBox(
                          width: 13,
                          height: 13,
                          child: SaSpinner(size: SaSpinnerSize.sm),
                        ),
                      ),
                    SaButton.custom(
                      key: const Key('shell.externalIssues.openExternalButton'),
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      trailing: const Icon(LucideIcons.externalLink, size: 12),
                      onPressed:
                          isAllowedExternalIssueUrl(
                            item.url,
                            provider: item.provider,
                          )
                          ? () => onOpenExternalUrl(item.url)
                          : null,
                      child: Text(
                        item.isLinear ? '在 Linear 中打开' : '在 GitHub 中打开',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SelectableText(
                  item.title,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                    color: theme.colors.foreground,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (item.repo != null)
                      _MetaBadge(
                        icon: LucideIcons.gitBranch,
                        label: item.repo!,
                        monoFamilyOverride: monoFamilyOverride,
                      ),
                    if (item.teamName != null || item.teamKey != null)
                      _MetaBadge(
                        icon: LucideIcons.layers,
                        label: item.teamName ?? item.teamKey!,
                      ),
                    if (item.priority != null)
                      _MetaBadge(
                        icon: LucideIcons.signalHigh,
                        label: item.priority!,
                      ),
                    for (final label in item.labels)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.softCard,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radius2xs,
                          ),
                        ),
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 11,
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      ),
                  ],
                ),
                if (item.linkedTickets.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final linked in item.linkedTickets)
                        _LinkedTicketChip(
                          ticketId: linked.ticketId,
                          monoFamilyOverride: monoFamilyOverride,
                          onTap: () => onJumpToTicket(linked.ticketId),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 14),
                const AppDivider(),
                const SizedBox(height: 14),
                if (detailError != null) ...[
                  Container(
                    key: const Key('shell.externalIssues.detailErrorBanner'),
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.dangerSurface,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusSm,
                      ),
                      border: Border.all(color: tokens.dangerBorder),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: LiveStatusRegion(
                            label: detailError!,
                            kind: LiveStatusKind.alert,
                            child: Text(
                              detailError!,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.35,
                                color: tokens.dangerText,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SaButton.custom(
                          key: const Key(
                            'shell.externalIssues.detailRetryButton',
                          ),
                          variant: SaButtonVariant.outline,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: loadingDetail ? null : onRetryDetail,
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                ],
                if (item.body.trim().isEmpty)
                  Text(
                    '暂无描述。',
                    style: TextStyle(
                      fontSize: 13,
                      fontStyle: FontStyle.italic,
                      color: theme.colors.mutedForeground,
                    ),
                  )
                else
                  MarkdownMessageBody(data: item.body),
              ],
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
          decoration: BoxDecoration(
            color: theme.colors.background,
            border: Border(
              top: BorderSide(color: tokens.borderSubtle, width: 1),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!hasSelectedProject)
                Container(
                  key: const Key('shell.externalIssues.unmatchedProjectBanner'),
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.statusWarningSurface,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                    border: Border.all(color: tokens.statusWarningBorder),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.triangleAlert,
                        size: 15,
                        color: tokens.statusWarning,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '未匹配到对应项目，请手动选择目标项目',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: tokens.statusWarning,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: SaSelect<String>(
                      key: const Key('shell.externalIssues.launchProject'),
                      labelWidget: const Text('项目'),
                      semanticLabel: '项目',
                      placeholder: '请选择项目',
                      options: [
                        for (final p in projects)
                          SaSelectOption<String>(value: p.name, label: p.name),
                      ],
                      value: effectiveProject,
                      onChanged: (v) => onProjectChanged(v.isEmpty ? null : v),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SaSelect<String>(
                      key: const Key('shell.externalIssues.launchRole'),
                      labelWidget: const Text('角色'),
                      semanticLabel: '角色',
                      options: [
                        for (final e in roleItems.entries)
                          SaSelectOption<String>(value: e.value, label: e.key),
                      ],
                      value: effectiveRole,
                      onChanged: onRoleChanged,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SaButton.custom(
                    key: const Key('shell.externalIssues.addToBacklogButton'),
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.sm,
                    mainAxisSize: MainAxisSize.min,
                    leading: const Icon(LucideIcons.listPlus, size: 14),
                    onPressed: canLaunch ? onAddToBacklog : null,
                    child: const Text('加入待办'),
                  ),
                  const SizedBox(width: 8),
                  SaButton.custom(
                    key: const Key('shell.externalIssues.launchTaskButton'),
                    size: SaButtonSize.sm,
                    mainAxisSize: MainAxisSize.min,
                    leading: submitting
                        ? const SizedBox(
                            width: 12,
                            height: 12,
                            child: SaSpinner(
                              size: SaSpinnerSize.sm,
                              inverted: true,
                            ),
                          )
                        : const Icon(LucideIcons.rocket, size: 14),
                    onPressed: canLaunch ? onLaunchTask : null,
                    child: Text(submitting ? '启动中…' : '启动任务'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MetaBadge extends StatelessWidget {
  const _MetaBadge({
    required this.icon,
    required this.label,
    this.monoFamilyOverride,
  });

  final IconData icon;
  final String label;
  final String? monoFamilyOverride;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: theme.colors.background,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11.5, color: theme.colors.mutedForeground),
          const SizedBox(width: 4),
          Text(
            label,
            style: monoFamilyOverride != null
                ? buildMonoTextStyle(
                    fontFamilyOverride: monoFamilyOverride,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: theme.colors.foreground,
                  )
                : TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: theme.colors.foreground,
                  ),
          ),
        ],
      ),
    );
  }
}

/// Helper to jump from a linked ticket chip straight to that ticket in the
/// right dock.
void openLinkedTicketInDock(BuildContext context, String ticketId) {
  openTicketInRightPanel(context, ticketId);
}
