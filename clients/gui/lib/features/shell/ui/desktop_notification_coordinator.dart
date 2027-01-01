import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/platform/desktop_notifications.dart';
import '../../connect/state/connection_bloc.dart';
import '../../governance/ui/shared/governance_unsaved_guard.dart';
import '../../main_session/state/main_session_bloc.dart';
import '../../plans/state/plans_bloc.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../state/attention_summary.dart';
import '../state/shell_layout_cubit.dart';

const int _kMaxNotificationBodyChars = 160;
const int _kMaxNotificationSubtitleChars = 80;
final RegExp _kWhitespaceRun = RegExp(r'\s+');

String _sanitizeNotificationText(
  String raw, {
  int maxChars = _kMaxNotificationBodyChars,
}) {
  final collapsed = raw.replaceAll(_kWhitespaceRun, ' ').trim();
  if (collapsed.isEmpty) return '';
  final chars = collapsed.characters;
  if (chars.length <= maxChars) return collapsed;
  return '${chars.take(maxChars - 1)}…';
}

/// Builds a native macOS notification payload for an [AttentionItem].
DesktopNotificationPayload buildDesktopNotificationPayload(AttentionItem item) {
  final cleanTitle = _sanitizeNotificationText(item.title);
  final cleanSubtitle = item.subtitle != null
      ? _sanitizeNotificationText(item.subtitle!)
      : '';
  final rawDetail = cleanSubtitle.isNotEmpty
      ? (cleanTitle.isNotEmpty ? '$cleanTitle — $cleanSubtitle' : cleanSubtitle)
      : cleanTitle;
  final body = _sanitizeNotificationText(
    rawDetail,
    maxChars: _kMaxNotificationBodyChars,
  );
  final project = item.project != null
      ? _sanitizeNotificationText(
          item.project!,
          maxChars: _kMaxNotificationSubtitleChars,
        )
      : null;
  return DesktopNotificationPayload(
    id: item.key,
    title: 'SuperAgent · 待你决定',
    subtitle: (project != null && project.isNotEmpty) ? project : null,
    body: body,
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
  final VoidCallback? onBeforeNavigate;

  const DesktopNotificationCoordinator({
    super.key,
    required this.child,
    this.onBeforeNavigate,
  });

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
  final Set<String> _inFlightNotificationKeys = <String>{};
  int? _lastBadgeCount;
  int? _syncedGeneration;
  bool _hydrated = false;
  bool _permissionAutoRequestChecked = false;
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
      _permissionAutoRequestChecked = false;
      _clickSub = _port.clicks.listen(
        (click) => unawaited(_handleNotificationClick(click)),
      );
      unawaited(_port.checkPendingClick());
    }
    if (!_initialized) {
      _initialized = true;
      _seedInitialState();
    }
  }

  @override
  void dispose() {
    if (_lastBadgeCount != null && _lastBadgeCount != 0) {
      _lastBadgeCount = 0;
      unawaited(_port.setDockBadge(0));
    }
    unawaited(_clickSub?.cancel());
    _clickSub = null;
    super.dispose();
  }

  bool _isSessionActive(HubConnectionState? conn) =>
      conn != null && conn.isConnected && !conn.switchingHub;

  bool _isHydrationComplete() {
    final mainSession = context.read<MainSessionBloc?>()?.state;
    final plans = context.read<PlansBloc?>()?.state;
    final mainReady = mainSession == null || mainSession.initialLoaded;
    final plansReady = plans == null || plans.hasLoaded;
    return mainReady && plansReady;
  }

  void _resetSessionState() {
    _hydrated = false;
    _syncedGeneration = null;
    _previousSummary = AttentionSummary.empty;
    _notifiedKeys.clear();
    _inFlightNotificationKeys.clear();
    _syncDockBadge(0);
  }

  void _maybeRequestInitialPermissionIfNeeded(bool osEnabled) {
    if (!osEnabled ||
        !_port.isSupported ||
        !_port.supportsAutoPermissionRequest ||
        _permissionAutoRequestChecked) {
      return;
    }
    _permissionAutoRequestChecked = true;
    unawaited(_requestPermissionIfNotDetermined());
  }

  Future<void> _requestPermissionIfNotDetermined() async {
    final status = await _port.getPermissionStatus();
    if (!mounted) return;
    if (status == NotificationPermissionStatus.notDetermined) {
      await _port.requestPermission();
    }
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
    if (!_isSessionActive(conn)) {
      _resetSessionState();
      return;
    }
    _syncedGeneration = conn!.syncGeneration;
    _hydrated = _isHydrationComplete();
    final summary = _computeCurrentSummary();
    _previousSummary = summary;
    _notifiedKeys
      ..clear()
      ..addAll(summary.items.keys);
    _inFlightNotificationKeys.clear();
    _syncDockBadge((layout?.dockBadgeEnabled ?? true) ? summary.totalCount : 0);
    _maybeRequestInitialPermissionIfNeeded(
      layout?.osNotificationsEnabled ?? true,
    );
  }

  void _syncDockBadge(int count) {
    if (!_port.supportsDockBadge) return;
    final normalized = count < 0 ? 0 : count;
    if (_lastBadgeCount == normalized) return;
    _lastBadgeCount = normalized;
    unawaited(_port.setDockBadge(normalized));
  }

  Future<void> _deliverNotification(AttentionItem item) async {
    try {
      final delivered = await _port.showNotification(
        buildDesktopNotificationPayload(item),
      );
      if (!mounted) return;
      if (delivered && _previousSummary.items.containsKey(item.key)) {
        _notifiedKeys.add(item.key);
      }
    } finally {
      _inFlightNotificationKeys.remove(item.key);
    }
  }

  void _reconcile({bool attentionInputsChanged = true}) {
    if (!mounted) return;
    final conn = context.read<ConnectionBloc?>()?.state;
    final layout = context.read<ShellLayoutCubit?>()?.state;
    if (!_isSessionActive(conn)) {
      _resetSessionState();
      return;
    }

    var shouldRecompute = attentionInputsChanged;
    if (_syncedGeneration != conn!.syncGeneration) {
      _syncedGeneration = conn.syncGeneration;
      _hydrated = false;
      shouldRecompute = true;
    }

    final osEnabled = layout?.osNotificationsEnabled ?? true;
    _maybeRequestInitialPermissionIfNeeded(osEnabled);

    final summary = shouldRecompute
        ? _computeCurrentSummary()
        : _previousSummary;
    final dockEnabled = layout?.dockBadgeEnabled ?? true;
    _syncDockBadge(dockEnabled ? summary.totalCount : 0);

    if (!shouldRecompute) return;

    if (!_hydrated) {
      _previousSummary = summary;
      _notifiedKeys
        ..clear()
        ..addAll(summary.items.keys);
      _inFlightNotificationKeys.retainWhere(summary.items.containsKey);
      if (_isHydrationComplete()) {
        _hydrated = true;
      }
      return;
    }

    final added = diffNewAttentionItems(
      previous: _previousSummary,
      current: summary,
    );
    final resolvedIds = <String>[];
    _notifiedKeys.removeWhere((key) {
      if (!summary.items.containsKey(key)) {
        resolvedIds.add(key);
        return true;
      }
      return false;
    });
    _inFlightNotificationKeys.retainWhere(summary.items.containsKey);
    if (resolvedIds.isNotEmpty) {
      unawaited(_port.removeDeliveredNotifications(resolvedIds));
    }
    _previousSummary = summary;

    if (added.isEmpty) return;

    final windowFocus = context.read<WindowFocusTracker?>();
    final isFocused = windowFocus?.isFocused ?? conn.isForeground;
    if (isFocused || !osEnabled) {
      for (final item in added) {
        _notifiedKeys.add(item.key);
      }
      return;
    }

    for (final item in added) {
      if (_notifiedKeys.contains(item.key) ||
          !_inFlightNotificationKeys.add(item.key)) {
        continue;
      }
      unawaited(_deliverNotification(item));
    }
  }

  Future<bool> _confirmNavigationTo(NavSection targetSection) async {
    final cubit = context.read<ShellLayoutCubit?>();
    if (cubit != null && cubit.state.section != targetSection) {
      final proceed = await confirmDiscardBeforeGovernanceNavigation(context);
      if (!proceed || !mounted) return false;
    }
    return mounted;
  }

  Future<void> _handleNotificationClick(DesktopNotificationClick click) async {
    if (!mounted) return;
    widget.onBeforeNavigate?.call();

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
      if (kind == null || kind.isEmpty) {
        kind = key.substring(0, idx);
      }
      if (targetId == null || targetId.isEmpty) {
        targetId = key.substring(idx + 1);
      }
    }

    switch (kind) {
      case 'ticket':
        if (targetId != null && targetId.isNotEmpty) {
          if (!await _confirmNavigationTo(NavSection.work) || !mounted) return;
          openTicketInRightPanel(context, targetId);
        }
      case 'plan':
        if (targetId != null && targetId.isNotEmpty) {
          if (!await _confirmNavigationTo(NavSection.work) || !mounted) return;
          context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
          context.read<ShellLayoutCubit?>()?.openWork(mode: 'plans');
          final parsedPlanId = int.tryParse(targetId);
          context.read<PlansBloc?>()?.add(
            PlanSelected(parsedPlanId ?? targetId),
          );
        }
      case 'proposal':
      case 'question':
        if (!await _confirmNavigationTo(NavSection.workbench) || !mounted) {
          return;
        }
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
              ) ||
              prev.hasLoaded != curr.hasLoaded,
          listener: (_, _) => _reconcile(),
        ),
        BlocListener<MainSessionBloc, MainSessionState>(
          listenWhen: (prev, curr) =>
              !identical(prev.conversationItems, curr.conversationItems) ||
              prev.initialLoaded != curr.initialLoaded,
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
              prev.switchingHub != curr.switchingHub ||
              prev.syncGeneration != curr.syncGeneration ||
              prev.isForeground != curr.isForeground,
          listener: (_, curr) {
            if (!_isSessionActive(curr)) {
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
