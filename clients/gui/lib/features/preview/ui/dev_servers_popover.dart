import 'dart:math' as math;

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/live_status_region.dart';
import '../state/preview_cubit.dart';

/// Popover menu listing Hub-managed `.superagent/launch.json` dev servers with
/// per-server Start / Stop / Restart controls, `Detect Dev Servers`, and
/// `Edit launch.json` / `创建 launch.json`.
class DevServersPopover extends StatelessWidget {
  final List<PreviewServerStateView> servers;
  final int runningCount;
  final bool hasConfig;
  final String? configError;
  final bool isAdmin;
  final bool canConfigure;
  final Map<String, String> busyActions;
  final void Function(PreviewServerStateView server) onSelectServer;
  final void Function(PreviewServerStateView server) onStartServer;
  final void Function(PreviewServerStateView server) onStopServer;
  final void Function(PreviewServerStateView server) onRestartServer;
  final VoidCallback onDetectServers;
  final VoidCallback? onEditLaunchJson;
  final VoidCallback? onCreateLaunchJson;
  final double? availableWidth;

  const DevServersPopover({
    super.key,
    required this.servers,
    required this.runningCount,
    required this.hasConfig,
    this.configError,
    required this.isAdmin,
    this.canConfigure = true,
    this.busyActions = const {},
    required this.onSelectServer,
    required this.onStartServer,
    required this.onStopServer,
    required this.onRestartServer,
    required this.onDetectServers,
    this.onEditLaunchJson,
    this.onCreateLaunchJson,
    this.availableWidth,
  });

  Color _dotColor(AppVisualTokens tokens, PreviewServerStateView server) {
    if (server.isRunning) return tokens.statusLive;
    if (server.isStarting) return tokens.statusWarning;
    if (server.isError) return tokens.dangerText;
    return tokens.textTertiary;
  }

