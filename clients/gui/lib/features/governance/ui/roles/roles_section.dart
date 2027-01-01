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
import '../shared/governance_editor_dialog.dart';
import 'role_card.dart';
import 'role_editor_card.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Manages viewing, creating, editing, and deleting `roles.yaml` entries for admins.
class RolesSection extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;

  const RolesSection({super.key, required this.conn, required this.gov});

  @override
  State<RolesSection> createState() => _RolesSectionState();
}

class _RolesSectionState extends State<RolesSection> {
  String _searchQuery = '';

  @override
  void didUpdateWidget(covariant RolesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final pendingForce = widget.gov.pendingForceDeleteRole;
    if (pendingForce != null &&
        pendingForce != oldWidget.gov.pendingForceDeleteRole) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showForceDeleteDialog(pendingForce);
      });
    }
    if (widget.gov.lastClearedProjectOwners !=
            oldWidget.gov.lastClearedProjectOwners &&
        widget.gov.lastClearedProjectOwners.isNotEmpty) {
      final cleared = widget.gov.lastClearedProjectOwners.join('、');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ActionToastScope.maybeOf(context)
              ?.showInfo('已删除角色，并自动清空项目负责人：$cleared');
        }
      });
    }
  }

  Future<void> _openEditor([RoleView? role]) {
    return showGovernanceEditorDialog(
      context,
      dialogKey: const Key('shell.roles.editorDialog'),
      title: role == null ? '新建角色' : '编辑角色：${role.name}',
      closeButtonKey: const Key('shell.roles.closeEditorButton'),
      maxWidth: 660,
      builder: (dialogCtx, _, gov, onCancel, markAwaitingSave) =>
          RoleEditorCard(
            gov: gov,
            initialRole: role,
            embeddedInDialog: true,
            onCancel: onCancel,
            onSave: (saved, renameFrom) {
              if (!markAwaitingSave(action: 'role.save')) {
                return;
              }
              dialogCtx.read<GovernanceBloc>().add(
                GovernanceRoleSaved(role: saved, renameFrom: renameFrom),
              );
            },
          ),
    );
  }

  Future<void> _confirmDelete(RoleView role) async {
    final bloc = context.read<GovernanceBloc>();
    final ownedProjects = widget.gov.projects
        .where((p) => p.ownerRole == role.name)
        .map((p) => p.name)
        .toList();
    final impactHint = ownedProjects.isEmpty
        ? '删除后将从 roles.yaml 移除此角色配置。'
        : '注意：角色「${role.name}」当前担任以下项目的负责人（${ownedProjects.join("、")}），删除后这些项目的负责人将被清空。';
    final confirmed = await showConfirmActionDialog(
      context,
      title: '删除角色「${role.name}」？',
      description: impactHint,
      confirmLabel: '确认删除',
      destructive: true,
    );
    if (!confirmed) return;
    bloc.add(GovernanceRoleDeleted(role.name));
  }

  Future<void> _showForceDeleteDialog(
    ({String roleName, List<String> activeTickets}) pending,
  ) async {
    final bloc = context.read<GovernanceBloc>();
    final ticketsText = pending.activeTickets.isEmpty
        ? '关联工单'
        : pending.activeTickets.join('、');
    final confirmed = await showConfirmActionDialog(
      context,
      title: '角色「${pending.roleName}」仍有进行中工单',
      description:
          '当前仍有活跃工单正在引用此角色（$ticketsText）。是否仍要强制删除？强制删除可能影响这些工单的后续协作路由。',
      confirmLabel: '强制删除',
      destructive: true,
    );
    if (confirmed) {
      bloc.add(GovernanceRoleDeleted(pending.roleName, force: true));
    } else {
      bloc.add(const GovernanceForceDeleteDismissed());
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final gov = widget.gov;
    final isAdmin = widget.conn.user?.admin == true;
    final parsedQuery = parseRoleSearchQuery(_searchQuery);
    final filtered = gov.roles
        .where((r) => matchesRoleSearchQuery(parsedQuery, r))
        .toList();
    final countLabel = parsedQuery.hasActiveFilters
        ? '已配置 · ${filtered.length} / ${gov.roles.length}'
        : '已配置 · ${gov.roles.length}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StageHeader(
          title: '团队角色配置',
          titleKey: const Key('shell.roles.section'),
          itemCount: gov.roles.length,
          primaryAction: isAdmin
              ? StageHeaderAction(
                  key: const Key('shell.roles.openEditorButton'),
                  label: '新建角色',
                  onPress: _openEditor,
                )
              : null,
        ),
        if (!isAdmin) ...[
          const SizedBox(height: 8),
          const StageReadOnlyBanner(message: '当前为只读视图（仅管理员可新建、修改或删除角色）'),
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
                key: const Key('shell.roles.countPill'),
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
                    schema: kRoleSearchSchema,
                    facets: buildRoleSearchFacets(gov.roles),
                    fieldKey: const Key('shell.roles.search'),
                    clearButtonKey: const Key('shell.roles.search.clear'),
                    filterToggleKey: const Key('shell.roles.filterToggle'),
                    suggestionsKey: const Key('shell.roles.suggestions'),
                    activeFiltersKey: const Key('shell.roles.activeFilters'),
                    suggestionKeyPrefix: 'shell.roles.suggestion',
                    chipKeyPrefix: 'shell.roles.chip',
                    hint: '搜索角色，或输入 collaboration: provider: executor:…',
                    onQueryChanged: (q) => setState(() => _searchQuery = q),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (gov.isLoading && gov.roles.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: AsyncLoadingIndicator(label: '正在加载团队角色…')),
          )
        else if (gov.roles.isEmpty)
          StageEmptyCard.roleAware(
            cardKey: const Key('shell.roles.empty'),
            icon: LucideIcons.users,
            title: '暂未配置团队角色',
            isAdmin: isAdmin,
            adminDescription: '点击右上角「新建角色」配置团队协作角色与职责分工。',
            readOnlyDescription: '暂未配置团队角色，请联系管理员添加。',
          )
        else if (filtered.isEmpty)
          StageEmptyCard(
            cardKey: const Key('shell.roles.emptyFiltered'),
            icon: LucideIcons.users,
            title: '没有匹配的团队角色',
            description: '当前筛选条件下未找到匹配的角色，可清除筛选条件后重试。',
            liveStatus: true,
            action: SaButton.custom(
              key: const Key('shell.roles.clearFilters'),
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
                  RoleCard(
                    role: filtered[i],
                    isAdmin: isAdmin,
                    grouped: true,
                    onEdit: () => _openEditor(filtered[i]),
                    onDelete: () => _confirmDelete(filtered[i]),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}
