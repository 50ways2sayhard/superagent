import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../connect/state/connection_bloc.dart';
import '../adapter/preview_webview_adapter.dart';
import '../state/preview_cubit.dart';
import 'detect_servers_dialog.dart';
import 'dev_servers_popover.dart';
import 'server_logs_drawer.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Right Dock Preview tab (`预览`) with slim browser toolbar, loopback URL bar,
/// viewport presets, Dev Servers popover, Auto-verify toggle + Verified badge,
/// embedded webview viewport, and collapsible Server Logs drawer.
class PreviewTab extends StatelessWidget {
  final String tabId;
  final String? rootPath;
  final String? projectName;
  final String? initialUrl;
  final int openSeq;
  final String? monoFontFamily;
  final double monoFontSize;
  final void Function(String path, {String? projectName})? onOpenFile;

  const PreviewTab({
    super.key,
    required this.tabId,
    this.rootPath,
    this.projectName,
    this.initialUrl,
    this.openSeq = 0,
    this.monoFontFamily,
    this.monoFontSize = 12,
    this.onOpenFile,
  });

  @override
  Widget build(BuildContext context) {
    return BlocProvider<PreviewCubit>(
      create: (ctx) => PreviewCubit(
        connection: ctx.read<ConnectionBloc>(),
        projectName: projectName,
        rootPath: rootPath,
        initialUrl: initialUrl,
      ),
      child: _PreviewTabView(
        rootPath: rootPath,
        projectName: projectName,
        initialUrl: initialUrl,
        openSeq: openSeq,
        monoFontFamily: monoFontFamily,
        monoFontSize: monoFontSize,
        onOpenFile: onOpenFile,
      ),
    );
  }
}

class _PreviewTabView extends StatefulWidget {
  final String? rootPath;
  final String? projectName;
  final String? initialUrl;
  final int openSeq;
  final String? monoFontFamily;
  final double monoFontSize;
  final void Function(String path, {String? projectName})? onOpenFile;

  const _PreviewTabView({
    this.rootPath,
    this.projectName,
    this.initialUrl,
    required this.openSeq,
    this.monoFontFamily,
    required this.monoFontSize,
    this.onOpenFile,
  });

  @override
  State<_PreviewTabView> createState() => _PreviewTabViewState();
}

