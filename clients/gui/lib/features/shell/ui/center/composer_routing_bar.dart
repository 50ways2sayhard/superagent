import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/ui_labels.dart';
import 'project_mention.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/role_avatar.dart';

/// Predicted routing target shown above the workbench composer.
class ComposerRoutingPrediction {
  final String? roleName;
  final String? projectName;
  final String label;
  final bool isExplicitRole;

  const ComposerRoutingPrediction({
    this.roleName,
    this.projectName,
    required this.label,
    this.isExplicitRole = false,
  });
}

/// Predicts which role and project will handle the current composer input,
/// matching Hub routing precedence: `@role` > project `ownerRole` > `defaultRole` > Router.
ComposerRoutingPrediction predictComposerResponder({
  required bool isTicketMode,
  TicketSummary? openTicket,
  required String draftText,
  required List<RoleView> roles,
  required List<ProjectView> projects,
  String? defaultRole,
  String? activeProjectScope,
}) {
  if (isTicketMode && openTicket != null) {
    final role = openTicket.role?.trim();
    final proj = openTicket.project?.trim().isNotEmpty == true
        ? openTicket.project!.trim()
        : openTicket.scope?.trim();
    return ComposerRoutingPrediction(
      roleName: (role != null && role.isNotEmpty) ? role : null,
      projectName: (proj != null && proj.isNotEmpty) ? proj : null,
      label: (role != null && role.isNotEmpty) ? '跟进当前工单 · $role' : '跟进当前工单',
      isExplicitRole: false,
    );
  }

  final mentions = extractComposerContextMentions(
    text: draftText,
    projects: projects,
    roles: roles,
  );
  final explicitRole = mentions.roles.isNotEmpty ? mentions.roles.first : null;
  final mentionedProjectName = mentions.projects.isNotEmpty
      ? mentions.projects.first
      : null;
  final projectName = mentionedProjectName ?? activeProjectScope;
  final scopeProject = projectName != null
      ? projects.where((p) => p.name == projectName).firstOrNull
      : null;

  if (explicitRole != null) {
    return ComposerRoutingPrediction(
      roleName: explicitRole,
      projectName: projectName,
      label: '将由 $explicitRole 接手',
      isExplicitRole: true,
    );
  }

  final ownerRole = scopeProject?.ownerRole?.trim();
  if (ownerRole != null &&
      ownerRole.isNotEmpty &&
      roles.any((r) => r.name == ownerRole)) {
    return ComposerRoutingPrediction(
      roleName: ownerRole,
      projectName: projectName,
      label: '将由 $ownerRole 接手（项目默认）',
      isExplicitRole: false,
    );
  }

  final fallback = defaultRole?.trim();
  if (fallback != null &&
      fallback.isNotEmpty &&
      roles.any((r) => r.name == fallback)) {
    return ComposerRoutingPrediction(
      roleName: fallback,
      projectName: projectName,
      label: composerDefaultOrMainSessionRouteLabel(fallback),
      isExplicitRole: false,
    );
  }

  return ComposerRoutingPrediction(
    roleName: null,
    projectName: projectName,
    label: composerAutoMainSessionRouteLabel,
    isExplicitRole: false,
  );
}

/// Compact inline pill trigger inside the composer's bottom-left toolbar:
/// a rounded role-routing trigger (auto or explicit role) opening a popover
/// selector in router mode, or a read-only responder hint in ticket mode.
class ComposerRoutingBar extends StatelessWidget {
  final bool isTicketMode;
  final TicketSummary? openTicket;
  final String draftText;
  final List<RoleView> roles;
  final List<ProjectView> projects;
  final String? defaultRole;
  final String? activeProjectScope;
  final ValueChanged<String?> onSelectRole;

  const ComposerRoutingBar({
    super.key,
    required this.isTicketMode,
    this.openTicket,
    required this.draftText,
    required this.roles,
    required this.projects,
    this.defaultRole,
    this.activeProjectScope,
    required this.onSelectRole,
  });

