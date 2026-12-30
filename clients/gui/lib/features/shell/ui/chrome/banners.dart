import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../connect/state/connection_bloc.dart';
import '../../../governance/ui/shared/governance_unsaved_guard.dart';
import '../../state/shell_layout_cubit.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/live_status_region.dart';

/// Semantic severity levels for shell and workspace readiness banners.
enum ShellBannerSeverity { danger, warning, info }

/// Priority-ordered global shell alert categories (highest to lowest).
///
/// Persistent connectivity and service states always rank ahead of transient
/// one-off errors so critical Hub/WS/pause states are never hidden behind a
/// dismissible error notification.
enum ShellGlobalAlertKind {
  hubUnreachable,
  realtimeDegraded,
  pause,
  mainSessionDegraded,
  errorNotification,
}

/// Resolves all currently active global shell alerts ordered from highest to
/// lowest priority:
/// `HubUnreachable` > `RealtimeDegraded` > `Pause` >
/// `MainSessionDegraded` > `ErrorNotification`.
List<ShellGlobalAlertKind> resolveActiveShellAlerts(
  HubConnectionState conn, {
  required bool isMainSessionSection,
}) {
  final alerts = <ShellGlobalAlertKind>[];
  if (!conn.hubReachable) {
    alerts.add(ShellGlobalAlertKind.hubUnreachable);
  }
  if (conn.isRealtimeDegraded) {
    alerts.add(ShellGlobalAlertKind.realtimeDegraded);
  }
  if (conn.isPaused) {
    alerts.add(ShellGlobalAlertKind.pause);
  }
  if (conn.isConnected && conn.isMainSessionDegraded && !isMainSessionSection) {
    alerts.add(ShellGlobalAlertKind.mainSessionDegraded);
  }
  if (conn.errorMessage != null) {
    alerts.add(ShellGlobalAlertKind.errorNotification);
  }
  return alerts;
}

/// Returns a concise label for the overflow trigger pill, surfacing the
/// highest-priority collapsed persistent status when present so ongoing
/// service or connectivity states are never hidden behind an opaque counter.
String formatShellBannerOverflowLabel(List<ShellGlobalAlertKind> secondary) {
  if (secondary.isEmpty) return '';
  String? persistentSummary;
  for (final kind in secondary) {
    persistentSummary = switch (kind) {
      ShellGlobalAlertKind.hubUnreachable => 'Hub 离线',
      ShellGlobalAlertKind.realtimeDegraded => '实时断联',
      ShellGlobalAlertKind.pause => 'Hub 已暂停',
      ShellGlobalAlertKind.mainSessionDegraded => '主会话未启用',
      ShellGlobalAlertKind.errorNotification => null,
    };
    if (persistentSummary != null) break;
  }
  if (persistentSummary == null) {
    return '+${secondary.length} 条通知';
  }
  if (secondary.length == 1) {
    return '+1 · $persistentSummary';
  }
  return '+${secondary.length} · 含$persistentSummary';
}

/// Returns true when at least one global shell banner is visible for [conn].
bool hasVisibleGlobalShellBanner(
  HubConnectionState conn, {
  required bool isMainSessionSection,
}) => resolveActiveShellAlerts(
  conn,
  isMainSessionSection: isMainSessionSection,
).isNotEmpty;

/// Shared layout and semantic styling for all shell and readiness banners.
class ShellStatusBanner extends StatelessWidget {
  final Key? containerKey;
  final ShellBannerSeverity severity;
  final IconData icon;
  final String message;
  final LiveStatusKind? liveStatusKind;
  final String? liveStatusLabel;
  final List<Widget> actions;
  final Widget? overflowTrigger;
  final bool showBottomBorder;
  final EdgeInsetsGeometry padding;

  const ShellStatusBanner({
    super.key,
    this.containerKey,
    required this.severity,
    required this.icon,
    required this.message,
    this.liveStatusKind,
    this.liveStatusLabel,
    this.actions = const [],
    this.overflowTrigger,
    this.showBottomBorder = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
  });

  ({Color surface, Color border, Color foreground}) _palette(
    AppVisualTokens tokens,
  ) => switch (severity) {
    ShellBannerSeverity.danger => (
      surface: tokens.dangerSurface,
      border: tokens.alertBorder,
      foreground: tokens.dangerText,
    ),
    ShellBannerSeverity.warning => (
      surface: tokens.statusWarningSurface,
      border: tokens.statusWarningBorder,
      foreground: tokens.statusWarning,
    ),
    ShellBannerSeverity.info => (
      surface: tokens.statusInfoSurface,
      border: tokens.statusInfoBorder,
      foreground: tokens.statusInfo,
    ),
  };

