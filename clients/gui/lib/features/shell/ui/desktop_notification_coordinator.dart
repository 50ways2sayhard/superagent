import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/platform/desktop_notifications.dart';
import '../../connect/state/connection_bloc.dart';
import '../../main_session/state/main_session_bloc.dart';
import '../../plans/state/plans_bloc.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../state/attention_summary.dart';
import '../state/shell_layout_cubit.dart';

/// Builds a native macOS notification payload for an [AttentionItem].
DesktopNotificationPayload buildDesktopNotificationPayload(AttentionItem item) {
  final detail = (item.subtitle != null && item.subtitle!.trim().isNotEmpty)
      ? '${item.title} — ${item.subtitle!.trim()}'
      : item.title;
  return DesktopNotificationPayload(
    id: item.key,
    title: 'SuperAgent · 待你决定',
    subtitle: item.project,
    body: detail,
    targetKey: item.key,
    targetKind: item.kind.name,
    targetId: item.targetId,
    conversationTargetId: item.conversationTargetId,
  );
}

/// Non-visual shell coordinator that synchronizes `AttentionSummary` diffs with
/// native macOS banners, `NSApp.dockTile.badgeLabel`, and click-to-focus deep
/// linking.
class DesktopNotificationCoordinator extends StatefulWidget {
  final Widget child;

  const DesktopNotificationCoordinator({super.key, required this.child});

  @override
  State<DesktopNotificationCoordinator> createState() =>
      _DesktopNotificationCoordinatorState();
}

