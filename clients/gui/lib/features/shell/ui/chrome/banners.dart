import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../connect/state/connection_bloc.dart';
import '../../state/shell_layout_cubit.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/live_status_region.dart';

class ErrorNotificationBanner extends StatelessWidget {
  final String message;

  const ErrorNotificationBanner({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return Container(
      key: const Key('shell.errorBanner'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.colors.destructive)),
      ),
      child: Row(
        children: [
          Icon(
            FLucideIcons.triangleAlert,
            size: 14,
            color: theme.colors.destructive,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: LiveStatusRegion(
              label: message,
              kind: LiveStatusKind.alert,
              child: Text(
                message,
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.destructive,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          AppIconButton(
            key: const Key('shell.errorBanner.dismiss'),
            semanticLabel: '关闭错误提示',
            variant: FButtonVariant.ghost,
            size: FButtonSizeVariant.xs,
            onPress: () => context.read<ConnectionBloc>().add(
              const ConnectionErrorCleared(),
            ),
            child: Icon(
              FLucideIcons.x,
              size: 14,
              color: theme.colors.destructive,
            ),
          ),
        ],
      ),
    );
  }
}

class HubUnreachableBanner extends StatelessWidget {
  final HubConnectionState conn;

  const HubUnreachableBanner({super.key, required this.conn});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return Container(
      key: const Key('shell.hubOfflineBanner'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: context.visualTokens.dangerSurface,
        border: Border(
          bottom: BorderSide(color: context.visualTokens.hairline),
        ),
      ),
      child: Row(
        children: [
          Icon(FLucideIcons.wifiOff, size: 16, color: theme.colors.destructive),
          const SizedBox(width: 8),
          Expanded(
            child: LiveStatusRegion(
              label: '与 Hub 的连接已中断（${conn.hubUrl}），正在自动重试，恢复后数据会自动刷新',
              kind: LiveStatusKind.alert,
              child: Text(
                '与 Hub 的连接已中断（${conn.hubUrl}），正在自动重试，恢复后数据会自动刷新',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w500,
                  color: theme.colors.destructive,
                ),
              ),
            ),
          ),
          if (conn.localHubSupported && conn.isLocalMode) ...[
            FButton(
              key: const Key('shell.hubRestartLocalButton'),
              variant: FButtonVariant.outline,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: conn.checkingHealth
                  ? null
                  : () => context.read<ConnectionBloc>().add(
                      const LocalHubRestartRequested(),
                    ),
              child: const Text('重启本机服务'),
            ),
            const SizedBox(width: 8),
          ],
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
                : () => context.read<ConnectionBloc>().add(
                    const ConnectionHealthCheckTicked(),
                  ),
            child: Text(conn.checkingHealth ? '重试中…' : '立即重试'),
          ),
        ],
      ),
    );
  }
}

class RealtimeDegradedBanner extends StatelessWidget {
  final HubConnectionState conn;

  const RealtimeDegradedBanner({super.key, required this.conn});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      key: const Key('shell.realtimeDegradedBanner'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.statusWarningSurface,
        border: Border(bottom: BorderSide(color: tokens.statusWarningBorder)),
      ),
      child: Row(
        children: [
          Icon(FLucideIcons.wifiOff, size: 14, color: tokens.statusWarning),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '实时更新已暂停，正在后台自动重连（仍可正常操作，可手动刷新获取最新状态）',
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w500,
                color: tokens.statusWarning,
              ),
            ),
          ),
          const SizedBox(width: 8),
          FButton(
            key: const Key('shell.realtimeRefreshButton'),
            variant: FButtonVariant.outline,
            size: FButtonSizeVariant.xs,
            mainAxisSize: MainAxisSize.min,
            onPress: () =>
                context.read<ConnectionBloc>().add(const ConnectionRefreshed()),
            child: const Text('立即刷新'),
          ),
        ],
      ),
    );
  }
}

class PauseBanner extends StatelessWidget {
  final HubConnectionState conn;

  const PauseBanner({super.key, required this.conn});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final pause = conn.hubStatus?.pauseItem;
    final detail = [
      if (pause?.by != null) '操作人: ${pause!.by}',
      if (pause?.reason != null) '原因: ${pause!.reason}',
    ].join(' · ');