  static const double _narrowWrapBreakpoint = 560.0;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final palette = _palette(context.visualTokens);
    final textWidget = Text(
      message,
      style: theme.typography.body.xs.copyWith(
        fontWeight: FontWeight.w500,
        color: palette.foreground,
      ),
    );
    final messageWidget = liveStatusKind != null
        ? LiveStatusRegion(
            label: liveStatusLabel ?? message,
            kind: liveStatusKind!,
            child: textWidget,
          )
        : textWidget;
    final hasTrailingControls = actions.isNotEmpty || overflowTrigger != null;

    return Container(
      key: containerKey,
      padding: padding,
      decoration: BoxDecoration(
        color: palette.surface,
        border: showBottomBorder
            ? Border(bottom: BorderSide(color: palette.border))
            : null,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow =
              constraints.maxWidth.isFinite &&
              constraints.maxWidth < _narrowWrapBreakpoint;
          if (!isNarrow || !hasTrailingControls) {
            return Row(
              children: [
                Icon(icon, size: 14, color: palette.foreground),
                const SizedBox(width: 8),
                Expanded(child: messageWidget),
                for (final action in actions) ...[
                  const SizedBox(width: 8),
                  action,
                ],
                if (overflowTrigger != null) ...[
                  const SizedBox(width: 8),
                  overflowTrigger!,
                ],
              ],
            );
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(icon, size: 14, color: palette.foreground),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: messageWidget),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [...actions, ?overflowTrigger],
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Single prioritized global banner host. Renders only the highest-priority
/// active alert in the top slot and exposes remaining active alerts via a
/// trailing Forui [FPopover] overflow button.
class ShellBannerHost extends StatelessWidget {
  final HubConnectionState conn;
  final bool isMainSessionSection;

  const ShellBannerHost({
    super.key,
    required this.conn,
    required this.isMainSessionSection,
  });

  Widget _buildAlertBanner(
    ShellGlobalAlertKind kind, {
    Widget? overflowTrigger,
    bool announceLiveRegion = true,
    bool showBottomBorder = true,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
      horizontal: 16,
      vertical: 6,
    ),
    VoidCallback? onActionTriggered,
    BuildContext? navigationContext,
  }) => switch (kind) {
    ShellGlobalAlertKind.hubUnreachable => HubUnreachableBanner(
      conn: conn,
      overflowTrigger: overflowTrigger,
      announceLiveRegion: announceLiveRegion,
      showBottomBorder: showBottomBorder,
      padding: padding,
      onActionTriggered: onActionTriggered,
    ),
    ShellGlobalAlertKind.errorNotification => ErrorNotificationBanner(
      message: conn.errorMessage!,
      overflowTrigger: overflowTrigger,
      announceLiveRegion: announceLiveRegion,
      showBottomBorder: showBottomBorder,
      padding: padding,
      onActionTriggered: onActionTriggered,
    ),
    ShellGlobalAlertKind.mainSessionDegraded => MainSessionDegradedBanner(
      conn: conn,
      overflowTrigger: overflowTrigger,
      showBottomBorder: showBottomBorder,
      padding: padding,
      onActionTriggered: onActionTriggered,
      navigationContext: navigationContext,
    ),
    ShellGlobalAlertKind.realtimeDegraded => RealtimeDegradedBanner(
      conn: conn,
      overflowTrigger: overflowTrigger,
      announceLiveRegion: announceLiveRegion,
      showBottomBorder: showBottomBorder,
      padding: padding,
      onActionTriggered: onActionTriggered,
    ),
    ShellGlobalAlertKind.pause => PauseBanner(
      conn: conn,
      overflowTrigger: overflowTrigger,
      announceLiveRegion: announceLiveRegion,
      showBottomBorder: showBottomBorder,
      padding: padding,
      onActionTriggered: onActionTriggered,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final activeAlerts = resolveActiveShellAlerts(
      conn,
      isMainSessionSection: isMainSessionSection,
    );
    if (activeAlerts.isEmpty) {
      return const SizedBox.shrink();
    }

    final primary = activeAlerts.first;
    final secondary = activeAlerts.length > 1
        ? activeAlerts.sublist(1)
        : const <ShellGlobalAlertKind>[];

    Widget? overflowTrigger;
    if (secondary.isNotEmpty) {
      final viewportWidth = MediaQuery.sizeOf(context).width;
      final popoverMaxWidth = (viewportWidth - 24).clamp(0.0, 460.0);
      final overflowLabel = formatShellBannerOverflowLabel(secondary);
      overflowTrigger = FPopover(
        popoverAnchor: Alignment.topRight,
        childAnchor: Alignment.bottomRight,
        hideRegion: FPopoverHideRegion.excludeChild,
        constraints: FPortalConstraints(maxWidth: popoverMaxWidth),
        popoverBuilder: (popoverContext, controller) {
          final tokens = popoverContext.visualTokens;
          final clampedWidth = (MediaQuery.sizeOf(popoverContext).width - 24)
              .clamp(0.0, 460.0);
          return ConstrainedBox(
            key: const Key('shell.bannerOverflowPopover'),
            constraints: BoxConstraints(maxWidth: clampedWidth),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < secondary.length; i++)
                    Container(
                      decoration: i < secondary.length - 1
                          ? BoxDecoration(
                              border: Border(
                                bottom: BorderSide(color: tokens.hairline),
                              ),
                            )
                          : null,
                      child: _buildAlertBanner(
                        secondary[i],
                        announceLiveRegion: false,
                        showBottomBorder: false,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        onActionTriggered: controller.hide,
                        navigationContext: context,
                      ),
                    ),
                ],
              ),
            ),
          );
        },
        builder: (context, controller, child) => FButton(
          key: const Key('shell.bannerOverflowTrigger'),
          variant: FButtonVariant.outline,
          size: FButtonSizeVariant.xs,
          mainAxisSize: MainAxisSize.min,
          onPress: controller.toggle,
          child: Text(overflowLabel),
        ),
      );
    }

