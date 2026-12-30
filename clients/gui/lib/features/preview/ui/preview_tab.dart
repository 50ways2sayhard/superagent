import 'dart:math' as math;

import 'package:forui/forui.dart';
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
  static const double _narrowToolbarBreakpoint = 420;

  late final TextEditingController _urlController;
  late final ScrollController _horizontalScrollController;
  PreviewWebViewController? _webViewController;
  bool _controlsOpen = false;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: widget.initialUrl ?? '');
    _horizontalScrollController = ScrollController();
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
    _horizontalScrollController.dispose();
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

  String _viewportHeaderLabel(PreviewViewportPreset preset) {
    final width = preset.maxWidth?.toInt();
    final name = switch (preset) {
      PreviewViewportPreset.desktop => 'Desktop',
      PreviewViewportPreset.tablet => 'Tablet',
      PreviewViewportPreset.mobile => 'Mobile',
    };
    return width == null ? name : '$name · ${width}px (1:1)';
  }

  List<Widget> _buildNavButtons(PreviewCubit cubit, PreviewState state) {
    return [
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
        child: const Icon(FLucideIcons.arrowLeft, size: 13),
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
        child: const Icon(FLucideIcons.arrowRight, size: 13),
      ),
      AppIconButton.compact(
        key: const Key('preview.toolbar.reload'),
        semanticLabel: '刷新预览',
        tooltip: '刷新预览',
        onPress: () {
          cubit.reload();
          _webViewController?.reload();
        },
        child: const Icon(FLucideIcons.rotateCw, size: 13),
      ),
    ];
  }

  Widget _buildUrlField(PreviewCubit cubit, {required bool compact}) {
    return Expanded(
      child: Semantics(
        label: '预览地址',
        textField: true,
        child: FTextField(
          key: const Key('preview.toolbar.urlField'),
          size: compact ? FTextFieldSizeVariant.sm : FTextFieldSizeVariant.md,
          control: FTextFieldControl.managed(controller: _urlController),
          hint: 'http://localhost:3000',
          onSubmit: (value) => cubit.navigateToUrl(value),
        ),
      ),
    );
  }

  Widget _buildViewportPresets(
    PreviewCubit cubit,
    PreviewState state,
    AppVisualTokens tokens,
  ) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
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
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              onTap: () => cubit.setViewport(preset),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                  color: state.viewport == preset
                      ? tokens.elevated
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                ),
                child: Icon(
                  switch (preset) {
                    PreviewViewportPreset.desktop => FLucideIcons.monitor,
                    PreviewViewportPreset.tablet => FLucideIcons.tablet,
                    PreviewViewportPreset.mobile => FLucideIcons.smartphone,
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
    );
  }

  Widget _buildAutoVerifyGroup(
    PreviewCubit cubit,
    PreviewState state,
    AppVisualTokens tokens,
    FThemeData theme, {
    required bool isAdmin,
  }) {
    final ver = state.verification;
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 32,
              height: 24,
              child: FittedBox(
                fit: BoxFit.contain,
                alignment: Alignment.centerLeft,
                child: FSwitch(
                  key: const Key('preview.toolbar.autoVerifySwitch'),
                  semanticsLabel: previewAutoVerifyLabel,
                  value: state.autoVerify,
                  enabled: isAdmin && !state.busy,
                  onChange: (value) => cubit.setAutoVerify(value),
                ),
              ),
            ),
            const SizedBox(width: 6),
            FocusableInteractiveControl(
              enabled: isAdmin && !state.busy,
              button: true,
              semanticLabel: previewAutoVerifyLabel,
              checked: state.autoVerify,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              onTap: isAdmin && !state.busy
                  ? () => cubit.setAutoVerify(!state.autoVerify)
                  : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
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
          ],
        ),
        if (ver.isVerified)
          Container(
            key: const Key('preview.toolbar.verifiedBadge'),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: tokens.statusSuccessSurface,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
              border: Border.all(color: tokens.statusSuccessBorder),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  FLucideIcons.circleCheck,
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
          )
        else if (ver.isFailed)
          Container(
            key: const Key('preview.toolbar.failedBadge'),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: tokens.dangerSurface,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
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
    );
  }

  Widget _buildVerifyNowButton(PreviewCubit cubit, PreviewState state) {
    return AppIconButton.compact(
      key: const Key('preview.toolbar.verifyNow'),
      semanticLabel: '立即验证当前页面',
      tooltip: '立即截图验证',
      onPress: state.busy ? null : () => cubit.verifyNow(),
      child: const Icon(FLucideIcons.camera, size: 13),
    );
  }

  Widget _buildDevServersPopover(
    PreviewCubit cubit,
    PreviewState state, {
    required bool isAdmin,
    double? availableWidth,
  }) {
    return DevServersPopover(
      servers: state.servers,
      runningCount: state.runningServerCount,
      hasConfig: state.workspace?.hasConfig ?? false,
      isAdmin: isAdmin,
      busy: state.busy,
      availableWidth: availableWidth,
      onSelectServer: (s) => cubit.navigateToUrl(s.url),
      onStartServer: _handleStartServer,
      onStopServer: (s) => cubit.stopServer(s.name),
      onRestartServer: (s) => cubit.restartServer(s.name),
      onDetectServers: _handleDetectServers,
      onEditLaunchJson:
          (state.workspace?.configPath.isNotEmpty ?? false) &&
              widget.onOpenFile != null
          ? () => widget.onOpenFile!(
              state.workspace!.configPath,
              projectName: state.projectName,
            )
          : null,
    );
  }

  Widget _buildControlsToggleButton(
    PreviewVerificationStateView ver,
    AppVisualTokens tokens,
  ) {
    final statusSuffix = ver.isVerified
        ? '（已验证）'
        : ver.isFailed
        ? '（验证失败）'
        : '';
    return AppIconButton.compact(
      key: const Key('preview.toolbar.controlsToggle'),
      semanticLabel: '${_controlsOpen ? '收起预览控制面板' : '展开预览控制面板'}$statusSuffix',
      tooltip: '控制面板',
      selected: _controlsOpen,
      expanded: _controlsOpen,
      onPress: () => setState(() => _controlsOpen = !_controlsOpen),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Icon(
            FLucideIcons.slidersHorizontal,
            size: 13,
            color: _controlsOpen ? tokens.textPrimary : tokens.textSecondary,
          ),
          if (ver.isVerified || ver.isFailed)
            Positioned(
              top: -2,
              right: -2,
              child: Container(
                key: const Key('preview.toolbar.controlsStatusDot'),
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: ver.isVerified
                      ? tokens.statusSuccess
                      : tokens.dangerText,
                  shape: BoxShape.circle,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildNarrowToolbarAndDrawer(
    PreviewCubit cubit,
    PreviewState state,
    AppVisualTokens tokens,
    FThemeData theme, {
    required bool isAdmin,
    required double availableWidth,
  }) {
    final ver = state.verification;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const Key('preview.toolbar'),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: tokens.canvas,
            border: Border(bottom: BorderSide(color: tokens.hairline)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ..._buildNavButtons(cubit, state),
              const SizedBox(width: 4),
              _buildUrlField(cubit, compact: true),
              const SizedBox(width: 4),
              _buildControlsToggleButton(ver, tokens),
            ],
          ),
        ),
        if (_controlsOpen)
          Container(
            key: const Key('preview.controlsDrawer'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: tokens.softCard,
              border: Border(bottom: BorderSide(color: tokens.hairline)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _buildViewportPresets(cubit, state, tokens),
                    _buildDevServersPopover(
                      cubit,
                      state,
                      isAdmin: isAdmin,
                      availableWidth: availableWidth,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _buildAutoVerifyGroup(
                      cubit,
                      state,
                      tokens,
                      theme,
                      isAdmin: isAdmin,
                    ),
                    if (isAdmin) _buildVerifyNowButton(cubit, state),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildWideToolbar(
    PreviewCubit cubit,
    PreviewState state,
    AppVisualTokens tokens,
    FThemeData theme, {
    required bool isAdmin,
    required double availableWidth,
  }) {
    return Container(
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
              ..._buildNavButtons(cubit, state),
              const SizedBox(width: 6),
              _buildUrlField(cubit, compact: false),
              const SizedBox(width: 6),
              _buildViewportPresets(cubit, state, tokens),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _buildAutoVerifyGroup(
                cubit,
                state,
                tokens,
                theme,
                isAdmin: isAdmin,
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isAdmin) ...[
                    _buildVerifyNowButton(cubit, state),
                    const SizedBox(width: 6),
                  ],
                  _buildDevServersPopover(
                    cubit,
                    state,
                    isAdmin: isAdmin,
                    availableWidth: availableWidth,
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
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
            // Slim browser & control toolbar (single-row + collapsible drawer below 420px)
            LayoutBuilder(
              builder: (context, constraints) {
                final isNarrow =
                    constraints.maxWidth < _narrowToolbarBreakpoint;
                if (isNarrow) {
                  return _buildNarrowToolbarAndDrawer(
                    cubit,
                    state,
                    tokens,
                    theme,
                    isAdmin: isAdmin,
                    availableWidth: constraints.maxWidth,
                  );
                }
                return _buildWideToolbar(
                  cubit,
                  state,
                  tokens,
                  theme,
                  isAdmin: isAdmin,
                  availableWidth: constraints.maxWidth,
                );
              },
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
                      FLucideIcons.sparkles,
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
                      FButton(
                        key: const Key('preview.emptyConfig.detectButton'),
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: state.busy ? null : _handleDetectServers,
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
                child: state.viewport.maxWidth == null
                    ? buildPreviewWebView(
                        url: state.currentUrl,
                        reloadSeq: state.reloadSeq,
                        screenshotDataUrl: ver.screenshotDataUrl,
                        isRunning: isRunning,
                        onControllerCreated: (c) => _webViewController = c,
                        onUrlChanged: cubit.syncUrlFromWebView,
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            key: const Key('preview.viewport.header'),
                            height: 28,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: tokens.panel,
                              border: Border(
                                bottom: BorderSide(color: tokens.hairline),
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _viewportHeaderLabel(state.viewport),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.typography.body.xs.copyWith(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      'Pan',
                                      style: theme.typography.body.xs.copyWith(
                                        fontSize: 11,
                                        color: tokens.textTertiary,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Icon(
                                      FLucideIcons.arrowLeftRight,
                                      size: 12,
                                      color: tokens.textTertiary,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: LayoutBuilder(
                              builder: (ctx, canvasConstraints) {
                                final cardWidth = state.viewport.maxWidth!;
                                final cardHeight = math.max(
                                  0.0,
                                  canvasConstraints.maxHeight - 24,
                                );
                                final minContentWidth = math.max(
                                  0.0,
                                  canvasConstraints.maxWidth - 24,
                                );
                                return Scrollbar(
                                  controller: _horizontalScrollController,
                                  thumbVisibility: true,
                                  child: SingleChildScrollView(
                                    key: const Key(
                                      'preview.viewport.horizontalScroll',
                                    ),
                                    controller: _horizontalScrollController,
                                    scrollDirection: Axis.horizontal,
                                    padding: const EdgeInsets.all(12),
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        minWidth: minContentWidth,
                                      ),
                                      child: Align(
                                        alignment: Alignment.topCenter,
                                        child: Container(
                                          key: const Key(
                                            'preview.viewport.card',
                                          ),
                                          width: cardWidth,
                                          height: cardHeight,
                                          decoration: BoxDecoration(
                                            color: tokens.canvas,
                                            borderRadius: BorderRadius.circular(
                                              AppVisualTokens.radiusMd,
                                            ),
                                            border: Border.all(
                                              color: tokens.borderSubtle,
                                            ),
                                            boxShadow: tokens.cardShadow,
                                          ),
                                          clipBehavior: Clip.antiAlias,
                                          child: buildPreviewWebView(
                                            url: state.currentUrl,
                                            reloadSeq: state.reloadSeq,
                                            screenshotDataUrl:
                                                ver.screenshotDataUrl,
                                            isRunning: isRunning,
                                            onControllerCreated: (c) =>
                                                _webViewController = c,
                                            onUrlChanged:
                                                cubit.syncUrlFromWebView,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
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
