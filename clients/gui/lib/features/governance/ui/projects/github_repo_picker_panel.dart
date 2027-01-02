import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/copyable_command_chip.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/formatting.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Formats an ISO-8601 `updatedAt` timestamp from `gh repo list` into a
/// compact Chinese relative label (e.g. `更新于 2h 前` or `更新于 2026-12-20`).
String? formatGithubRepoUpdatedAt(String? rawIso, {DateTime? now}) {
  final trimmed = rawIso?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final parsed = DateTime.tryParse(trimmed);
  if (parsed == null) return null;
  final current = now ?? DateTime.now();
  final elapsed = formatCompactElapsed(
    parsed.millisecondsSinceEpoch,
    now: current,
  );
  if (elapsed != null && !elapsed.endsWith('mo')) {
    return '更新于 $elapsed 前';
  }
  final local = parsed.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '更新于 ${local.year}-${two(local.month)}-${two(local.day)}';
}

/// Searchable `gh`-backed GitHub repository picker rendered inside
/// `ProjectEditorCard` when the GitHub repository source tab is selected.
class GithubRepoPickerPanel extends StatelessWidget {
  final GithubRepoListView? result;
  final bool isLoading;
  final String? loadError;
  final TextEditingController searchController;
  final String? selectedRepoFullName;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<GithubRepoView> onSelectRepo;
  final VoidCallback onRefresh;
  final VoidCallback onSwitchToManualGit;

  const GithubRepoPickerPanel({
    super.key,
    required this.result,
    required this.isLoading,
    required this.loadError,
    required this.searchController,
    required this.selectedRepoFullName,
    required this.onSearchChanged,
    required this.onSelectRepo,
    required this.onRefresh,
    required this.onSwitchToManualGit,
  });

