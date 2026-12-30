import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../connect/state/connection_bloc.dart';
import '../../governance/state/governance_bloc.dart';
import '../../plans/state/plans_bloc.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../state/right_dock_cubit.dart';
import '../state/shell_layout_cubit.dart';
import '../../../core/widgets/action_feedback.dart';

/// Dispatches live `ui.action` events (pushed over `/api/v1/ws` to the
/// originating `clientSessionId`) and clicked `UiActionLink` chips from
/// conversation messages onto the appropriate shell BLoCs/Cubits.
class UiActionCoordinator {
  const UiActionCoordinator._();

  static NavSection? _parseNavSection(String? raw) {
    final name = raw?.trim();
    if (name == null || name.isEmpty) return null;
    if (name == 'integrations') return NavSection.plugins;
    if (name == 'board' || name == 'plans' || name == 'work') {
      return NavSection.work;
    }
    if (name == 'welcome') return NavSection.workbench;
    for (final s in NavSection.values) {
      if (s.name == name) return s;
    }
    return null;
  }

  static InspectorTab? _parseInspectorTab(String? raw) {
    final name = raw?.trim();
    if (name == null || name.isEmpty) return null;
    for (final t in InspectorTab.values) {
      if (t.name == name) return t;
    }
    return null;
  }

  static String? _projectRootFor(
    BuildContext context, {
    String? projectName,
    String? path,
  }) {
    final gov = context.read<GovernanceBloc?>()?.state;
    if (gov == null) return null;
    if (projectName != null && projectName.trim().isNotEmpty) {
      for (final p in gov.projects) {
        if (p.isLocal &&
            p.name == projectName &&
            (p.path?.trim().isNotEmpty ?? false)) {
          return p.path!.trim();
        }
      }
    }
    if (path != null && path.trim().isNotEmpty) {
      ProjectView? best;
      var bestLen = -1;
      for (final p in gov.projects) {
        final root = p.path?.trim() ?? '';
        if (!p.isLocal || root.isEmpty) continue;
        if ((path == root || path.startsWith('$root/')) &&
            root.length > bestLen) {
          best = p;
          bestLen = root.length;
        }
      }
      return best?.path?.trim();
    }
    return null;
  }