  String? get _triggerBusyLabel {
    for (final entry in busyActions.entries) {
      if (entry.key.startsWith('server:') ||
          entry.key == PreviewCubit.actionDetect ||
          entry.key == PreviewCubit.actionSaveConfig) {
        return entry.value;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final detectBusy = busyActions.containsKey(PreviewCubit.actionDetect);
    final saveBusy = busyActions.containsKey(PreviewCubit.actionSaveConfig);
    final triggerBusy = _triggerBusyLabel;
    final trimmedConfigError = configError?.trim();
    final hasConfigError =
        trimmedConfigError != null && trimmedConfigError.isNotEmpty;

    return SaPopover(
      alignEnd: true,
      popupGap: 6,
      minWidth: 0,
      bare: true,
      contentBuilder: (popoverCtx, close) {
        final viewportWidth = MediaQuery.sizeOf(popoverCtx).width;
        final effectiveMaxWidth = availableWidth != null
            ? math.min(viewportWidth, availableWidth!)
            : viewportWidth;
        final popoverWidth = math.max(
          0.0,
          math.min(310.0, effectiveMaxWidth - 24.0),
        );
        return Container(
          key: const Key('preview.devServers.popover'),
          width: popoverWidth,
          decoration: BoxDecoration(
            color: tokens.elevated,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            border: Border.all(color: tokens.borderSubtle),
            boxShadow: tokens.popoverShadow,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 10, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        previewManagedServicesLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                          color: tokens.textTertiary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if ((hasConfig || hasConfigError) &&
                        onEditLaunchJson != null)
                      FocusableInteractiveControl(
                        key: const Key('preview.devServers.editLaunchJson'),
                        button: true,
                        semanticLabel: previewEditLaunchJsonLabel,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        onTap: () {
                          close();
                          onEditLaunchJson!();
                        },
                        // live-region-static
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          decoration: hasConfigError
                              ? BoxDecoration(
                                  color: tokens.dangerSurface,
                                  borderRadius: BorderRadius.circular(
                                    AppVisualTokens.radiusXs,
                                  ),
                                  border: Border.all(color: tokens.alertBorder),
                                )
                              : null,
                          child: Text(
                            previewEditLaunchJsonLabel,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: hasConfigError
                                  ? tokens.dangerText
                                  : tokens.link,
                              fontWeight: hasConfigError
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      )
                    else if (!hasConfig &&
                        isAdmin &&
                        canConfigure &&
                        onCreateLaunchJson != null)
                      FocusableInteractiveControl(
                        key: const Key('preview.devServers.createLaunchJson'),
                        button: true,
                        semanticLabel: '创建 launch.json',
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        onTap: saveBusy
                            ? null
                            : () {
                                close();
                                onCreateLaunchJson!();
                              },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          child: Text(
                            '创建 launch.json',
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: saveBusy
                                  ? tokens.textTertiary
                                  : tokens.link,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Container(height: 1, color: tokens.hairline),
              if (!canConfigure)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    '当前预览未绑定本地工作区，请先选择项目或直接在地址栏输入手动回环地址。',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                )
              else if (hasConfigError)
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Container(
                    key: const Key('preview.devServers.configError'),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: tokens.dangerSurface,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusSm,
                      ),
                      border: Border.all(color: tokens.alertBorder),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(
                            LucideIcons.circleAlert,
                            size: 14,
                            color: tokens.dangerText,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: LiveStatusRegion(
                            label:
                                '$previewConfigErrorPrefix（.superagent/launch.json）：$trimmedConfigError',
                            kind: LiveStatusKind.alert,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '$previewConfigErrorPrefix（.superagent/launch.json）',
                                  style: theme.typography.body.xs.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: tokens.dangerText,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  trimmedConfigError,
                                  style: theme.typography.body.xs.copyWith(
                                    fontSize: 11,
                                    color: tokens.dangerText,
                                    height: 1.4,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else if (servers.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    '尚未配置开发服务，可点击下方按钮自动检测项目框架，或直接创建 launch.json。',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final s in servers)
                          _buildServerRow(
                            context: popoverCtx,
                            close: close,
                            server: s,
                            tokens: tokens,
                            theme: theme,
                          ),
                      ],
                    ),
                  ),
                ),
              Container(height: 1, color: tokens.hairline),
              Padding(
                padding: const EdgeInsets.all(8),
                child: SaButton.custom(
                  key: const Key('preview.devServers.detect'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  onPressed: (!isAdmin || !canConfigure || detectBusy)
                      ? null
                      : () {
                          close();
                          onDetectServers();
                        },
                  leading: detectBusy
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: FittedBox(
                            child: SaSpinner(size: SaSpinnerSize.sm),
                          ),
                        )
                      : const Icon(LucideIcons.sparkles, size: 13),
                  child: Text(detectBusy ? '正在检测…' : '检测开发服务'),
                ),
              ),
            ],
          ),
        );
      },
      triggerBuilder: (context, _, toggle) => FocusableInteractiveControl(
        key: const Key('preview.devServers.trigger'),
        button: true,
        semanticLabel: '管理开发服务',
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        onTap: toggle,
        builder: (ctx, hovered, _) => Container(
          constraints: const BoxConstraints(minHeight: 28),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: hovered ? tokens.hover : tokens.card,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: runningCount > 0
                      ? tokens.statusLive
                      : tokens.textTertiary,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                formatPreviewDevServersCount(runningCount),
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: tokens.textPrimary,
                ),
              ),
              if (triggerBusy != null) ...[
                const SizedBox(width: 6),
                Container(
                  key: const Key('preview.devServers.busyChip'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.softCard,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 10,
                        height: 10,
                        child: FittedBox(
                          child: SaSpinner(size: SaSpinnerSize.sm),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        triggerBusy,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 10,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Icon(
                LucideIcons.chevronDown,
                size: 12,
                color: tokens.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildServerRow({
    required BuildContext context,
    required VoidCallback close,
    required PreviewServerStateView server,
    required AppVisualTokens tokens,
    required AppThemeData theme,
  }) {
    final serverBusy = busyActions.containsKey(
      PreviewCubit.serverActionKey(server.name),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: FocusableInteractiveControl(
              key: Key('preview.devServers.item.${server.name}'),
              button: true,
              semanticLabel: '切换到 ${server.name} (${server.url})',
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              onTap: () {
                close();
                onSelectServer(server);
              },
              builder: (ctx, hovered, _) => Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: hovered ? tokens.hover : Colors.transparent,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: _dotColor(tokens, server),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  server.name,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.typography.body.xs.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: tokens.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                ':${server.port}',
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11,
                                  color: tokens.textTertiary,
                                ),
                              ),
                            ],
                          ),
                          Text(
                            server.lastError?.isNotEmpty == true
                                ? server.lastError!
                                : server.command,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: server.lastError?.isNotEmpty == true
                                  ? tokens.dangerText
                                  : tokens.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (isAdmin) ...[
            if (serverBusy)
              Padding(
                key: Key('preview.devServers.spinner.${server.name}'),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: const SizedBox(
                  width: 13,
                  height: 13,
                  child: FittedBox(child: SaSpinner(size: SaSpinnerSize.sm)),
                ),
              )
            else if (server.isRunning || server.isStarting) ...[
              AppIconButton.compact(
                key: Key('preview.devServers.restart.${server.name}'),
                semanticLabel: '重启 ${server.name}',
                tooltip: '重启',
                onPress: () {
                  close();
                  onRestartServer(server);
                },
                child: Icon(
                  LucideIcons.rotateCw,
                  size: 13,
                  color: tokens.textSecondary,
                ),
              ),
              AppIconButton.compact(
                key: Key('preview.devServers.stop.${server.name}'),
                semanticLabel: '停止 ${server.name}',
                tooltip: '停止',
                onPress: () {
                  close();
                  onStopServer(server);
                },
                child: Icon(
                  LucideIcons.square,
                  size: 12,
                  color: tokens.dangerText,
                ),
              ),
            ] else
              AppIconButton.compact(
                key: Key('preview.devServers.start.${server.name}'),
                semanticLabel: '启动 ${server.name}',
                tooltip: '启动',
                onPress: () {
                  close();
                  onStartServer(server);
                },
                child: Icon(
                  LucideIcons.play,
                  size: 13,
                  color: tokens.statusSuccess,
                ),
              ),
          ],
        ],
      ),
    );
  }
}