  List<GithubRepoView> _filteredRepos() {
    final all = result?.repos ?? const <GithubRepoView>[];
    final q = searchController.text.trim().toLowerCase();
    if (q.isEmpty) return all;
    return all
        .where(
          (repo) =>
              repo.nameWithOwner.toLowerCase().contains(q) ||
              repo.name.toLowerCase().contains(q) ||
              (repo.description?.toLowerCase().contains(q) ?? false),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final res = result;
    final hasError = loadError != null && loadError!.trim().isNotEmpty;
    final hasNotice = res?.ghNotice != null && res!.ghNotice!.trim().isNotEmpty;
    final showBlockingBanner =
        (res != null && !res.ghReady) ||
        ((hasError || hasNotice) && (res == null || res.repos.isEmpty));

    if (showBlockingBanner) {
      return _buildNoticeBanner(context, theme, tokens, res);
    }

    final repos = _filteredRepos();
    final hasWarning = hasError || hasNotice;

    return Column(
      key: const Key('shell.projects.github.panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildStatusBar(
          context,
          theme,
          tokens,
          hasWarning: hasWarning,
          hasError: hasError,
        ),
        if (hasWarning) ...[
          const SizedBox(height: 10),
          _buildNoticeBanner(context, theme, tokens, res),
        ],
        const SizedBox(height: 10),
        Semantics(
          label: '搜索 GitHub 仓库',
          child: SaTextField(
            key: const Key('shell.projects.github.searchField'),
            controller: searchController,
            onChanged: (value) => onSearchChanged(value),
            hint: '搜索 GitHub 仓库…',
            clearable: true,
          ),
        ),
        const SizedBox(height: 10),
        Container(
          key: const Key('shell.projects.github.repoList'),
          decoration: BoxDecoration(
            color: tokens.card,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
            border: Border.all(color: tokens.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: _buildRepoListBody(context, theme, tokens, repos),
        ),
      ],
    );
  }

  Widget _buildStatusBar(
    BuildContext context,
    AppThemeData theme,
    AppVisualTokens tokens, {
    required bool hasWarning,
    required bool hasError,
  }) {
    final res = result;
    final String statusText;
    if (isLoading && res == null) {
      statusText = '正在检查 GitHub CLI (gh) 连接…';
    } else if (hasError) {
      statusText = 'GitHub 仓库列表刷新失败';
    } else if (hasWarning) {
      statusText = 'GitHub CLI (gh) 状态异常';
    } else if (res != null && res.truncated) {
      statusText = '已通过 GitHub CLI (gh) 连接（显示最近 ${res.repos.length} 个仓库）';
    } else {
      statusText = '已通过 GitHub CLI (gh) 连接';
    }

    return Container(
      key: const Key('shell.projects.github.statusBar'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: hasWarning ? tokens.statusWarningSurface : tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(
          color: hasWarning ? tokens.statusWarningBorder : tokens.borderSubtle,
        ),
      ),
      child: Row(
        children: [
          if (isLoading && res == null)
            const ExcludeSemantics(
              child: SizedBox(
                width: 14,
                height: 14,
                child: SaSpinner(size: SaSpinnerSize.sm),
              ),
            )
          else if (hasWarning)
            Icon(
              LucideIcons.triangleAlert,
              size: 15,
              color: tokens.statusWarning,
            )
          else
            Icon(
              LucideIcons.circleCheck,
              size: 15,
              color: tokens.statusSuccess,
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              statusText,
              style: theme.typography.body.xs.copyWith(
                color: hasWarning ? tokens.textPrimary : tokens.textSecondary,
                fontWeight: FontWeight.w500,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          SaButton.custom(
            key: const Key('shell.projects.github.refreshButton'),
            variant: SaButtonVariant.outline,
            size: SaButtonSize.xs,
            mainAxisSize: MainAxisSize.min,
            leading: const Icon(LucideIcons.refreshCw, size: 12),
            onPressed: isLoading ? null : onRefresh,
            child: const Text('刷新'),
          ),
        ],
      ),
    );
  }

  Widget _buildNoticeBanner(
    BuildContext context,
    AppThemeData theme,
    AppVisualTokens tokens,
    GithubRepoListView? res,
  ) {
    final bool isGhMissing = res != null && !res.ghAvailable;
    final bool isGhUnauth =
        res != null && res.ghAvailable && !res.ghAuthenticated;
    final String title;
    final String detail;
    if (isGhMissing) {
      title = '未检测到 GitHub CLI (gh)';
      detail = res.ghNotice ?? '请先在 Hub 所在主机安装 GitHub CLI (https://cli.github.com)，再运行 gh auth login 登录。';
    } else if (isGhUnauth) {
      title = 'GitHub CLI (gh) 尚未登录';
      detail = res.ghNotice ?? '请在 Hub 所在主机终端运行 gh auth login 完成认证，然后点击重试。';
    } else {
      title = '无法读取 GitHub 仓库列表';
      detail = loadError ?? res?.ghNotice ?? '请检查网络连接或改为手动输入 Git 仓库地址。';
    }

    return Container(
      key: const Key('shell.projects.github.noticeBanner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.statusWarningSurface,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(color: tokens.statusWarningBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  LucideIcons.triangleAlert,
                  size: 16,
                  color: tokens.statusWarning,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      detail,
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (isGhMissing || isGhUnauth) ...[
            const SizedBox(height: 8),
            const CopyableCommandChip(command: 'gh auth login'),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              SaButton.custom(
                key: const Key('shell.projects.github.retryButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.refreshCw, size: 12),
                onPressed: isLoading ? null : onRefresh,
                child: Text(isLoading ? '刷新中…' : '重试'),
              ),
              SaButton.custom(
                key: const Key('shell.projects.github.fallbackManualButton'),
                variant: SaButtonVariant.primary,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.gitBranch, size: 12),
                onPressed: onSwitchToManualGit,
                child: const Text('手动输入 Git URL'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRepoListBody(
    BuildContext context,
    AppThemeData theme,
    AppVisualTokens tokens,
    List<GithubRepoView> repos,
  ) {
    if (isLoading && repos.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const ExcludeSemantics(
              child: SizedBox(
                width: 14,
                height: 14,
                child: SaSpinner(size: SaSpinnerSize.sm),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '正在加载 GitHub 仓库…',
              style: theme.typography.body.xs.copyWith(
                color: tokens.textSecondary,
              ),
            ),
          ],
        ),
      );
    }

    if (repos.isEmpty) {
      final notice = result?.ghNotice?.trim();
      final emptyMsg = (notice != null && notice.isNotEmpty)
          ? notice
          : (searchController.text.trim().isNotEmpty
                ? '未找到匹配的 GitHub 仓库'
                : '当前账号下暂无可用 GitHub 仓库');
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        child: Text(
          emptyMsg,
          style: theme.typography.body.xs.copyWith(color: tokens.textSecondary),
          textAlign: TextAlign.center,
        ),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 220),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: repos.length,
        separatorBuilder: (_, _) => const AppDivider(),
        itemBuilder: (context, index) {
          final repo = repos[index];
          final isSelected = selectedRepoFullName == repo.nameWithOwner;
          return _GithubRepoRow(
            repo: repo,
            isSelected: isSelected,
            onTap: () => onSelectRepo(repo),
          );
        },
      ),
    );
  }
}

class _GithubRepoRow extends StatelessWidget {
  final GithubRepoView repo;
  final bool isSelected;
  final VoidCallback onTap;

  const _GithubRepoRow({
    required this.repo,
    required this.isSelected,
    required this.onTap,
  });

  String get _visibilityLabel {
    if (repo.isPrivate) return '私有';
    if (repo.isInternal) return '内部';
    return '公开';
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final updatedLabel = formatGithubRepoUpdatedAt(repo.updatedAt);

    return FocusableInteractiveControl(
      key: Key('shell.projects.github.repo.${repo.nameWithOwner}'),
      onTap: onTap,
      selected: isSelected,
      semanticLabel:
          '选择仓库 ${repo.nameWithOwner}，$_visibilityLabel'
          '${repo.defaultBranch != null ? '，分支 ${repo.defaultBranch}' : ''}',
      borderRadius: BorderRadius.zero,
      builder: (context, hovered, focused) {
        final bg = isSelected
            ? tokens.statusInfoSurface
            : (hovered ? tokens.hover : tokens.card);
        return Container(
          color: bg,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 400;
              final leadingCluster = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 16,
                    child: isSelected
                        ? Icon(
                            LucideIcons.check,
                            size: 14,
                            color: tokens.statusInfo,
                          )
                        : null,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      repo.nameWithOwner,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: isSelected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected ? tokens.card : tokens.softCard,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusFull,
                      ),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Text(
                      _visibilityLabel,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: tokens.textSecondary,
                      ),
                    ),
                  ),
                ],
              );

              final descriptionText = repo.description?.trim();
              final hasDescription =
                  descriptionText != null && descriptionText.isNotEmpty;

              final metaCluster = Wrap(
                spacing: 10,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (repo.defaultBranch != null &&
                      repo.defaultBranch!.isNotEmpty)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.gitBranch,
                          size: 12,
                          color: tokens.textTertiary,
                        ),
                        const SizedBox(width: 3),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 140),
                          child: Text(
                            repo.defaultBranch!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              color: tokens.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  if (updatedLabel != null)
                    Text(
                      updatedLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textTertiary,
                      ),
                    ),
                ],
              );

              final descriptionWidget = hasDescription
                  ? Padding(
                      padding: const EdgeInsets.only(left: 22, top: 3),
                      child: Text(
                        descriptionText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textTertiary,
                        ),
                      ),
                    )
                  : null;

              if (compact) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    leadingCluster,
                    ?descriptionWidget,
                    if (repo.defaultBranch != null || updatedLabel != null) ...[
                      const SizedBox(height: 4),
                      Padding(
                        padding: const EdgeInsets.only(left: 22),
                        child: metaCluster,
                      ),
                    ],
                  ],
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: leadingCluster),
                      const SizedBox(width: 12),
                      Flexible(flex: 0, child: metaCluster),
                    ],
                  ),
                  ?descriptionWidget,
                ],
              );
            },
          ),
        );
      },
    );
  }
}
