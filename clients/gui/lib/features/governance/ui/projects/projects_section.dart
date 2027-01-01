import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../state/governance_search_query.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../hooks/hook_editor_dialog.dart';
import '../shared/governance_editor_dialog.dart';
import 'project_card.dart';
import 'project_editor_card.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Manages viewing, creating, editing, and deleting `projects.yaml` entries.
class ProjectsSection extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;
  final ValueChanged<ProjectView> onStartChatWithProject;

  const ProjectsSection({
    super.key,
    required this.conn,
    required this.gov,
    required this.onStartChatWithProject,
  });

  @override
  State<ProjectsSection> createState() => _ProjectsSectionState();
}

class _ProjectsSectionState extends State<ProjectsSection> {
  String _searchQuery = '';

  Future<void> _openEditor([ProjectView? project]) {
    return showGovernanceEditorDialog(
      context,
      dialogKey: const Key('shell.projects.editorDialog'),
      title: project == null ? '新建项目' : '编辑项目：${project.name}',
      showDefaultHeader: false,
      maxWidth: 620,
      builder: (dialogCtx, conn, gov, onCancel, markAwaitingSave) =>
          ProjectEditorCard(
            conn: conn,
            gov: gov,
            initialProject: project,
            embeddedInDialog: true,
            onCancel: onCancel,
            onSave: (saved, renameFrom) {
              if (!markAwaitingSave(action: 'project.save')) {
                return;
              }
              dialogCtx.read<GovernanceBloc>().add(
                GovernanceProjectSaved(project: saved, renameFrom: renameFrom),
              );
            },
          ),
    );
  }

  Future<void> _addHookForProject(ProjectView project) {
    return showHookEditorDialog(
      context,
      presetProjectId: project.id,
      presetProjectName: project.name,
      projects: widget.gov.projects,
    );
  }

  Future<void> _confirmDelete(ProjectView project) async {
    final bloc = context.read<GovernanceBloc>();
    final confirmed = await showConfirmActionDialog(
      context,
      title: '删除项目「${project.name}」？',
      description:
          '删除后将从 projects.yaml 移除，对话中的 @${project.name} 将不再绑定该工作区（已有工单记录保留）。',
      confirmLabel: '确认删除',
      destructive: true,
    );
    if (!confirmed) return;
    bloc.add(GovernanceProjectDeleted(project.name, projectId: project.id));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final conn = widget.conn;
    final gov = widget.gov;
    final isAdmin = conn.user?.admin == true;
    final parsedQuery = parseProjectSearchQuery(_searchQuery);
    final filtered = gov.projects
        .where((p) => matchesProjectSearchQuery(parsedQuery, p))
        .toList();
    final countLabel = parsedQuery.hasActiveFilters
        ? '已配置 · ${filtered.length} / ${gov.projects.length}'
        : '已配置 · ${gov.projects.length}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StageHeader(
          title: '项目列表',
          titleKey: const Key('shell.projects.section'),
          itemCount: gov.projects.length,
          subtitle: '可绑定本地目录或远程 Git 仓库并指定项目负责人；聊到相关项目或在输入框输入 @项目名 时，将优先由项目负责人处理并在项目工作区执行。',
          primaryAction: isAdmin
              ? StageHeaderAction(
                  key: const Key('shell.projects.openEditorButton'),
                  label: '新建项目',
                  onPress: _openEditor,
                )
              : null,
        ),
        if (!isAdmin) ...[
          const SizedBox(height: 10),
          const StageReadOnlyBanner(message: '当前为只读视图（仅管理员可新建、修改或删除项目）'),
        ],
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: tokens.softCard,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
              ),
              child: Text(
                countLabel,
                key: const Key('shell.projects.countPill'),
                style: theme.typography.body.xs.copyWith(
                  fontWeight: FontWeight.w500,
                  color: tokens.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: StructuredSearchBar(
                    query: _searchQuery,
                    schema: kProjectSearchSchema,
                    facets: buildProjectSearchFacets(gov.projects),
                    fieldKey: const Key('shell.projects.search'),
                    clearButtonKey: const Key('shell.projects.search.clear'),
                    filterToggleKey: const Key('shell.projects.filterToggle'),
                    suggestionsKey: const Key('shell.projects.suggestions'),
                    activeFiltersKey: const Key('shell.projects.activeFilters'),
                    suggestionKeyPrefix: 'shell.projects.suggestion',
                    chipKeyPrefix: 'shell.projects.chip',
                    hint: '搜索项目，或输入 kind: owner:…',
                    onQueryChanged: (q) => setState(() => _searchQuery = q),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (gov.isLoading && gov.projects.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: AsyncLoadingIndicator(label: '正在加载项目列表…')),
          )
        else if (gov.projects.isEmpty)
          SaCard(
            padding: EdgeInsets.zero,
            key: const Key('shell.projects.emptyCard'),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
              child: Column(
                children: [
                  Icon(
                    LucideIcons.folderGit2,
                    size: 28,
                    color: theme.colors.mutedForeground,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '暂未配置项目',
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '添加本地目录或远程 Git 仓库，即可在对话中通过 @项目名 自动补全，并由指定的项目负责人优先处理。',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  if (isAdmin) ...[
                    const SizedBox(height: 12),
                    SaButton.custom(
                      key: const Key('shell.projects.emptyCreateButton'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.sm,
                      mainAxisSize: MainAxisSize.min,
                      leading: const Icon(LucideIcons.plus, size: 14),
                      onPressed: _openEditor,
                      child: const Text('新建项目'),
                    ),
                  ],
                ],
              ),
            ),
          )
        else if (filtered.isEmpty)
          StageEmptyCard(
            cardKey: const Key('shell.projects.emptyFiltered'),
            icon: LucideIcons.folderGit2,
            title: '没有匹配的项目',
            description: '当前筛选条件下未找到匹配的项目，可清除筛选条件后重试。',
            liveStatus: true,
            action: SaButton.custom(
              key: const Key('shell.projects.clearFilters'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: () => setState(() => _searchQuery = ''),
              child: const Text('清除筛选'),
            ),
          )
        else
          Container(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: context.saTokens.outlineVariant),
                bottom: BorderSide(color: context.saTokens.outlineVariant),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < filtered.length; i++) ...[
                  if (i > 0)
                    Container(
                      height: 1,
                      color: context.saTokens.outlineVariant,
                    ),
                  ProjectCard(
                    project: filtered[i],
                    ownerAvatar: gov.avatarForRole(filtered[i].ownerRole),
                    hookCount: gov.hooksForProject(filtered[i]).length,
                    isAdmin: isAdmin,
                    grouped: true,
                    onStartChat: () =>
                        widget.onStartChatWithProject(filtered[i]),
                    onEdit: () => _openEditor(filtered[i]),
                    onDelete: () => _confirmDelete(filtered[i]),
                    onManageHooks: () => _addHookForProject(filtered[i]),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}