    return _buildAlertBanner(primary, overflowTrigger: overflowTrigger);
  }
}

class ErrorNotificationBanner extends StatelessWidget {
  final String message;
  final Widget? overflowTrigger;
  final bool announceLiveRegion;
  final bool showBottomBorder;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onActionTriggered;

  const ErrorNotificationBanner({
    super.key,
    required this.message,
    this.overflowTrigger,
    this.announceLiveRegion = true,
    this.showBottomBorder = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    this.onActionTriggered,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return ShellStatusBanner(
      containerKey: const Key('shell.errorBanner'),
      severity: ShellBannerSeverity.danger,
      icon: FLucideIcons.triangleAlert,
      message: message,
      liveStatusKind: announceLiveRegion ? LiveStatusKind.alert : null,
      liveStatusLabel: message,
      showBottomBorder: showBottomBorder,
      padding: padding,
      overflowTrigger: overflowTrigger,
      actions: [
        AppIconButton(
          key: const Key('shell.errorBanner.dismiss'),
          semanticLabel: '关闭错误提示',
          variant: FButtonVariant.ghost,
          size: FButtonSizeVariant.xs,
          onPress: () {
            onActionTriggered?.call();
            context.read<ConnectionBloc>().add(const ConnectionErrorCleared());
          },
          child: Icon(FLucideIcons.x, size: 14, color: tokens.dangerText),
        ),
      ],
    );
  }
}

class HubUnreachableBanner extends StatelessWidget {
  final HubConnectionState conn;
  final Widget? overflowTrigger;
  final bool announceLiveRegion;
  final bool showBottomBorder;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onActionTriggered;

  const HubUnreachableBanner({
    super.key,
    required this.conn,
    this.overflowTrigger,
    this.announceLiveRegion = true,
    this.showBottomBorder = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    this.onActionTriggered,
  });

