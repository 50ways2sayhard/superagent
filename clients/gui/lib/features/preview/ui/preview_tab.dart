import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/async_state_widgets.dart';
import '../../../core/widgets/error_callout.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/live_status_region.dart';
import '../../../core/widgets/status_indicators.dart';
import '../../connect/state/connection_bloc.dart';
import '../adapter/preview_webview_adapter.dart';
import '../state/preview_cubit.dart';
import '../state/preview_session_registry.dart';
import 'detect_servers_dialog.dart';
import 'dev_servers_popover.dart';
import 'server_logs_drawer.dart';

/// Right Dock Preview tab (`预览`) with slim browser toolbar, loopback URL bar,
/// viewport presets, Dev Servers popover, Auto-verify toggle + Verified badge,
/// embedded webview viewport, and drag-resizable Server Logs split pane.
class PreviewTab extends StatelessWidget {
  final String tabId;
  final bool isActive;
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
    this.isActive = true,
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
    final child = _PreviewTabView(
      isActive: isActive,
      rootPath: rootPath,
      projectName: projectName,
      initialUrl: initialUrl,
      openSeq: openSeq,
      monoFontFamily: monoFontFamily,
      monoFontSize: monoFontSize,
      onOpenFile: onOpenFile,
    );
    final registry = context.read<PreviewSessionRegistry?>();
    if (registry != null) {
      final cubit = registry.cubitFor(
        tabId: tabId,
        projectName: projectName,
        rootPath: rootPath,
        initialUrl: initialUrl,
        isActive: isActive,
      );
      return BlocProvider<PreviewCubit>.value(value: cubit, child: child);
    }
    return BlocProvider<PreviewCubit>(
      create: (ctx) => PreviewCubit(
        connection: ctx.read<ConnectionBloc>(),
        projectName: projectName,
        rootPath: rootPath,
        initialUrl: initialUrl,
        isActive: isActive,
      ),
      child: child,
    );
  }
}

class _PreviewTabView extends StatefulWidget {
  final bool isActive;
  final String? rootPath;
  final String? projectName;
  final String? initialUrl;
  final int openSeq;
  final String? monoFontFamily;
  final double monoFontSize;
  final void Function(String path, {String? projectName})? onOpenFile;