    return Container(
      key: const Key('shell.pauseBanner'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colors.secondary,
        border: Border(
          bottom: BorderSide(color: context.visualTokens.hairline),
        ),
      ),
      child: Row(
        children: [
          const Icon(FLucideIcons.circlePause, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: LiveStatusRegion(
              label: 'Hub 已暂停派发与评估${detail.isEmpty ? '' : '（$detail）'}',
              kind: LiveStatusKind.status,
              child: Text(
                'Hub 已暂停派发与评估${detail.isEmpty ? '' : '（$detail）'}',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          if (conn.user?.admin == true)
            FButton(
              key: const Key('shell.resumeBannerButton'),
              variant: FButtonVariant.outline,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: () => context.read<ConnectionBloc>().add(
                const ConnectionPauseToggled(),
              ),
              child: const Text('恢复运行'),
            ),
        ],
      ),
    );
  }
}

class MainSessionDegradedBanner extends StatelessWidget {
  final HubConnectionState conn;

  const MainSessionDegradedBanner({super.key, required this.conn});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final reasons = conn.degradedReasons;
    final reasonSuffix = reasons.isNotEmpty ? '（${reasons.join(', ')}）' : '';

    return Container(
      key: const Key('shell.mainSessionDegradedBanner'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colors.secondary,
        border: Border(
          bottom: BorderSide(color: context.visualTokens.hairline),
        ),
      ),
      child: Row(
        children: [
          Icon(
            FLucideIcons.triangleAlert,
            size: 16,
            color: theme.colors.destructive,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '主会话未启用$reasonSuffix：对话路由、角色协作与 /plan 已停用。请在主会话配置中填写模型凭证以立即启用。',
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          FButton(
            key: const Key('shell.mainSessionDegradedBanner.configure'),
            variant: FButtonVariant.outline,
            size: FButtonSizeVariant.xs,
            mainAxisSize: MainAxisSize.min,
            onPress: () => context.read<ShellLayoutCubit>().selectSection(
              NavSection.mainSession,
            ),
            child: const Text('查看配置'),
          ),
        ],
      ),
    );
  }
}

class WorkspaceReadinessBanner extends StatelessWidget {
  final bool missingProjects;
  final bool missingExecutors;
  final bool isAdmin;
  final VoidCallback onOpenSetup;
  final VoidCallback onDismiss;

  const WorkspaceReadinessBanner({
    super.key,
    required this.missingProjects,
    required this.missingExecutors,
    required this.isAdmin,
    required this.onOpenSetup,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final baseMessage = switch ((missingProjects, missingExecutors)) {
      (true, true) => '工作区尚未配置项目仓库与本机执行器，完成配置后即可自动派发任务。',
      (true, false) => '工作区尚未添加项目仓库，添加后即可在项目上下文中推进任务。',
      (false, true) => '工作区尚未配置本机执行器，启用后即可自动执行代码任务。',
      (false, false) => '',
    };
    final message = isAdmin ? baseMessage : '$baseMessage（需由管理员配置）';
    final actionLabel = missingProjects ? '新建项目' : '配置执行器';

    return Container(
      key: const Key('shell.workspaceReadinessBanner'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Row(
        children: [
          Icon(FLucideIcons.sparkles, size: 14, color: tokens.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w500,
                color: tokens.textPrimary,
              ),
            ),
          ),
          if (isAdmin) ...[
            const SizedBox(width: 8),
            FButton(
              key: const Key('shell.workspaceReadinessBanner.action'),
              variant: FButtonVariant.outline,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: onOpenSetup,
              child: Text(actionLabel),
            ),
          ],
          const SizedBox(width: 4),
          AppIconButton(
            key: const Key('shell.workspaceReadinessBanner.dismiss'),
            semanticLabel: '关闭初始化提示',
            variant: FButtonVariant.ghost,
            size: FButtonSizeVariant.xs,
            onPress: onDismiss,
            child: Icon(FLucideIcons.x, size: 14, color: tokens.textSecondary),
          ),
        ],
      ),
    );
  }
}