class _PreviewTabViewState extends State<_PreviewTabView> {
  late final TextEditingController _urlController;
  PreviewWebViewController? _webViewController;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: widget.initialUrl ?? '');
  }

  @override
  void didUpdateWidget(covariant _PreviewTabView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.rootPath != oldWidget.rootPath ||
        widget.projectName != oldWidget.projectName ||
        widget.openSeq != oldWidget.openSeq) {
      context.read<PreviewCubit>().updateWorkspace(
        projectName: widget.projectName,
        rootPath: widget.rootPath,
        targetUrl: widget.initialUrl,
      );
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _handleDetectServers() async {
    final cubit = context.read<PreviewCubit>();
    final detection = await cubit.detectServers();
    if (!mounted || detection == null) return;
    final confirmed = await showDetectServersConfirmDialog(
      context,
      detection: detection,
    );
    if (!mounted || !confirmed) return;
    final saved = await cubit.saveConfig(
      detection.suggestedConfig,
      confirmed: true,
    );
    if (!mounted) return;
    if (saved) {
      ActionToastScope.maybeOf(context)
          ?.showInfo('已保存 .superagent/launch.json');
    }
  }

  Future<void> _handleStartServer(PreviewServerStateView server) async {
    final cubit = context.read<PreviewCubit>();
    var confirmed = server.approved;
    if (!confirmed) {
      confirmed = await showConfirmStartServerDialog(context, server: server);
      if (!mounted || !confirmed) return;
    }
    await cubit.startServer(server.name, confirmed: confirmed);
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = context.select(
      (ConnectionBloc b) => b.state.user?.admin == true,
    );
    final tokens = context.visualTokens;
    final theme = context.theme;

    return BlocConsumer<PreviewCubit, PreviewState>(
      listenWhen: (prev, curr) => prev.currentUrl != curr.currentUrl,
      listener: (context, state) {
        if (_urlController.text != state.currentUrl) {
          _urlController.text = state.currentUrl;
        }
      },
      builder: (context, state) {
        final cubit = context.read<PreviewCubit>();
        final activeServer = state.activeServer;
        final isRunning = activeServer?.isRunning ?? false;
        final ver = state.verification;

        return Column(
          key: const Key('preview.tab.root'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Slim browser & control toolbar
            Container(
              key: const Key('preview.toolbar'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: tokens.canvas,
                border: Border(bottom: BorderSide(color: tokens.hairline)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      AppIconButton.compact(
                        key: const Key('preview.toolbar.back'),
                        semanticLabel: '后退',
                        tooltip: '后退',
                        onPress: state.canGoBack
                            ? () {
                                cubit.goBack();
                                _webViewController?.goBack();
                              }
                            : null,
                        child: const Icon(LucideIcons.arrowLeft, size: 13),
                      ),
                      AppIconButton.compact(
                        key: const Key('preview.toolbar.forward'),
                        semanticLabel: '前进',
                        tooltip: '前进',
                        onPress: state.canGoForward
                            ? () {
                                cubit.goForward();
                                _webViewController?.goForward();
                              }
                            : null,
                        child: const Icon(LucideIcons.arrowRight, size: 13),
                      ),
                      AppIconButton.compact(
                        key: const Key('preview.toolbar.reload'),
                        semanticLabel: '刷新预览',
                        tooltip: '刷新预览',
                        onPress: () {
                          cubit.reload();
                          _webViewController?.reload();
                        },
                        child: const Icon(LucideIcons.rotateCw, size: 13),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Semantics(
                          label: '预览地址',
                          textField: true,
                          child: SaTextField(
                            key: const Key('preview.toolbar.urlField'),
                            controller: _urlController,
                            hint: 'http://localhost:3000',
                            onSubmitted: (value) => cubit.navigateToUrl(value),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      // Viewport presets
                      Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          color: tokens.softCard,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusSm,
                          ),
                          border: Border.all(color: tokens.hairline),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final preset in PreviewViewportPreset.values)
                              FocusableInteractiveControl(
                                key: Key('preview.viewport.${preset.name}'),
                                button: true,
                                selected: state.viewport == preset,
                                semanticLabel: '${preset.label}视口',
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusXs,
                                ),
                                onTap: () => cubit.setViewport(preset),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: state.viewport == preset
                                        ? tokens.elevated
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusXs,
                                    ),
                                  ),
                                  child: Icon(
                                    switch (preset) {
                                      PreviewViewportPreset.desktop =>
                                        LucideIcons.monitor,
                                      PreviewViewportPreset.tablet =>
                                        LucideIcons.tablet,
                                      PreviewViewportPreset.mobile =>
                                        LucideIcons.smartphone,
                                    },
                                    size: 13,
                                    color: state.viewport == preset
                                        ? tokens.textPrimary
                                        : tokens.textSecondary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      // Auto-verify toggle
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 32,
                            height: 24,
                            child: FittedBox(
                              fit: BoxFit.contain,
                              alignment: Alignment.centerLeft,
                              child: SaSwitch(
                                key: const Key(
                                  'preview.toolbar.autoVerifySwitch',
                                ),
                                semanticLabel: previewAutoVerifyLabel,
                                value: state.autoVerify,
                                enabled: isAdmin && !state.busy,
                                onChanged: (value) =>
                                    cubit.setAutoVerify(value),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          FocusableInteractiveControl(
                            button: true,
                            enabled: isAdmin && !state.busy,
                            semanticLabel: previewAutoVerifyLabel,
                            checked: state.autoVerify,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusXs,
                            ),
                            onTap: isAdmin && !state.busy
                                ? () => cubit.setAutoVerify(!state.autoVerify)
                                : null,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                                vertical: 2,
                              ),
                              child: Text(
                                previewAutoVerifyLabel,
                                maxLines: 1,
                                softWrap: false,
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11.5,
                                  color: tokens.textSecondary,
                                ),
                              ),
                            ),
                          ),
                          if (ver.isVerified) ...[
                            const SizedBox(width: 6),
                            Container(
                              key: const Key('preview.toolbar.verifiedBadge'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.statusSuccessSurface,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusLg,
                                ),
                                border: Border.all(
                                  color: tokens.statusSuccessBorder,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    LucideIcons.circleCheck,
                                    size: 12,
                                    color: tokens.statusSuccess,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    previewVerifiedLabel,
                                    style: theme.typography.body.xs.copyWith(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: tokens.statusSuccess,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ] else if (ver.isFailed) ...[
                            const SizedBox(width: 6),
                            Container(
                              key: const Key('preview.toolbar.failedBadge'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.dangerSurface,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusLg,
                                ),
                                border: Border.all(color: tokens.alertBorder),
                              ),
                              child: Text(
                                previewVerifyFailedLabel,
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.dangerText,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isAdmin) ...[
                            AppIconButton.compact(
                              key: const Key('preview.toolbar.verifyNow'),
                              semanticLabel: '立即验证当前页面',
                              tooltip: '立即截图验证',
                              onPress: state.busy
                                  ? null
                                  : () => cubit.verifyNow(),
                              child: const Icon(LucideIcons.camera, size: 13),
                            ),
                            const SizedBox(width: 6),
                          ],
                          DevServersPopover(
                            servers: state.servers,
                            runningCount: state.runningServerCount,
                            hasConfig: state.workspace?.hasConfig ?? false,
                            isAdmin: isAdmin,
                            busy: state.busy,
                            onSelectServer: (s) => cubit.navigateToUrl(s.url),
                            onStartServer: _handleStartServer,
                            onStopServer: (s) => cubit.stopServer(s.name),
                            onRestartServer: (s) => cubit.restartServer(s.name),
                            onDetectServers: _handleDetectServers,
                            onEditLaunchJson:
                                (state.workspace?.configPath.isNotEmpty ??
                                        false) &&
                                    widget.onOpenFile != null
                                ? () => widget.onOpenFile!(
                                    state.workspace!.configPath,
                                    projectName: state.projectName,
                                  )
                                : null,
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Error banner if any
            if (state.error != null && state.error!.isNotEmpty)
              Container(
                key: const Key('preview.errorBanner'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: tokens.dangerSurface,
                  border: Border(
                    bottom: BorderSide(color: tokens.alertDivider),
                  ),
                ),
                child: Text(
                  state.error!,
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.dangerText,
                  ),
                ),
              ),

            // First-time setup banner when no .superagent/launch.json exists
            if (state.workspace != null && !state.workspace!.hasConfig)
              Container(
                key: const Key('preview.emptyConfigBanner'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: tokens.statusInfoSurface,
                  border: Border(
                    bottom: BorderSide(color: tokens.statusInfoBorder),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.sparkles,
                      size: 14,
                      color: tokens.statusInfo,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '当前工作区尚未配置 .superagent/launch.json，可一键检测项目开发服务。',
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                    if (isAdmin) ...[
                      const SizedBox(width: 10),
                      SaButton.custom(
                        key: const Key('preview.emptyConfig.detectButton'),
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: state.busy ? null : _handleDetectServers,
                        child: const Text('检测开发服务'),
                      ),
                    ],
                  ],
                ),
              ),

            // Main preview viewport canvas
            Expanded(
              child: Container(
                color: tokens.panel,
                alignment: Alignment.topCenter,
                child: state.viewport.maxWidth == null
                    ? buildPreviewWebView(
                        url: state.currentUrl,
                        reloadSeq: state.reloadSeq,
                        screenshotDataUrl: ver.screenshotDataUrl,
                        isRunning: isRunning,
                        onControllerCreated: (c) => _webViewController = c,
                        onUrlChanged: cubit.syncUrlFromWebView,
                      )
                    : Container(
                        width: state.viewport.maxWidth,
                        margin: const EdgeInsets.symmetric(vertical: 12),
                        decoration: BoxDecoration(
                          color: tokens.canvas,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusMd,
                          ),
                          boxShadow: tokens.cardShadow,
                        ),
                        foregroundDecoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusMd,
                          ),
                          border: Border.all(color: tokens.borderSubtle),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: buildPreviewWebView(
                          url: state.currentUrl,
                          reloadSeq: state.reloadSeq,
                          screenshotDataUrl: ver.screenshotDataUrl,
                          isRunning: isRunning,
                          onControllerCreated: (c) => _webViewController = c,
                          onUrlChanged: cubit.syncUrlFromWebView,
                        ),
                      ),
              ),
            ),

            // Collapsible Server Logs drawer
            ServerLogsDrawer(
              open: state.logsOpen,
              logs: state.logs,
              serverFilter: state.logServerFilter,
              runningCount: state.runningServerCount,
              monoFontFamily: widget.monoFontFamily,
              monoFontSize: widget.monoFontSize,
              onToggle: cubit.toggleLogsDrawer,
              onClear: cubit.clearLogsLocal,
            ),
          ],
        );
      },
    );
  }
}
