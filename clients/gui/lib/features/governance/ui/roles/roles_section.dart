import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../shared/governance_editor_dialog.dart';
import 'role_card.dart';
import 'role_editor_card.dart';

/// Manages viewing, creating, editing, and deleting `roles.yaml` entries for admins.
class RolesSection extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;

  const RolesSection({super.key, required this.conn, required this.gov});

  @override
  State<RolesSection> createState() => _RolesSectionState();
}

class _RolesSectionState extends State<RolesSection> {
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
    final gov = widget.gov;
    final isAdmin = widget.conn.user?.admin == true;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '团队角色配置（${gov.roles.length}）',
                key: const Key('shell.roles.section'),
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (isAdmin)
              FButton(
                key: const Key('shell.roles.openEditorButton'),
                variant: FButtonVariant.outline,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: _openEditor,
                child: const Text('+ 新建角色'),
              ),
          ],
        ),
        if (!isAdmin) ...[
          const SizedBox(height: 8),
          const StageReadOnlyBanner(message: '当前为只读视图（仅管理员可新建、修改或删除角色）'),
        ],
        const SizedBox(height: 8),
        if (gov.isLoading && gov.roles.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: AsyncLoadingIndicator(label: '正在加载团队角色…')),
          )
        else if (gov.roles.isEmpty)
          StageEmptyCard.roleAware(
            cardKey: const Key('shell.roles.empty'),
            icon: FLucideIcons.users,
            title: '暂未配置团队角色',
            isAdmin: isAdmin,
            adminDescription: '点击右上角「+ 新建角色」配置团队协作角色与职责分工。',
            readOnlyDescription: '暂未配置团队角色，请联系管理员添加。',
          )
        else
          for (final role in gov.roles)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: RoleCard(
                role: role,
                isAdmin: isAdmin,
                onEdit: () => _openEditor(role),
                onDelete: () => _confirmDelete(role),
              ),
            ),
      ],
    );
  }
}