  @override
  Widget build(BuildContext context) {
    final prediction = predictComposerResponder(
      isTicketMode: isTicketMode,
      openTicket: openTicket,
      draftText: draftText,
      roles: roles,
      projects: projects,
      defaultRole: defaultRole,
      activeProjectScope: activeProjectScope,
    );
    final tokens = context.visualTokens;

    if (isTicketMode) {
      if (openTicket == null) {
        return const SizedBox.shrink();
      }
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 160),
        child: Container(
          key: const Key('shell.composer.routingBar'),
          constraints: const BoxConstraints(minHeight: 28),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: tokens.hover,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (prediction.roleName != null) ...[
                RoleAvatar(
                  roleName: prediction.roleName!,
                  avatar: roles
                      .where((r) => r.name == prediction.roleName)
                      .firstOrNull
                      ?.avatar,
                  size: 16,
                ),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  prediction.label,
                  key: const Key('shell.composer.responderHint'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.0,
                    color: tokens.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (roles.isEmpty) {
      return const SizedBox.shrink();
    }

    final selectedExplicit = prediction.isExplicitRole
        ? prediction.roleName
        : null;

    return KeyedSubtree(
      key: const Key('shell.composer.routingBar'),
      child: FPopoverMenu(
        menuAnchor: Alignment.bottomLeft,
        childAnchor: Alignment.topLeft,
        spacing: const FPortalSpacing(8),
        divider: FItemDivider.none,
        menuBuilder: (menuContext, controller, _) => [
          FItemGroup(
            children: [
              FItem(
                key: const Key('shell.composer.routeAuto'),
                prefix: Icon(
                  FLucideIcons.sparkles,
                  size: 14,
                  color: tokens.textSecondary,
                ),
                title: const Text('自动分配'),
                onPress: () {
                  controller.hide();
                  onSelectRole(null);
                },
              ),
              for (final role in roles)
                FItem(
                  key: Key('shell.composer.routeRole.${role.name}'),
                  prefix: RoleAvatar(
                    roleName: role.name,
                    avatar: role.avatar,
                    size: 16,
                  ),
                  title: Text(role.name),
                  onPress: () {
                    controller.hide();
                    onSelectRole(
                      selectedExplicit == role.name ? null : role.name,
                    );
                  },
                ),
            ],
          ),
        ],
        builder: (context, controller, _) => _RouteTriggerPill(
          key: const Key('shell.composer.routeTrigger'),
          explicitRole: selectedExplicit,
          roles: roles,
          onTap: () => controller.toggle(),
        ),
      ),
    );
  }
}

/// The 30px rounded-full routing trigger pill inside the composer toolbar.
class _RouteTriggerPill extends StatelessWidget {
  final String? explicitRole;
  final List<RoleView> roles;
  final VoidCallback onTap;

  const _RouteTriggerPill({
    super.key,
    required this.explicitRole,
    required this.roles,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final explicit = explicitRole;
    final role = explicit == null
        ? null
        : roles.where((r) => r.name == explicit).firstOrNull;
    final radius = BorderRadius.circular(AppVisualTokens.radiusFull);
    final label = role != null ? '分配角色：${role.name}' : '自动分配角色';
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 160),
      child: FocusableInteractiveControl(
        onTap: onTap,
        semanticLabel: label,
        borderRadius: radius,
        builder: (context, hovered, focused) => AnimatedContainer(
          duration: FocusableInteractiveControl.transitionDuration(context),
          constraints: const BoxConstraints(minHeight: 30),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: hovered ? tokens.hover : Colors.transparent,
            borderRadius: radius,
            border: explicit != null
                ? Border.all(color: tokens.borderSubtle)
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (role != null) ...[
                RoleAvatar(roleName: role.name, avatar: role.avatar, size: 16),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    role.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.0,
                      fontWeight: FontWeight.w500,
                      color: tokens.textPrimary,
                    ),
                  ),
                ),
              ] else ...[
                Icon(
                  FLucideIcons.sparkles,
                  size: 13,
                  color: tokens.textSecondary,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    '自动分配',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.0,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 3),
              Icon(
                FLucideIcons.chevronDown,
                size: 12,
                color: tokens.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
