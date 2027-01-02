import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../governance/ui/shared/governance_unsaved_guard.dart';
import '../../main_session/state/main_session_bloc.dart';
import '../../plans/state/plans_bloc.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../state/shell_layout_cubit.dart';

/// Shared in-app target routing helpers used by both
/// [DesktopNotificationCoordinator] and [DeepLinkCoordinator].
Future<bool> _confirmNavigationTo(
  BuildContext context,
  NavSection targetSection,
) async {
  final cubit = context.read<ShellLayoutCubit?>();
  if (cubit != null && cubit.state.section != targetSection) {
    final proceed = await confirmDiscardBeforeGovernanceNavigation(context);
    if (!proceed || !context.mounted) return false;
  }
  return context.mounted;
}

/// Routes to a ticket in the right panel (`ticket/<id>`).
Future<bool> navigateToTicketTarget(
  BuildContext context,
  String ticketId,
) async {
  final normalized = ticketId.trim();
  if (normalized.isEmpty) return false;
  if (!await _confirmNavigationTo(context, NavSection.work) ||
      !context.mounted) {
    return false;
  }
  openTicketInRightPanel(context, normalized);
  return true;
}

/// Routes to a plan detail view (`plan/<id|slug>`).
Future<bool> navigateToPlanTarget(
  BuildContext context,
  String planIdOrSlug,
) async {
  final normalized = planIdOrSlug.trim();
  if (normalized.isEmpty) return false;
  if (!await _confirmNavigationTo(context, NavSection.plans) ||
      !context.mounted) {
    return false;
  }
  context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
  context.read<ShellLayoutCubit?>()?.openWork(mode: 'plans');
  final parsedPlanId = int.tryParse(normalized);
  context.read<PlansBloc?>()?.add(PlanSelected(parsedPlanId ?? normalized));
  return true;
}

/// Routes to a question or proposal target in Main Session
/// (`question/<id>` or notification click with `conversationTargetId`).
Future<bool> navigateToQuestionTarget(
  BuildContext context, {
  String? questionId,
  String? conversationTargetId,
}) async {
  if (!await _confirmNavigationTo(context, NavSection.workbench) ||
      !context.mounted) {
    return false;
  }
  context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
  var convTarget = conversationTargetId?.trim();
  final normalizedQuestionId = questionId?.trim();
  if ((convTarget == null || convTarget.isEmpty) &&
      normalizedQuestionId != null &&
      normalizedQuestionId.isNotEmpty) {
    final items =
        context.read<MainSessionBloc?>()?.state.conversationItems ?? const [];
    for (final item in items.reversed) {
      if (item.questionCard?.questionId == normalizedQuestionId) {
        convTarget = 'conv:${item.id}';
        break;
      }
    }
  }
  if (convTarget != null && convTarget.isNotEmpty) {
    context.read<ShellLayoutCubit?>()?.openMainSessionMessage(convTarget);
  } else {
    context.read<ShellLayoutCubit?>()?.selectSection(NavSection.workbench);
  }
  return true;
}

/// Routes to a conversation thread (`thread/<id>`).
///
/// Recognizes `plan:<id>`, `conv:<n>`, numeric conversation message IDs, and
/// ticket IDs (e.g. `T-...` or any ID present in [TicketBoardCubit]). Falls
/// back to opening Main Session (`NavSection.workbench`).
Future<bool> navigateToThreadTarget(
  BuildContext context,
  String threadId,
) async {
  final normalized = threadId.trim();
  if (normalized.isEmpty) return false;

  if (normalized.startsWith('plan:')) {
    final planRef = normalized.substring('plan:'.length).trim();
    if (planRef.isNotEmpty) {
      return navigateToPlanTarget(context, planRef);
    }
  }

  final boardTickets =
      context.read<TicketBoardCubit?>()?.state.tickets ?? const [];
  final matchesTicket =
      normalized.startsWith('T-') ||
      boardTickets.any((t) => t.id == normalized);
  if (matchesTicket) {
    return navigateToTicketTarget(context, normalized);
  }

  if (!await _confirmNavigationTo(context, NavSection.workbench) ||
      !context.mounted) {
    return false;
  }
  context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
  if (normalized.startsWith('conv:')) {
    context.read<ShellLayoutCubit?>()?.openMainSessionMessage(normalized);
  } else if (int.tryParse(normalized) != null) {
    context.read<ShellLayoutCubit?>()?.openMainSessionMessage(
      'conv:$normalized',
    );
  } else {
    context.read<ShellLayoutCubit?>()?.selectSection(NavSection.workbench);
  }
  return true;
}

/// Maps a deep-link settings section slug (e.g. `projects`, `appearance`,
/// `main-session`, `roles`, `executors`, `notifications`, `general`) to its
/// corresponding [NavSection]. Returns `null` when unrecognized.
NavSection? resolveSettingsNavSection(String? rawSection) {
  final normalized = rawSection?.trim().toLowerCase();
  if (normalized == null || normalized.isEmpty) return null;
  return switch (normalized) {
    'projects' || 'project' => NavSection.projects,
    'main-session' ||
    'mainsession' ||
    'main_session' ||
    'providers' ||
    'provider' => NavSection.mainSession,
    'fleet' || 'roles' || 'role' => NavSection.fleet,
    'executors' || 'executor' || 'workers' => NavSection.executors,
    'mcps' || 'mcp' => NavSection.mcps,
    'plugins' || 'plugin' => NavSection.plugins,
    'skills' || 'skill' => NavSection.skills,
    'hooks' || 'hook' => NavSection.hooks,
    'appearance' || 'theme' => NavSection.appearance,
    'notifications' || 'notification' => NavSection.notifications,
    'general' || 'account' || 'connection' => NavSection.general,
    'hub-service' ||
    'hubservice' ||
    'hub_service' ||
    'service' => NavSection.hubService,
    _ => null,
  };
}

/// Routes to Settings (`settings[/<section>]`).
Future<bool> navigateToSettingsTarget(
  BuildContext context, {
  String? section,
}) async {
  final targetTab = resolveSettingsNavSection(section);
  final cubit = context.read<ShellLayoutCubit?>();
  final effectiveSection =
      targetTab ?? cubit?.state.lastSettingsSection ?? NavSection.projects;
  if (!await _confirmNavigationTo(context, effectiveSection) ||
      !context.mounted) {
    return false;
  }
  context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
  cubit?.openSettings(targetTab);
  return true;
}