class _DesktopNotificationCoordinatorState
    extends State<DesktopNotificationCoordinator> {
  DesktopNotificationsPort _port = const NoopDesktopNotificationsPort();
  StreamSubscription<DesktopNotificationClick>? _clickSub;
  AttentionSummary _previousSummary = AttentionSummary.empty;
  final Set<String> _notifiedKeys = <String>{};
  int? _lastBadgeCount;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextPort =
        context.read<DesktopNotificationsPort?>() ??
        const NoopDesktopNotificationsPort();
    if (!identical(nextPort, _port)) {
      unawaited(_clickSub?.cancel());
      _port = nextPort;
      _clickSub = _port.clicks.listen(_handleNotificationClick);
      unawaited(_port.checkPendingClick());
    }
    if (!_initialized) {
      _initialized = true;
      _seedInitialState();
    }
  }

  @override
  void dispose() {
    unawaited(_clickSub?.cancel());
    _clickSub = null;
    super.dispose();
  }

  AttentionSummary _computeCurrentSummary() {
    final board = context.read<TicketBoardCubit?>()?.state;
    final plans = context.read<PlansBloc?>()?.state;
    final mainSession = context.read<MainSessionBloc?>()?.state;
    return computeAttentionSummary(
      tickets: board?.tickets ?? const [],
      plans: plans?.plans ?? const [],
      conversationItems: mainSession?.conversationItems ?? const [],
      deletedPlanIds: plans?.deletedPlanIds ?? const {},
      pendingPlanHumanQuestionCounts:
          plans?.pendingHumanQuestionCounts ?? const {},
    );
  }

  void _seedInitialState() {
    final conn = context.read<ConnectionBloc?>()?.state;
    final layout = context.read<ShellLayoutCubit?>()?.state;
    if (conn == null || !conn.isConnected) {
      _previousSummary = AttentionSummary.empty;
      _notifiedKeys.clear();
      _syncDockBadge(0);
      return;
    }
    final summary = _computeCurrentSummary();
    _previousSummary = summary;
    _notifiedKeys
      ..clear()
      ..addAll(summary.items.keys);
    _syncDockBadge((layout?.dockBadgeEnabled ?? true) ? summary.totalCount : 0);
  }

  void _syncDockBadge(int count) {
    final normalized = count < 0 ? 0 : count;
    if (_lastBadgeCount == normalized) return;
    _lastBadgeCount = normalized;
    unawaited(_port.setDockBadge(normalized));
  }

  void _reconcile({bool attentionInputsChanged = true}) {
    if (!mounted) return;
    final conn = context.read<ConnectionBloc?>()?.state;
    final layout = context.read<ShellLayoutCubit?>()?.state;
    if (conn == null || !conn.isConnected) {
      _previousSummary = AttentionSummary.empty;
      _notifiedKeys.clear();
      _syncDockBadge(0);
      return;
    }

    final summary = attentionInputsChanged
        ? _computeCurrentSummary()
        : _previousSummary;
    final dockEnabled = layout?.dockBadgeEnabled ?? true;
    _syncDockBadge(dockEnabled ? summary.totalCount : 0);

    if (!attentionInputsChanged) return;

    final added = diffNewAttentionItems(
      previous: _previousSummary,
      current: summary,
    );
    _previousSummary = summary;
    _notifiedKeys.retainWhere(summary.items.containsKey);

    if (added.isEmpty) return;

    final osEnabled = layout?.osNotificationsEnabled ?? true;
    final windowFocus = context.read<WindowFocusTracker?>();
    final isFocused = windowFocus?.isFocused ?? conn.isForeground;
    if (isFocused || !osEnabled) {
      for (final item in added) {
        _notifiedKeys.add(item.key);
      }
      return;
    }

    for (final item in added) {
      if (_notifiedKeys.add(item.key)) {
        unawaited(
          _port.showNotification(buildDesktopNotificationPayload(item)),
        );
      }
    }
  }

  void _handleNotificationClick(DesktopNotificationClick click) {
    if (!mounted) return;
    var kind = click.targetKind?.trim();
    var targetId = click.targetId?.trim();
    final key = click.targetKey?.trim();
    if ((kind == null ||
            kind.isEmpty ||
            targetId == null ||
            targetId.isEmpty) &&
        key != null &&
        key.contains(':')) {
      final idx = key.indexOf(':');
      kind ??= key.substring(0, idx);
      targetId ??= key.substring(idx + 1);
    }

    switch (kind) {
      case 'ticket':
        if (targetId != null && targetId.isNotEmpty) {
          openTicketInRightPanel(context, targetId);
        }
      case 'plan':
        if (targetId != null && targetId.isNotEmpty) {
          context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
          context.read<ShellLayoutCubit?>()?.openWork(mode: 'plans');
          final parsedPlanId = int.tryParse(targetId);
          context.read<PlansBloc?>()?.add(
            PlanSelected(parsedPlanId ?? targetId),
          );
        }
      case 'proposal':
      case 'question':
        context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
        final convTarget = click.conversationTargetId?.trim();
        if (convTarget != null && convTarget.isNotEmpty) {
          context.read<ShellLayoutCubit?>()?.openMainSessionMessage(convTarget);
        } else {
          context.read<ShellLayoutCubit?>()?.selectSection(
            NavSection.workbench,
          );
        }
      default:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocListener(
      listeners: [
        BlocListener<TicketBoardCubit, TicketBoardState>(
          listenWhen: (prev, curr) => !identical(prev.tickets, curr.tickets),
          listener: (_, _) => _reconcile(),
        ),
        BlocListener<PlansBloc, PlansState>(
          listenWhen: (prev, curr) =>
              !identical(prev.plans, curr.plans) ||
              !identical(prev.deletedPlanIds, curr.deletedPlanIds) ||
              !identical(
                prev.pendingHumanQuestionCounts,
                curr.pendingHumanQuestionCounts,
              ),
          listener: (_, _) => _reconcile(),
        ),
        BlocListener<MainSessionBloc, MainSessionState>(
          listenWhen: (prev, curr) =>
              !identical(prev.conversationItems, curr.conversationItems),
          listener: (_, _) => _reconcile(),
        ),
        BlocListener<ShellLayoutCubit, ShellLayoutState>(
          listenWhen: (prev, curr) =>
              prev.osNotificationsEnabled != curr.osNotificationsEnabled ||
              prev.dockBadgeEnabled != curr.dockBadgeEnabled,
          listener: (_, _) => _reconcile(attentionInputsChanged: false),
        ),
        BlocListener<ConnectionBloc, HubConnectionState>(
          listenWhen: (prev, curr) =>
              prev.isConnected != curr.isConnected ||
              prev.isForeground != curr.isForeground,
          listener: (_, curr) {
            if (!curr.isConnected) {
              _reconcile(attentionInputsChanged: false);
            } else {
              _reconcile(attentionInputsChanged: true);
            }
          },
        ),
      ],
      child: widget.child,
    );
  }
}