  @override
  Widget build(BuildContext context) {
    final message = '与 Hub 的连接已中断（${conn.hubUrl}），正在自动重试，恢复后数据会自动刷新';
    return ShellStatusBanner(
      containerKey: const Key('shell.hubOfflineBanner'),
      severity: ShellBannerSeverity.danger,
      icon: FLucideIcons.wifiOff,
      message: message,
      liveStatusKind: announceLiveRegion ? LiveStatusKind.alert : null,
      liveStatusLabel: message,
      showBottomBorder: showBottomBorder,
      padding: padding,
      overflowTrigger: overflowTrigger,
      actions: [
        if (conn.localHubSupported && conn.isLocalMode)
          FButton(
            key: const Key('shell.hubRestartLocalButton'),
            variant: FButtonVariant.outline,
            size: FButtonSizeVariant.xs,
            mainAxisSize: MainAxisSize.min,
            onPress: conn.checkingHealth
                ? null
                : () async {
                    final bloc = context.read<ConnectionBloc>();
                    if (conn.localInspection?.running == false) {
                      onActionTriggered?.call();
                      bloc.add(const LocalHubRestartRequested());
                      return;
                    }
                    final confirmed = await showConfirmActionDialog(
                      context,
                      title: '重启本机 SuperAgent 服务？',
                      description: '若本机服务仍在运行，重启将中断正在执行的工单与 Agent 进程，并短暂断开与本机 Hub 的连接。确认继续？',
                      confirmLabel: '确认重启',
                      destructive: true,
                    );
                    if (!confirmed || !context.mounted) return;
                    onActionTriggered?.call();
                    bloc.add(const LocalHubRestartRequested());
                  },
            child: const Text('重启本机服务'),
          ),
        FButton(
          key: const Key('shell.hubRetryButton'),
          variant: FButtonVariant.outline,
          size: FButtonSizeVariant.xs,
          mainAxisSize: MainAxisSize.min,
          prefix: conn.checkingHealth
              ? const SizedBox(
                  width: 12,
                  height: 12,
                  child: FCircularProgress(
                    size: FCircularProgressSizeVariant.xs,
                  ),
                )
              : null,
          onPress: conn.checkingHealth
              ? null
              : () {
                  onActionTriggered?.call();
                  context.read<ConnectionBloc>().add(
                    const ConnectionHealthCheckTicked(),
                  );
                },
          child: Text(conn.checkingHealth ? '重试中…' : '立即重试'),
        ),
      ],
    );
  }
}

class RealtimeDegradedBanner extends StatelessWidget {
  final HubConnectionState conn;
  final Widget? overflowTrigger;
  final bool announceLiveRegion;
  final bool showBottomBorder;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onActionTriggered;

  const RealtimeDegradedBanner({
    super.key,
    required this.conn,
    this.overflowTrigger,
    this.announceLiveRegion = true,
    this.showBottomBorder = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    this.onActionTriggered,
  });

  @override
  Widget build(BuildContext context) {
    const message = '实时更新已暂停，正在后台自动重连（仍可正常操作，可手动刷新获取最新状态）';
    return ShellStatusBanner(
      containerKey: const Key('shell.realtimeDegradedBanner'),
      severity: ShellBannerSeverity.warning,
      icon: FLucideIcons.wifiOff,
      message: message,
      liveStatusKind: announceLiveRegion ? LiveStatusKind.alert : null,
      liveStatusLabel: message,
      showBottomBorder: showBottomBorder,
      padding: padding,
      overflowTrigger: overflowTrigger,
      actions: [
        FButton(
          key: const Key('shell.realtimeRefreshButton'),
          variant: FButtonVariant.outline,
          size: FButtonSizeVariant.xs,
          mainAxisSize: MainAxisSize.min,
          onPress: () {
            onActionTriggered?.call();
            context.read<ConnectionBloc>().add(const ConnectionRefreshed());
          },
          child: const Text('立即刷新'),
        ),
      ],
    );
  }
}

class PauseBanner extends StatelessWidget {
  final HubConnectionState conn;
  final Widget? overflowTrigger;
  final bool announceLiveRegion;
  final bool showBottomBorder;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onActionTriggered;

  const PauseBanner({
    super.key,
    required this.conn,
    this.overflowTrigger,
    this.announceLiveRegion = true,
    this.showBottomBorder = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    this.onActionTriggered,
  });

  @override
  Widget build(BuildContext context) {
    final pause = conn.hubStatus?.pauseItem;
    final detail = [
      if (pause?.by != null) '操作人: ${pause!.by}',
      if (pause?.reason != null) '原因: ${pause!.reason}',
    ].join(' · ');
    final message = 'Hub 已暂停派发与评估${detail.isEmpty ? '' : '（$detail）'}';

    return ShellStatusBanner(
      containerKey: const Key('shell.pauseBanner'),
      severity: ShellBannerSeverity.warning,
      icon: FLucideIcons.circlePause,
      message: message,
      liveStatusKind: announceLiveRegion ? LiveStatusKind.status : null,
      liveStatusLabel: message,
      showBottomBorder: showBottomBorder,
      padding: padding,
      overflowTrigger: overflowTrigger,
      actions: [
        if (conn.user?.admin == true)
          FButton(
            key: const Key('shell.resumeBannerButton'),
            variant: FButtonVariant.outline,
            size: FButtonSizeVariant.xs,
            mainAxisSize: MainAxisSize.min,
            prefix: conn.isTogglingPause
                ? const ExcludeSemantics(
                    child: SizedBox(
                      width: 12,
                      height: 12,
                      child: FCircularProgress(
                        size: FCircularProgressSizeVariant.xs,
                      ),
                    ),
                  )
                : null,
            onPress: conn.isTogglingPause
                ? null
                : () {
                    onActionTriggered?.call();
                    context.read<ConnectionBloc>().add(
                      const ConnectionPauseToggled(),
                    );
                  },
            child: Text(conn.isTogglingPause ? '恢复中…' : '恢复运行'),
          ),
      ],
    );
  }
}

class MainSessionDegradedBanner extends StatelessWidget {
  final HubConnectionState conn;
  final Widget? overflowTrigger;
  final bool showBottomBorder;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onActionTriggered;
  final BuildContext? navigationContext;

