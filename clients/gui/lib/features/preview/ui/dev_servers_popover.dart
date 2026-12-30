import 'dart:math' as math;

import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/focusable_interactive_control.dart';

/// Popover menu listing Hub-managed `.superagent/launch.json` dev servers with
/// Start / Stop / Restart controls, `Detect Dev Servers`, and `Edit launch.json`.
class DevServersPopover extends StatelessWidget {
  final List<PreviewServerStateView> servers;
  final int runningCount;
  final bool hasConfig;
  final bool isAdmin;
  final bool busy;
  final void Function(PreviewServerStateView server) onSelectServer;
  final void Function(PreviewServerStateView server) onStartServer;
  final void Function(PreviewServerStateView server) onStopServer;
  final void Function(PreviewServerStateView server) onRestartServer;
  final VoidCallback onDetectServers;
  final VoidCallback? onEditLaunchJson;
  final double? availableWidth;

  const DevServersPopover({
    super.key,
    required this.servers,
    required this.runningCount,
    required this.hasConfig,
    required this.isAdmin,
    required this.busy,
    required this.onSelectServer,
    required this.onStartServer,
    required this.onStopServer,
    required this.onRestartServer,
    required this.onDetectServers,
    this.onEditLaunchJson,
    this.availableWidth,
  });

  Color _dotColor(AppVisualTokens tokens, PreviewServerStateView server) {
    if (server.isRunning) return tokens.statusLive;
    if (server.isStarting) return tokens.statusWarning;
    if (server.isError) return tokens.dangerText;
    return tokens.textTertiary;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;

    return FPopover(
      popoverAnchor: Alignment.topRight,
      childAnchor: Alignment.bottomRight,
      spacing: const FPortalSpacing(6),
      popoverBuilder: (popoverCtx, controller) {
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
                    if (hasConfig && onEditLaunchJson != null) ...[
                      const SizedBox(width: 8),
                      FocusableInteractiveControl(
                        key: const Key('preview.devServers.editLaunchJson'),
                        button: true,
                        semanticLabel: previewEditLaunchJsonLabel,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        onTap: () {
                          controller.hide();
                          onEditLaunchJson!();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          child: Text(
                            previewEditLaunchJsonLabel,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: tokens.link,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Container(height: 1, color: tokens.hairline),
              if (servers.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    '尚未配置开发服务，可点击下方按钮自动检测项目框架。',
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
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: FocusableInteractiveControl(
                                    key: Key(
                                      'preview.devServers.item.${s.name}',
                                    ),
                                    button: true,
                                    semanticLabel: '切换到 ${s.name} (${s.url})',
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusSm,
                                    ),
                                    onTap: () {
                                      controller.hide();
                                      onSelectServer(s);
                                    },
                                    builder: (ctx, hovered, _) => Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: hovered
                                            ? tokens.hover
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(
                                          AppVisualTokens.radiusSm,
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Container(
                                            width: 7,
                                            height: 7,
                                            decoration: BoxDecoration(
                                              color: _dotColor(tokens, s),
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Flexible(
                                                      child: Text(
                                                        s.name,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: theme
                                                            .typography
                                                            .body
                                                            .xs
                                                            .copyWith(
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600,
                                                              color: tokens
                                                                  .textPrimary,
                                                            ),
                                                      ),
                                                    ),
                                                    const SizedBox(width: 5),
                                                    Text(
                                                      ':${s.port}',
                                                      style: theme
                                                          .typography
                                                          .body
                                                          .xs
                                                          .copyWith(
                                                            fontSize: 11,
                                                            color: tokens
                                                                .textTertiary,
                                                          ),
                                                    ),
                                                  ],
                                                ),
                                                Text(
                                                  s.lastError?.isNotEmpty ==
                                                          true
                                                      ? s.lastError!
                                                      : s.command,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: theme
                                                      .typography
                                                      .body
                                                      .xs
                                                      .copyWith(
                                                        fontSize: 11,
                                                        color:
                                                            s
                                                                    .lastError
                                                                    ?.isNotEmpty ==
                                                                true
                                                            ? tokens.dangerText
                                                            : tokens
                                                                  .textSecondary,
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
                                  if (s.isRunning || s.isStarting) ...[
                                    AppIconButton.compact(
                                      key: Key(
                                        'preview.devServers.restart.${s.name}',
                                      ),
                                      semanticLabel: '重启 ${s.name}',
                                      tooltip: '重启',
                                      onPress: busy
                                          ? null
                                          : () {
                                              controller.hide();
                                              onRestartServer(s);
                                            },
                                      child: Icon(
                                        FLucideIcons.rotateCw,
                                        size: 13,
                                        color: tokens.textSecondary,
                                      ),
                                    ),
                                    AppIconButton.compact(
                                      key: Key(
                                        'preview.devServers.stop.${s.name}',
                                      ),
                                      semanticLabel: '停止 ${s.name}',
                                      tooltip: '停止',
                                      onPress: busy
                                          ? null
                                          : () {
                                              controller.hide();
                                              onStopServer(s);
                                            },
                                      child: Icon(
                                        FLucideIcons.square,
                                        size: 12,
                                        color: tokens.dangerText,
                                      ),
                                    ),
                                  ] else
                                    AppIconButton.compact(
                                      key: Key(
                                        'preview.devServers.start.${s.name}',
                                      ),
                                      semanticLabel: '启动 ${s.name}',
                                      tooltip: '启动',
                                      onPress: busy
                                          ? null
                                          : () {
                                              controller.hide();
                                              onStartServer(s);
                                            },
                                      child: Icon(
                                        FLucideIcons.play,
                                        size: 13,
                                        color: tokens.statusSuccess,
                                      ),
                                    ),
                                ],
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              Container(height: 1, color: tokens.hairline),
              Padding(
                padding: const EdgeInsets.all(8),
                child: FButton(
                  key: const Key('preview.devServers.detect'),
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  onPress: (!isAdmin || busy)
                      ? null
                      : () {
                          controller.hide();
                          onDetectServers();
                        },
                  prefix: const Icon(FLucideIcons.sparkles, size: 13),
                  child: const Text('检测开发服务'),
                ),
              ),
            ],
          ),
        );
      },
      builder: (context, controller, _) => FocusableInteractiveControl(
        key: const Key('preview.devServers.trigger'),
        button: true,
        semanticLabel: '管理开发服务',
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        onTap: controller.toggle,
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
              const SizedBox(width: 4),
              Icon(
                FLucideIcons.chevronDown,
                size: 12,
                color: tokens.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