  const _PreviewTabView({
    this.isActive = true,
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
  static final Expando<Object> _activeMountToken = Expando<Object>(
    'previewTabActiveMount',
  );
  static final Expando<int> _lastAppliedOpenSeq = Expando<int>(
    'previewTabAppliedOpenSeq',
  );

  late final TextEditingController _urlController;
  late final ScrollController _horizontalScrollController;
  final Object _mountToken = Object();
  PreviewCubit? _cubit;
  PreviewWebViewController? _webViewController;
  bool _controlsOpen = false;

  void _syncWorkspaceOnBind(PreviewCubit cubit) {
    final lastAppliedOpenSeq = _lastAppliedOpenSeq[cubit];
    final workspaceChanged =
        cubit.state.projectName != widget.projectName ||
        cubit.state.rootPath != widget.rootPath;
    final openSeqAdvanced =
        lastAppliedOpenSeq != null && widget.openSeq > lastAppliedOpenSeq;
    if (workspaceChanged || openSeqAdvanced) {
      cubit.updateWorkspace(
        projectName: widget.projectName,
        rootPath: widget.rootPath,
        targetUrl: widget.initialUrl,
      );
    }
    _lastAppliedOpenSeq[cubit] = widget.openSeq;
  }

  @override
  void initState() {
    super.initState();
    final cubit = context.read<PreviewCubit>();
    _cubit = cubit;
    _activeMountToken[cubit] = _mountToken;
    cubit.setTabActive(widget.isActive);
    _syncWorkspaceOnBind(cubit);
    final currentUrl = cubit.state.currentUrl;
    _urlController = TextEditingController(
      text: currentUrl.isNotEmpty ? currentUrl : (widget.initialUrl ?? ''),
    );
    _horizontalScrollController = ScrollController();
  }

  @override
  void didUpdateWidget(covariant _PreviewTabView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final cubit = context.read<PreviewCubit>();
    if (!identical(_cubit, cubit)) {
      final previous = _cubit;
      if (previous != null &&
          identical(_activeMountToken[previous], _mountToken)) {
        previous.setTabActive(false);
      }
      _cubit = cubit;
      _activeMountToken[cubit] = _mountToken;
      cubit.setTabActive(widget.isActive);
      _syncWorkspaceOnBind(cubit);
      final nextUrl = cubit.state.currentUrl.isNotEmpty
          ? cubit.state.currentUrl
          : (widget.initialUrl ?? '');
      if (_urlController.text != nextUrl) {
        _urlController.text = nextUrl;
      }
    } else {
      if (widget.isActive != oldWidget.isActive) {
        cubit.setTabActive(widget.isActive);
      }
      if (widget.rootPath != oldWidget.rootPath ||
          widget.projectName != oldWidget.projectName ||
          widget.openSeq != oldWidget.openSeq) {
        cubit.updateWorkspace(
          projectName: widget.projectName,
          rootPath: widget.rootPath,
          targetUrl: widget.initialUrl,
        );
        _lastAppliedOpenSeq[cubit] = widget.openSeq;
      }
    }
  }

  @override
  void dispose() {
    final cubit = _cubit;
    if (cubit != null && identical(_activeMountToken[cubit], _mountToken)) {
      cubit.setTabActive(false);
    }
    _urlController.dispose();
    _horizontalScrollController.dispose();
    super.dispose();
  }

  Future<void> _handleDetectServers() async {
    final cubit = context.read<PreviewCubit>();
    final detection = await cubit.detectServers();
    if (!mounted || detection == null) return;
    final result = await showDetectServersConfirmDialog(
      context,
      detection: detection,
    );
    if (!mounted || result.outcome == DetectServersDialogOutcome.cancel) return;
    if (result.outcome == DetectServersDialogOutcome.createEmptyAndOpen) {
      await _handleCreateLaunchJson();
      return;
    }
    final configToSave = result.config ?? detection.suggestedConfig;
    final saved = await cubit.saveConfig(configToSave, confirmed: true);
    if (!mounted) return;
    if (saved) {
      ActionToastScope.maybeOf(context)
          ?.showInfo('已保存 .superagent/launch.json');
    }
  }

  Future<void> _handleCreateLaunchJson() async {
    final cubit = context.read<PreviewCubit>();
    final saved = await cubit.saveConfig(
      const LaunchConfigView(version: 1, autoVerify: true, servers: []),
      confirmed: true,
    );
    if (!mounted || !saved) return;
    ActionToastScope.maybeOf(context)?.showInfo('已创建 .superagent/launch.json');
    final configPath = cubit.state.workspace?.configPath;
    if (configPath != null &&
        configPath.isNotEmpty &&
        widget.onOpenFile != null) {
      widget.onOpenFile!(configPath, projectName: cubit.state.projectName);
    }
  }

  Future<void> _handleStartServer(PreviewServerStateView server) async {
    final cubit = context.read<PreviewCubit>();
    if (!server.approved) {
      final confirmed = await showConfirmStartServerDialog(
        context,
        server: server,
      );
      if (!mounted || !confirmed) return;
      await cubit.startServer(server.name, confirmed: true);
      return;
    }
    final outcome = await cubit.startServer(server.name, confirmed: false);
    if (!mounted ||
        outcome != PreviewServerActionOutcome.confirmationRequired) {
      return;
    }
    await cubit.refresh(silent: true);
    if (!mounted) return;
    final latest =
        cubit.state.servers.where((s) => s.name == server.name).firstOrNull ??
        server;
    final reconfirmed = await showConfirmStartServerDialog(
      context,
      server: latest,
    );
    if (!mounted || !reconfirmed) return;
    await cubit.startServer(server.name, confirmed: true);
  }

  Future<void> _handleRestartServer(PreviewServerStateView server) async {
    final cubit = context.read<PreviewCubit>();
    if (!server.approved) {
      final confirmed = await showConfirmStartServerDialog(
        context,
        server: server,
        isRestart: true,
      );
      if (!mounted || !confirmed) return;
      await cubit.restartServer(server.name, confirmed: true);
      return;
    }
    final outcome = await cubit.restartServer(server.name, confirmed: false);
    if (!mounted ||
        outcome != PreviewServerActionOutcome.confirmationRequired) {
      return;
    }
    await cubit.refresh(silent: true);
    if (!mounted) return;
    final latest =
        cubit.state.servers.where((s) => s.name == server.name).firstOrNull ??
        server;
    final reconfirmed = await showConfirmStartServerDialog(
      context,
      server: latest,
      isRestart: true,
    );
    if (!mounted || !reconfirmed) return;
    await cubit.restartServer(server.name, confirmed: true);
  }

  String _viewportHeaderLabel(PreviewViewportPreset preset) {
    final width = preset.maxWidth?.toInt();
    return width == null ? preset.label : '${preset.label} · ${width}px (1:1)';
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
    ];
  }

  Widget _buildUrlField(PreviewCubit cubit, {required bool compact}) {
    return Expanded(
      child: Semantics(
        label: '预览地址',
        textField: true,
        child: SaTextField(
          key: const Key('preview.toolbar.urlField'),
          controller: _urlController,
          hint: 'http://localhost:3000',
          contentPadding: compact
              ? const EdgeInsets.symmetric(horizontal: 8, vertical: 5)
              : const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          onSubmitted: (value) => cubit.navigateToUrl(value),
        ),
      ),
    );
  }

  Widget _buildManualLoopbackBadge(AppVisualTokens tokens, AppThemeData theme) {
    return Container(
      key: const Key('preview.toolbar.manualLoopbackBadge'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Text(
        '手动回环',
        style: theme.typography.body.xs.copyWith(
          fontSize: 10,
          fontWeight: FontWeight.w500,
          color: tokens.textSecondary,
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
                    PreviewViewportPreset.desktop => LucideIcons.monitor,
                    PreviewViewportPreset.tablet => LucideIcons.tablet,
                    PreviewViewportPreset.mobile => LucideIcons.smartphone,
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
    AppThemeData theme, {
    required bool isAdmin,
    required bool canConfigure,
    required bool autoVerifyBusy,
  }) {
    final ver = state.verification;
    final configError = state.workspace?.configError?.trim();
    final hasConfigError = configError != null && configError.isNotEmpty;
    final hasValidConfig =
        (state.workspace?.hasConfig ?? false) && !hasConfigError;
    final canToggleAutoVerify =
        isAdmin && canConfigure && hasValidConfig && !autoVerifyBusy;

    Widget autoVerifyRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 32,
          height: 24,
          child: FittedBox(
            fit: BoxFit.contain,
            alignment: Alignment.centerLeft,
            child: SaSwitch(
              key: const Key('preview.toolbar.autoVerifySwitch'),
              semanticLabel: previewAutoVerifyLabel,
              value: state.autoVerify,
              enabled: canToggleAutoVerify,
              onChanged: (value) => cubit.setAutoVerify(value),
            ),
          ),
        ),
        const SizedBox(width: 6),
        ExcludeSemantics(
          child: ExcludeFocus(
            child: FocusableInteractiveControl(
              enabled: canToggleAutoVerify,
              button: false,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              onTap: canToggleAutoVerify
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
                    color: canToggleAutoVerify
                        ? tokens.textSecondary
                        : tokens.textTertiary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );

    if (!hasValidConfig) {
      autoVerifyRow = SaTooltip(
        key: const Key('preview.toolbar.autoVerifyTooltip'),
        message: previewAutoVerifyRequiresConfigTooltip,
        placement: SaTooltipPlacement.bottom,
        child: autoVerifyRow,
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        autoVerifyRow,
        if (ver.isVerified)
          LiveStatusRegion(
            label: previewVerifiedLabel,
            kind: LiveStatusKind.status,
            child: Container(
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
          )
        else if (ver.isFailed)
          LiveStatusRegion(
            label: previewVerifyFailedLabel,
            kind: LiveStatusKind.alert,
            child: Container(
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
          ),
      ],
    );
  }

  Widget _buildVerifyNowButton(
    PreviewCubit cubit, {
    required bool canConfigure,
    required bool verifyBusy,
  }) {
    return AppIconButton.compact(
      key: const Key('preview.toolbar.verifyNow'),
      semanticLabel: verifyBusy ? '正在截图验证' : '立即验证当前页面',
      tooltip: verifyBusy ? '正在截图验证…' : '立即截图验证',
      onPress: (!canConfigure || verifyBusy) ? null : () => cubit.verifyNow(),
      child: verifyBusy
          ? const SizedBox(
              width: 12,
              height: 12,
              child: FittedBox(child: SaSpinner(size: SaSpinnerSize.sm)),
            )
          : const Icon(LucideIcons.camera, size: 13),
    );
  }

  Widget _buildDevServersPopover(
    PreviewCubit cubit,
    PreviewState state, {
    required bool isAdmin,
    required bool canConfigure,
    double? availableWidth,
  }) {
    return DevServersPopover(
      servers: state.servers,
      runningCount: state.runningServerCount,
      hasConfig: state.workspace?.hasConfig ?? false,
      configError: state.workspace?.configError,
      isAdmin: isAdmin,
      canConfigure: canConfigure,
      busyActions: state.busyActions,
      availableWidth: availableWidth,
      onSelectServer: cubit.selectServer,
      onStartServer: _handleStartServer,
      onStopServer: (s) => cubit.stopServer(s.name),
      onRestartServer: _handleRestartServer,
      onDetectServers: _handleDetectServers,
      onEditLaunchJson:
          (state.workspace?.configPath.isNotEmpty ?? false) &&
              widget.onOpenFile != null
          ? () => widget.onOpenFile!(
              state.workspace!.configPath,
              projectName: state.projectName,
            )
          : null,
      onCreateLaunchJson: isAdmin && canConfigure
          ? _handleCreateLaunchJson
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
            LucideIcons.slidersHorizontal,
            size: 13,
            color: _controlsOpen ? tokens.textPrimary : tokens.textSecondary,
          ),
          if (ver.isVerified || ver.isFailed)
            Positioned(
              top: -3,
              right: -3,
              child: AccessibleStatusIndicator(
                key: const Key('preview.toolbar.controlsStatusDot'),
                tone: ver.isVerified
                    ? StatusTone.success
                    : StatusTone.attention,
                iconSize: 10,
                colorOverride: ver.isVerified
                    ? tokens.statusSuccess
                    : tokens.dangerText,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildToolbarSection(
    PreviewCubit cubit,
    PreviewState state,
    AppVisualTokens tokens,
    AppThemeData theme, {
    required bool isNarrow,
    required bool isAdmin,
    required bool canConfigure,
    required bool autoVerifyBusy,
    required bool verifyBusy,
    required double availableWidth,
  }) {
    final ver = state.verification;
    final isManualLoopback = state.mountMode == PreviewMountMode.manualLoopback;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const Key('preview.toolbar'),
          padding: EdgeInsets.symmetric(
            horizontal: isNarrow ? 8 : 10,
            vertical: isNarrow ? 3 : 6,
          ),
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
                  SizedBox(width: isNarrow ? 4 : 6),
                  _buildUrlField(cubit, compact: isNarrow),
                  if (!isNarrow && isManualLoopback) ...[
                    const SizedBox(width: 6),
                    _buildManualLoopbackBadge(tokens, theme),
                  ],
                  SizedBox(width: isNarrow ? 4 : 6),
                  if (isNarrow)
                    _buildControlsToggleButton(ver, tokens)
                  else
                    _buildViewportPresets(cubit, state, tokens),
                ],
              ),
              if (!isNarrow) ...[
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
                      canConfigure: canConfigure,
                      autoVerifyBusy: autoVerifyBusy,
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isAdmin) ...[
                          _buildVerifyNowButton(
                            cubit,
                            canConfigure: canConfigure,
                            verifyBusy: verifyBusy,
                          ),
                          const SizedBox(width: 6),
                        ],
                        _buildDevServersPopover(
                          cubit,
                          state,
                          isAdmin: isAdmin,
                          canConfigure: canConfigure,
                          availableWidth: availableWidth,
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        if (isNarrow && _controlsOpen)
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
                      canConfigure: canConfigure,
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
                      canConfigure: canConfigure,
                      autoVerifyBusy: autoVerifyBusy,
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isManualLoopback) ...[
                          _buildManualLoopbackBadge(tokens, theme),
                          if (isAdmin) const SizedBox(width: 6),
                        ],
                        if (isAdmin)
                          _buildVerifyNowButton(
                            cubit,
                            canConfigure: canConfigure,
                            verifyBusy: verifyBusy,
                          ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildErrorBanner(
    BuildContext context,
    PreviewFailure failure,
    PreviewCubit cubit,
  ) {
    final tokens = context.visualTokens;
    final theme = context.theme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
      child: ErrorCallout.custom(
        key: const Key('preview.errorBanner'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        borderRadius: AppVisualTokens.radiusSm,
        child: Row(
          children: [
            Icon(LucideIcons.circleAlert, size: 16, color: tokens.dangerText),
            const SizedBox(width: 8),
            Expanded(
              child: LiveStatusRegion(
                label: failure.message,
                kind: LiveStatusKind.alert,
                child: Text(
                  failure.message,
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.dangerText,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            if (failure.retryable) ...[
              const SizedBox(width: 8),
              SaButton.custom(
                key: const Key('preview.errorBanner.retry'),
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: () => cubit.retryLastFailure(),
                child: const Text('重试'),
              ),
            ],
            const SizedBox(width: 4),
            AppIconButton.compact(
              key: const Key('preview.errorBanner.dismiss'),
              semanticLabel: '关闭错误提示',
              tooltip: '关闭',
              onPress: cubit.dismissFailure,
              child: Icon(LucideIcons.x, size: 13, color: tokens.dangerText),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUnconfiguredPrompt(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    return Container(
      key: const Key('preview.unconfiguredView'),
      color: tokens.canvas,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: tokens.softCard,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Icon(
                LucideIcons.folderSearch,
                size: 20,
                color: tokens.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '尚未绑定本地工作区',
              textAlign: TextAlign.center,
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '请在工作台选择或关联一个本地项目以启用开发服务检测与日志流；也可直接在上方地址栏输入本地回环地址（如 http://localhost:3000）进行手动预览。',
              textAlign: TextAlign.center,
              style: theme.typography.body.xs.copyWith(
                color: tokens.textSecondary,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildViewportBody(
    BuildContext context,
    PreviewState state,
    PreviewCubit cubit,
  ) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final ver = state.verification;

    if (state.isLoading && state.workspace == null) {
      return Container(
        color: tokens.canvas,
        alignment: Alignment.center,
        child: const AsyncLoadingIndicator(
          key: Key('preview.loadingIndicator'),
          label: '正在加载预览工作区…',
          showLabel: true,
        ),
      );
    }

    if (state.isUnconfigured && state.mountMode == PreviewMountMode.fallback) {
      return _buildUnconfiguredPrompt(context);
    }

    final webView = buildPreviewWebView(
      url: state.currentUrl,
      reloadSeq: state.reloadSeq,
      screenshotDataUrl: ver.screenshotDataUrl,
      mountMode: state.mountMode,
      isRunning: state.mountMode == PreviewMountMode.managedServer,
      onControllerCreated: (c) => _webViewController = c,
      onUrlChanged: cubit.syncUrlFromWebView,
    );

    if (state.viewport.maxWidth == null) {
      return webView;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const Key('preview.viewport.header'),
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: tokens.panel,
            border: Border(bottom: BorderSide(color: tokens.hairline)),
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
                    previewPanLabel,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      color: tokens.textTertiary,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    LucideIcons.arrowLeftRight,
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
                  key: const Key('preview.viewport.horizontalScroll'),
                  controller: _horizontalScrollController,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.all(12),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: minContentWidth),
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Container(
                        key: const Key('preview.viewport.card'),
                        width: cardWidth,
                        height: cardHeight,
                        decoration: BoxDecoration(
                          color: tokens.canvas,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusMd,
                          ),
                          border: Border.all(color: tokens.borderSubtle),
                          boxShadow: tokens.cardShadow,
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: webView,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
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
        final autoVerifyBusy = state.isActionBusy(
          PreviewCubit.actionAutoVerify,
        );
        final verifyBusy = state.isActionBusy(PreviewCubit.actionVerify);
        final detectBusy = state.isActionBusy(PreviewCubit.actionDetect);
        final canConfigure = !state.isUnconfigured && state.workspace != null;

        return Column(
          key: const Key('preview.tab.root'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Slim browser & control toolbar (single-row + collapsible drawer below 420px)
            LayoutBuilder(
              builder: (context, constraints) {
                final isNarrow =
                    constraints.maxWidth < _narrowToolbarBreakpoint;
                return _buildToolbarSection(
                  cubit,
                  state,
                  tokens,
                  theme,
                  isNarrow: isNarrow,
                  isAdmin: isAdmin,
                  canConfigure: canConfigure,
                  autoVerifyBusy: autoVerifyBusy,
                  verifyBusy: verifyBusy,
                  availableWidth: constraints.maxWidth,
                );
              },
            ),

            // Recoverable error callout banner
            if (state.failure != null)
              _buildErrorBanner(context, state.failure!, cubit),

            // Red config error banner when .superagent/launch.json has parse or schema errors
            if (state.workspace?.configError != null &&
                state.workspace!.configError!.trim().isNotEmpty)
              Container(
                key: const Key('preview.configErrorBanner'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: tokens.dangerSurface,
                  border: Border(bottom: BorderSide(color: tokens.alertBorder)),
                ),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.circleAlert,
                      size: 15,
                      color: tokens.dangerText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: LiveStatusRegion(
                        label:
                            '$previewConfigErrorPrefix：${state.workspace!.configError!.trim()}',
                        kind: LiveStatusKind.alert,
                        child: Text(
                          '$previewConfigErrorPrefix：${state.workspace!.configError!.trim()}',
                          style: theme.typography.body.xs.copyWith(
                            color: tokens.dangerText,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                    if (isAdmin &&
                        state.workspace!.configPath.isNotEmpty &&
                        widget.onOpenFile != null) ...[
                      const SizedBox(width: 10),
                      SaButton.custom(
                        key: const Key('preview.configError.editButton'),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () => widget.onOpenFile!(
                          state.workspace!.configPath,
                          projectName: state.projectName,
                        ),
                        child: const Text(previewEditLaunchJsonLabel),
                      ),
                    ],
                  ],
                ),
              )
            // First-time setup banner when no .superagent/launch.json exists
            else if (state.isReady &&
                state.workspace != null &&
                !state.workspace!.hasConfig)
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
                        onPressed: detectBusy ? null : _handleDetectServers,
                        child: Text(detectBusy ? '检测中…' : '检测开发服务'),
                      ),
                    ],
                  ],
                ),
              ),

            // Split pane: Preview viewport canvas + drag-resizable Server Logs
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Container(
                        color: tokens.panel,
                        child: _buildViewportBody(context, state, cubit),
                      ),
                    ),
                    ServerLogsDrawer(
                      open: state.logsOpen,
                      logs: state.logs,
                      filteredLogs: state.filteredLogs,
                      serverNames: state.servers.map((s) => s.name).toList(),
                      serverFilter: state.logServerFilter,
                      streamFilters: state.logStreamFilters,
                      transportMode: state.logTransportMode,
                      runningCount: state.runningServerCount,
                      maxViewportHeight: constraints.maxHeight,
                      monoFontFamily: widget.monoFontFamily,
                      monoFontSize: widget.monoFontSize,
                      onToggle: cubit.toggleLogsDrawer,
                      onClear: cubit.clearLogsLocal,
                      onServerFilterChanged: cubit.setLogServerFilter,
                      onToggleStreamFilter: cubit.toggleLogStreamFilter,
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