  const MainSessionDegradedBanner({
    super.key,
    required this.conn,
    this.overflowTrigger,
    this.showBottomBorder = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    this.onActionTriggered,
    this.navigationContext,
  });

  @override
  Widget build(BuildContext context) {
    final reasonText = formatDegradedReasons(conn.degradedReasons);
    final reasonSuffix = reasonText.isNotEmpty ? '（$reasonText）' : '';

    return ShellStatusBanner(
      containerKey: const Key('shell.mainSessionDegradedBanner'),
      severity: ShellBannerSeverity.warning,
      icon: FLucideIcons.triangleAlert,
      message: '主会话未启用$reasonSuffix：对话路由、角色协作与 /plan 已停用。请在主会话配置中填写模型凭证以立即启用。',
      showBottomBorder: showBottomBorder,
      padding: padding,
      overflowTrigger: overflowTrigger,
      actions: [
        FButton(
          key: const Key('shell.mainSessionDegradedBanner.configure'),
          variant: FButtonVariant.outline,
          size: FButtonSizeVariant.xs,
          mainAxisSize: MainAxisSize.min,
          onPress: () async {
            final navContext = navigationContext ?? context;
            final cubit = navContext.read<ShellLayoutCubit>();
            onActionTriggered?.call();
            if (cubit.state.section != NavSection.mainSession) {
              final proceed = await confirmDiscardBeforeGovernanceNavigation(
                navContext,
              );
              if (!proceed || !navContext.mounted || cubit.isClosed) return;
            }
            if (cubit.isClosed) return;
            cubit.selectSection(NavSection.mainSession);
          },
          child: const Text('查看配置'),
        ),
      ],
    );
  }
}

class WorkspaceReadinessBanner extends StatelessWidget {
  final bool missingProjects;
  final bool missingExecutors;
  final bool executorsNeedLogin;
  final bool isAdmin;
  final VoidCallback onOpenSetup;
  final VoidCallback onDismiss;

  const WorkspaceReadinessBanner({
    super.key,
    required this.missingProjects,
    required this.missingExecutors,
    this.executorsNeedLogin = false,
    required this.isAdmin,
    required this.onOpenSetup,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final baseMessage = switch ((
      missingProjects,
      missingExecutors,
      executorsNeedLogin,
    )) {
      (true, true, _) => '工作区尚未配置项目仓库与本机执行器，完成配置后即可自动派发任务。',
      (true, false, true) => '工作区尚未添加项目仓库，且已配置的本机 CLI 尚未登录，完成后即可自动派发任务。',
      (true, false, false) => '工作区尚未添加项目仓库，添加后即可在项目上下文中推进任务。',
      (false, true, _) => '工作区尚未配置本机执行器，启用后即可自动执行代码任务。',
      (false, false, true) => '已配置本机执行器，但尚无已登录的本机 CLI，请先完成 CLI 登录。',
      (false, false, false) => '',
    };
    final message = isAdmin ? baseMessage : '$baseMessage（需由管理员配置）';
    final actionLabel = missingProjects
        ? '新建项目'
        : executorsNeedLogin
        ? '去登录 CLI'
        : '配置执行器';

    return ShellStatusBanner(
      containerKey: const Key('shell.workspaceReadinessBanner'),
      severity: ShellBannerSeverity.info,
      icon: FLucideIcons.sparkles,
      message: message,
      actions: [
        if (isAdmin)
          FButton(
            key: const Key('shell.workspaceReadinessBanner.action'),
            variant: FButtonVariant.outline,
            size: FButtonSizeVariant.xs,
            mainAxisSize: MainAxisSize.min,
            onPress: onOpenSetup,
            child: Text(actionLabel),
          ),
        AppIconButton(
          key: const Key('shell.workspaceReadinessBanner.dismiss'),
          semanticLabel: '关闭初始化提示',
          variant: FButtonVariant.ghost,
          size: FButtonSizeVariant.xs,
          onPress: onDismiss,
          child: Icon(FLucideIcons.x, size: 14, color: tokens.statusInfo),
        ),
      ],
    );
  }
}