  static void dispatch(
    BuildContext context,
    UiActionEvent action, {
    required WindowSizeClass sizeClass,
  }) {
    final layoutCubit = context.read<ShellLayoutCubit?>();
    final dockCubit = context.read<RightDockCubit?>();
    final payload = action.payload;

    switch (action.kind) {
      case 'open_file':
        final path = (payload['path'] as String?)?.trim() ?? '';
        if (path.isEmpty) return;
        final project = (payload['project'] as String?)?.trim();
        final startLine = (payload['startLine'] as num?)?.toInt();
        final endLine = (payload['endLine'] as num?)?.toInt();
        final rootPath = _projectRootFor(
          context,
          projectName: project,
          path: path,
        );
        layoutCubit?.openInspector(sizeClass: sizeClass);
        dockCubit?.openFilePreview(
          path: path,
          projectName: project,
          rootPath: rootPath,
          startLine: startLine,
          endLine: endLine,
        );
        final label = action.label?.trim();
        if (label != null && label.isNotEmpty) {
          ActionToastScope.maybeOf(context)?.showInfo('已在右侧打开 $label');
        }
        return;

      case 'open_directory':
        final path = (payload['path'] as String?)?.trim() ?? '';
        if (path.isEmpty) return;
        final project = (payload['project'] as String?)?.trim();
        layoutCubit?.openInspector(sizeClass: sizeClass);
        dockCubit?.openDirectory(path: path, projectName: project);
        final label = action.label?.trim();
        if (label != null && label.isNotEmpty) {
          ActionToastScope.maybeOf(context)?.showInfo('已在右侧打开 $label');
        }
        return;

      case 'open_diff':
        final project = (payload['project'] as String?)?.trim();
        final rawPlanId = payload['planId'];
        final planId = rawPlanId is num ? rawPlanId.toInt() : null;
        final ticketId = (payload['ticketId'] as String?)?.trim();
        final rawTargets = payload['targets'];
        final parsedTargets = <GitDiffTarget>[];
        if (rawTargets is List) {
          for (final item in rawTargets) {
            if (item is Map<String, dynamic>) {
              final t = GitDiffTarget.fromJson(item);
              if (t.repoPath.isNotEmpty) parsedTargets.add(t);
            } else if (item is Map) {
              final t = GitDiffTarget.fromJson(Map<String, dynamic>.from(item));
              if (t.repoPath.isNotEmpty) parsedTargets.add(t);
            }
          }
        }
        final rawRoot =
            (payload['repoPath'] as String?)?.trim() ??
            (payload['rootPath'] as String?)?.trim() ??
            (payload['path'] as String?)?.trim();
        final resolvedRoot = (rawRoot != null && rawRoot.isNotEmpty)
            ? rawRoot
            : _projectRootFor(context, projectName: project);
        if (parsedTargets.isEmpty &&
            resolvedRoot != null &&
            resolvedRoot.isNotEmpty) {
          final src = (payload['sourceRef'] as String?)?.trim();
          final dst =
              (payload['targetRef'] as String?)?.trim() ??
              (payload['baseRef'] as String?)?.trim();
          final rawScope = (payload['scope'] as String?)?.trim();
          final scope =
              (rawScope == 'working' ||
                  rawScope == 'base' ||
                  rawScope == 'compare')
              ? rawScope!
              : ((src != null && src.isNotEmpty) ||
                        (dst != null && dst.isNotEmpty)
                    ? 'compare'
                    : 'working');
          final rawMode = (payload['compareMode'] as String?)?.trim();
          final mode = scope == 'compare'
              ? (rawMode == 'two-dot' ? 'two-dot' : 'three-dot')
              : null;
          final targetLabel = (payload['label'] as String?)?.trim();
          final prUrl = (payload['prUrl'] as String?)?.trim();
          parsedTargets.add(
            GitDiffTarget(
              label: (targetLabel != null && targetLabel.isNotEmpty)
                  ? targetLabel
                  : (project != null && project.isNotEmpty ? project : null),
              repoPath: resolvedRoot,
              scope: scope,
              sourceRef: (src != null && src.isNotEmpty) ? src : null,
              targetRef: (dst != null && dst.isNotEmpty) ? dst : null,
              compareMode: mode,
              prUrl: (prUrl != null && prUrl.isNotEmpty) ? prUrl : null,
            ),
          );
        }
        final rootPath = parsedTargets.isNotEmpty
            ? parsedTargets.first.repoPath
            : resolvedRoot;
        final label =
            (payload['label'] as String?)?.trim() ?? action.label?.trim();
        layoutCubit?.openInspector(sizeClass: sizeClass);
        final opened = dockCubit?.openDiffTab(
          rootPath: rootPath,
          projectName: (project != null && project.isNotEmpty) ? project : null,
          targets: parsedTargets.isNotEmpty ? parsedTargets : null,
          label: (label != null && label.isNotEmpty) ? label : null,
          planId: planId,
          ticketId: (ticketId != null && ticketId.isNotEmpty) ? ticketId : null,
        );
        final toastLabel = action.label?.trim();
        if (opened != null && toastLabel != null && toastLabel.isNotEmpty) {
          ActionToastScope.maybeOf(context)?.showInfo('已在右侧打开 $toastLabel');
        }
        return;

      case 'open_terminal':
        final isAdmin =
            context.read<ConnectionBloc?>()?.state.user?.admin == true;
        if (!isAdmin) return;
        final cwd = (payload['cwd'] as String?)?.trim();
        final project = (payload['project'] as String?)?.trim();
        final proposalId = (payload['proposalId'] as String?)?.trim();
        final rawCmd = (payload['runCommand'] as String?)?.trim();
        // Defense-in-depth: only execute a terminal command when backed by an authorized proposalId.
        final authorizedCmd =
            (proposalId != null &&
                proposalId.isNotEmpty &&
                rawCmd != null &&
                rawCmd.isNotEmpty)
            ? rawCmd
            : null;
        layoutCubit?.openInspector(sizeClass: sizeClass);
        dockCubit?.openTerminalTab(
          cwd: cwd,
          projectName: project,
          runCommand: authorizedCmd,
        );
        if (authorizedCmd != null) {
          ActionToastScope.maybeOf(context)
              ?.showInfo('已在终端执行命令：$authorizedCmd');
        }
        return;

      case 'open_preview':
        final rawUrl = (payload['url'] as String?)?.trim();
        if (rawUrl != null &&
            rawUrl.isNotEmpty &&
            !isLoopbackPreviewUrl(rawUrl)) {
          ActionToastScope.maybeOf(context)
              ?.showError('预览仅支持本地回环地址（localhost / 127.0.0.1 / [::1]）');
          return;
        }
        final project = (payload['project'] as String?)?.trim();
        final serverName = (payload['server'] as String?)?.trim();
        final rawPath =
            (payload['path'] as String?)?.trim() ??
            (payload['rootPath'] as String?)?.trim();
        final rootPath = (rawPath != null && rawPath.isNotEmpty)
            ? rawPath
            : _projectRootFor(context, projectName: project);
        layoutCubit?.openInspector(sizeClass: sizeClass);
        final opened = dockCubit?.openPreviewTab(
          rootPath: rootPath,
          projectName: (project != null && project.isNotEmpty) ? project : null,
          url: (rawUrl != null && rawUrl.isNotEmpty) ? rawUrl : null,
          serverName: (serverName != null && serverName.isNotEmpty)
              ? serverName
              : null,
        );
        final toastLabel = action.label?.trim();
        if (opened != null && toastLabel != null && toastLabel.isNotEmpty) {
          ActionToastScope.maybeOf(context)?.showInfo('已在右侧打开 $toastLabel');
        }
        return;

      case 'open_ticket':
        final ticketId = (payload['ticketId'] as String?)?.trim() ?? '';
        if (ticketId.isEmpty) return;
        final tab =
            _parseInspectorTab(payload['inspectorTab'] as String?) ??
            InspectorTab.tasks;
        openTicketInRightPanel(context, ticketId, tab: tab);
        return;

      case 'open_plan':
        final planId = payload['planId'];
        final slug = payload['slug'] as String?;
        final ref = planId ?? slug;
        if (ref == null) return;
        layoutCubit?.openWork(mode: 'plans');
        context.read<PlansBloc?>()?.add(PlanSelected(ref));
        return;

      case 'navigate':
        final rawSection = (payload['section'] as String?)?.trim();
        final section = _parseNavSection(rawSection);
        if (section == null) return;
        if (section == NavSection.work) {
          final mode = switch (rawSection) {
            'plans' => 'plans',
            'board' =>
              layoutCubit?.state.boardViewMode == 'plans'
                  ? 'kanban'
                  : layoutCubit?.state.boardViewMode,
            _ => payload['boardViewMode'] as String?,
          };
          layoutCubit?.openWork(mode: mode);
        } else {
          layoutCubit?.selectSection(section);
        }
        final projectScope = (payload['projectScope'] as String?)?.trim();
        if (projectScope != null && projectScope.isNotEmpty) {
          context.read<TicketBoardCubit?>()?.projectScopeChanged(projectScope);
        }
        return;

      case 'update_prefs':
        if (layoutCubit == null) return;
        final darkMode = payload['darkMode'] as String?;
        if (darkMode == 'dark') {
          layoutCubit.setThemeOverride(true);
        } else if (darkMode == 'light') {
          layoutCubit.setThemeOverride(false);
        } else if (darkMode == 'system') {
          layoutCubit.setThemeOverride(null);
        }
        if (payload.containsKey('monoFontFamily')) {
          layoutCubit.setMonoFontFamily(payload['monoFontFamily'] as String?);
        }
        final monoSize = (payload['monoFontSize'] as num?)?.toDouble();
        if (monoSize != null) {
          layoutCubit.setMonoFontSize(monoSize);
        }
        final leftOpen = payload['leftSidebarOpen'];
        if (leftOpen is bool && leftOpen != layoutCubit.state.leftSidebarOpen) {
          layoutCubit.toggleLeftSidebar();
        }
        final rightOpen = payload['rightInspectorOpen'];
        if (rightOpen is bool) {
          final currentlyOpen = layoutCubit.state.isInspectorVisible(sizeClass);
          if (rightOpen != currentlyOpen) {
            layoutCubit.toggleRightInspector(sizeClass: sizeClass);
          }
        }
        final wide = payload['rightInspectorWide'];
        if (wide is bool) {
          layoutCubit.setRightInspectorWide(wide);
        }
        final minimap = payload['minimap'];
        if (minimap is bool) {
          layoutCubit.setConversationMinimapEnabled(minimap);
        }
        final boardMode = payload['boardViewMode'] as String?;
        if (boardMode == 'kanban' ||
            boardMode == 'list' ||
            boardMode == 'plans' ||
            boardMode == 'deps' ||
            boardMode == 'artifacts') {
          layoutCubit.setBoardViewMode(boardMode!);
        }
        final showTokens = payload['boardShowTokens'];
        if (showTokens is bool) {
          layoutCubit.setBoardShowTokens(showTokens);
        }
        ActionToastScope.maybeOf(context)?.showInfo('已更新界面偏好');
        return;
    }
  }
}
