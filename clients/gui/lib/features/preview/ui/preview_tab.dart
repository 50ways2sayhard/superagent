import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../connect/state/connection_bloc.dart';
import '../../shell/state/right_dock_cubit.dart';
import '../adapter/preview_webview_adapter.dart';
import '../state/preview_cubit.dart';

/// Embedded Right Dock `Preview` (`预览`) tab:
/// - Slim browser toolbar (Back / Forward / Reload, monospace loopback URL bar,
///   viewport preset selector, `Auto-verify` switch + emerald `Verified` badge,
///   and `Dev Servers (N)` managed-services popover).
/// - Detection & explicit confirmation banner when `.superagent/launch.json` is
///   missing or user clicks `Detect Dev Servers`.
/// - Main loopback preview canvas (native macOS `WKWebView` / Web iframe).
/// - Collapsible bottom `Server Logs` drawer (~116px when expanded).
class PreviewTab extends StatefulWidget {
  final RightPanelTab tab;
  final String? monoFontFamily;
  final void Function(String filePath, {String? projectName, String? rootPath})?
  onOpenConfigFile;

  const PreviewTab({
    super.key,
    required this.tab,
    this.monoFontFamily,
    this.onOpenConfigFile,
  });

  @override
  State<PreviewTab> createState() => _PreviewTabState();
}

class _PreviewTabState extends State<PreviewTab> {
  late final PreviewCubit _cubit;
  late final TextEditingController _urlController;
  final FocusNode _urlFocusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: widget.tab.previewUrl ?? '');
    _cubit = PreviewCubit(
      connection: context.read<ConnectionBloc>(),
      initialRootPath: widget.tab.rootPath,
      initialProjectName: widget.tab.projectName,
      initialUrl: widget.tab.previewUrl,
      initialServerName: widget.tab.previewServerName,
    );
    if (widget.tab.rootPath != null || widget.tab.projectName != null) {
      _cubit.refresh();
    }
  }

  @override
  void didUpdateWidget(covariant PreviewTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed =
        oldWidget.tab.rootPath != widget.tab.rootPath ||
        oldWidget.tab.projectName != widget.tab.projectName ||
        oldWidget.tab.previewUrl != widget.tab.previewUrl ||
        oldWidget.tab.previewServerName != widget.tab.previewServerName ||
        oldWidget.tab.openSeq != widget.tab.openSeq;
    if (changed) {
      _cubit.bindWorkspace(
        rootPath: widget.tab.rootPath,
        projectName: widget.tab.projectName,
        url: widget.tab.previewUrl,
        serverName: widget.tab.previewServerName,
      );
    }
  }

  @override
  void dispose() {
    _urlFocusNode.dispose();
    _urlController.dispose();
    _cubit.close();
    super.dispose();
  }

  void _syncUrlController(String url) {
    if (_urlFocusNode.hasFocus) return;
    if (_urlController.text != url) {
      _urlController.text = url;
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider<PreviewCubit>.value(
      value: _cubit,
      child: BlocConsumer<PreviewCubit, PreviewState>(
        listenWhen: (prev, curr) => prev.currentUrl != curr.currentUrl,
        listener: (_, state) => _syncUrlController(state.currentUrl),
        builder: (context, state) {
          final tokens = context.visualTokens;
          final isAdmin = context.select(
            (ConnectionBloc b) => b.state.user?.admin == true,
          );
          return Container(
            key: Key('preview.tab.${widget.tab.id}'),
            color: tokens.canvas,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _PreviewToolbar(
                  state: state,
                  isAdmin: isAdmin,
                  urlController: _urlController,
                  urlFocusNode: _urlFocusNode,
                  monoFontFamily: widget.monoFontFamily,
                  onEditLaunchJson: () {
                    final configPath = state.snapshot?.configPath;
                    if (configPath != null && configPath.isNotEmpty) {
                      widget.onOpenConfigFile?.call(
                        configPath,
                        projectName: state.projectName,
                        rootPath: state.rootPath,
                      );
                    }
                  },
                ),
                if (state.error != null && state.error!.isNotEmpty)
                  _PreviewErrorBanner(
                    message: state.error!,
                    onDismiss: () => _cubit.refresh(silent: true),
                  ),
                if (state.pendingDetection != null)
                  _DetectionConfirmationBanner(
                    detection: state.pendingDetection!,
                    isAdmin: isAdmin,
                    busy: state.loading,
                    onApproveSave: () =>
                        _cubit.approveAndSaveDetectedConfig(startFirst: false),
                    onApproveAndStart: () =>
                        _cubit.approveAndSaveDetectedConfig(startFirst: true),
                    onDismiss: _cubit.dismissDetection,
                  ),
                Expanded(
                  child: _PreviewCanvasArea(
                    state: state,
                    isAdmin: isAdmin,
                    onDetect: _cubit.detectServers,
                    onStartServer: _cubit.startServer,
                  ),
                ),
                _ServerLogsDrawer(
                  state: state,
                  monoFontFamily: widget.monoFontFamily,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PreviewToolbar extends StatelessWidget {
  final PreviewState state;
  final bool isAdmin;
  final TextEditingController urlController;
  final FocusNode urlFocusNode;
  final String? monoFontFamily;
  final VoidCallback onEditLaunchJson;

  const _PreviewToolbar({
    required this.state,
    required this.isAdmin,
    required this.urlController,
    required this.urlFocusNode,
    required this.monoFontFamily,
    required this.onEditLaunchJson,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final cubit = context.read<PreviewCubit>();
    final verification = state.lastVerification;
    final isVerified = verification != null && verification.verified;

    return Container(
      key: const Key('preview.toolbar'),
      constraints: const BoxConstraints(minHeight: 42),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: tokens.canvas,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Row(
        children: [
          AppIconButton.compact(
            key: const Key('preview.toolbar.back'),
            semanticLabel: '后退',
            tooltip: '后退',
            onPress: state.canGoBack ? cubit.goBack : null,
            child: Icon(
              FLucideIcons.arrowLeft,
              size: 14,
              color: state.canGoBack ? tokens.textPrimary : tokens.textTertiary,
            ),
          ),
          AppIconButton.compact(
            key: const Key('preview.toolbar.forward'),
            semanticLabel: '前进',
            tooltip: '前进',
            onPress: state.canGoForward ? cubit.goForward : null,
            child: Icon(
              FLucideIcons.arrowRight,
              size: 14,
              color: state.canGoForward
                  ? tokens.textPrimary
                  : tokens.textTertiary,
            ),
          ),
          AppIconButton.compact(
            key: const Key('preview.toolbar.reload'),
            semanticLabel: '刷新预览',
            tooltip: '刷新预览',
            onPress: cubit.reload,
            child: Icon(
              FLucideIcons.rotateCw,
              size: 14,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Container(
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: tokens.card,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                border: Border.all(color: tokens.hairline),
              ),
              child: Row(
                children: [
                  Icon(
                    FLucideIcons.lock,
                    size: 12,
                    color: tokens.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Semantics(
                      label: '本地预览地址',
                      textField: true,
                      child: EditableText(
                        key: const Key('preview.toolbar.urlInput'),
                        controller: urlController,
                        focusNode: urlFocusNode,
                        style: theme.typography.body.xs.copyWith(
                          fontFamily: monoFontFamily ?? 'monospace',
                          fontSize: 12,
                          color: tokens.textPrimary,
                        ),
                        cursorColor: tokens.textPrimary,
                        backgroundCursorColor: tokens.hover,
                        maxLines: 1,
                        onSubmitted: cubit.navigateToUrl,
                        inputFormatters: [
                          FilteringTextInputFormatter.singleLineFormatter,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          _ViewportPresetButton(
            current: state.viewport,
            onSelected: cubit.setViewportPreset,
          ),
          const SizedBox(width: 6),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Auto-verify',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  color: tokens.textSecondary,
                ),
              ),
              const SizedBox(width: 4),
              Transform.scale(
                scale: 0.78,
                child: FSwitch(
                  key: const Key('preview.toolbar.autoVerifySwitch'),
                  semanticsLabel: '自动验证',
                  value: state.autoVerify,
                  onChange: (enabled) => cubit.setAutoVerify(enabled),
                ),
              ),
            ],
          ),
          const SizedBox(width: 4),
          AppTooltip(
            message: verification != null
                ? verification.summary
                : '点击运行一次实时页面验证',
            child: FocusableInteractiveControl(
              key: const Key('preview.toolbar.verifiedBadge'),
              button: true,
              semanticLabel: isVerified ? '已验证，点击重新验证' : '运行页面验证',
              borderRadius: BorderRadius.circular(999),
              onTap: (isAdmin && !state.verifying) ? cubit.runVerify : null,
              builder: (context, hovered, _) {
                final bg = isVerified
                    ? const Color(0xFFECFDF5)
                    : (hovered ? tokens.hover : tokens.card);
                final border = isVerified
                    ? const Color(0xFFA7F3D0)
                    : tokens.hairline;
                final fg = isVerified
                    ? const Color(0xFF047857)
                    : tokens.textSecondary;
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: state.verifying
                              ? const Color(0xFFD97706)
                              : isVerified
                              ? const Color(0xFF10B981)
                              : tokens.textTertiary,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        state.verifying
                            ? 'Verifying'
                            : isVerified
                            ? 'Verified'
                            : 'Verify',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: fg,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 6),
          _DevServersPopoverButton(
            state: state,
            isAdmin: isAdmin,
            monoFontFamily: monoFontFamily,
            onEditLaunchJson: onEditLaunchJson,
          ),
        ],
      ),
    );
  }
}

class _ViewportPresetButton extends StatelessWidget {
  final PreviewViewportPreset current;
  final void Function(PreviewViewportPreset) onSelected;

  const _ViewportPresetButton({
    required this.current,
    required this.onSelected,
  });

  IconData get _icon => switch (current) {
    PreviewViewportPreset.desktop => FLucideIcons.monitor,
    PreviewViewportPreset.tablet => FLucideIcons.tablet,
    PreviewViewportPreset.mobile => FLucideIcons.smartphone,
  };

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return FPopoverMenu(
      menuAnchor: Alignment.topRight,
      childAnchor: Alignment.bottomRight,
      spacing: const FPortalSpacing(4),
      menuBuilder: (menuContext, controller, _) => [
        FItemGroup(
          divider: FItemDivider.none,
          children: [
            for (final preset in PreviewViewportPreset.values)
              FItem(
                key: Key('preview.viewport.${preset.name}'),
                prefix: Icon(switch (preset) {
                  PreviewViewportPreset.desktop => FLucideIcons.monitor,
                  PreviewViewportPreset.tablet => FLucideIcons.tablet,
                  PreviewViewportPreset.mobile => FLucideIcons.smartphone,
                }, size: 14),
                title: Text(preset.label),
                suffix: current == preset
                    ? const Icon(FLucideIcons.check, size: 13)
                    : null,
                onPress: () {
                  controller.hide();
                  onSelected(preset);
                },
              ),
          ],
        ),
      ],
      builder: (context, controller, _) => AppIconButton.compact(
        key: const Key('preview.toolbar.viewport'),
        semanticLabel: '切换预览视口尺寸 (${current.label})',
        tooltip: '视口预设: ${current.label}',
        onPress: controller.toggle,
        child: Icon(_icon, size: 14, color: tokens.textPrimary),
      ),
    );
  }
}

class _DevServersPopoverButton extends StatelessWidget {
  final PreviewState state;
  final bool isAdmin;
  final String? monoFontFamily;
  final VoidCallback onEditLaunchJson;

  const _DevServersPopoverButton({
    required this.state,
    required this.isAdmin,
    required this.monoFontFamily,
    required this.onEditLaunchJson,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final cubit = context.read<PreviewCubit>();
    final servers = state.servers;
    final runningCount = state.snapshot?.runningCount ?? 0;

    return FPopover(
      popoverAnchor: Alignment.topRight,
      childAnchor: Alignment.bottomRight,
      spacing: const FPortalSpacing(6),
      hideRegion: FPopoverHideRegion.excludeChild,
      popoverBuilder: (popoverCtx, controller) => Container(
        key: const Key('preview.servers.popover'),
        width: 300,
        decoration: BoxDecoration(
          color: tokens.card,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          border: Border.all(color: tokens.hairline),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              child: Row(
                children: [
                  Text(
                    'Managed Services',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '.superagent/launch.json',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        fontFamily: monoFontFamily ?? 'monospace',
                        color: tokens.textSecondary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: tokens.hairline),
            if (servers.isEmpty)
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      state.hasLaunchJson
                          ? 'launch.json 中尚未配置开发服务器。'
                          : '未找到 .superagent/launch.json 配置。',
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    FButton(
                      key: const Key('preview.servers.detectButton'),
                      size: FButtonSizeVariant.xs,
                      onPress: state.detecting
                          ? null
                          : () {
                              controller.hide();
                              cubit.detectServers();
                            },
                      child: Text(
                        state.detecting ? '正在检测...' : 'Detect Dev Servers',
                      ),
                    ),
                  ],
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
                      for (final server in servers)
                        _ManagedServerRow(
                          server: server,
                          selected: state.selectedServer?.name == server.name,
                          busy: state.mutatingServer == server.name,
                          isAdmin: isAdmin,
                          monoFontFamily: monoFontFamily,
                          onSelect: () {
                            cubit.selectServer(server.name);
                            controller.hide();
                          },
                          onStart: () => cubit.startServer(server.name),
                          onRestart: () => cubit.restartServer(server.name),
                          onStop: () => cubit.stopServer(server.name),
                        ),
                    ],
                  ),
                ),
              ),
            Divider(height: 1, color: tokens.hairline),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: FocusableInteractiveControl(
                      key: const Key('preview.servers.editLaunchJson'),
                      button: true,
                      semanticLabel: '编辑 launch.json',
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusSm,
                      ),
                      onTap: () {
                        controller.hide();
                        if (state.hasLaunchJson) {
                          onEditLaunchJson();
                        } else {
                          cubit.detectServers();
                        }
                      },
                      builder: (context, hovered, _) => Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: hovered ? tokens.hover : Colors.transparent,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusSm,
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                state.hasLaunchJson
                                    ? 'Edit launch.json'
                                    : 'Detect Dev Servers',
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 12,
                                  color: tokens.textPrimary,
                                ),
                              ),
                            ),
                            Icon(
                              FLucideIcons.externalLink,
                              size: 13,
                              color: tokens.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      builder: (context, controller, _) => FocusableInteractiveControl(
        key: const Key('preview.toolbar.devServersButton'),
        button: true,
        semanticLabel: '管理开发服务器 (${servers.length})',
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        onTap: controller.toggle,
        builder: (context, hovered, _) => Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: hovered ? tokens.hover : tokens.card,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
            border: Border.all(color: tokens.hairline),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: runningCount > 0
                      ? const Color(0xFF10B981)
                      : tokens.textTertiary,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                'Dev Servers (${servers.length})',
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

class _ManagedServerRow extends StatelessWidget {
  final DevServerView server;
  final bool selected;
  final bool busy;
  final bool isAdmin;
  final String? monoFontFamily;
  final VoidCallback onSelect;
  final VoidCallback onStart;
  final VoidCallback onRestart;
  final VoidCallback onStop;

  const _ManagedServerRow({
    required this.server,
    required this.selected,
    required this.busy,
    required this.isAdmin,
    required this.monoFontFamily,
    required this.onSelect,
    required this.onStart,
    required this.onRestart,
    required this.onStop,
  });

  Color _statusColor(AppVisualTokens tokens) => switch (server.status) {
    DevServerStatus.running => const Color(0xFF10B981),
    DevServerStatus.starting => const Color(0xFFD97706),
    DevServerStatus.unhealthy ||
    DevServerStatus.error => const Color(0xFFDC2626),
    DevServerStatus.stopped => tokens.textTertiary,
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final statusColor = _statusColor(tokens);
    final framework = server.framework?.trim();
    final meta =
        '${server.name}${framework != null && framework.isNotEmpty ? " · $framework" : ""} :${server.port}';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: FocusableInteractiveControl(
        key: Key('preview.server.row.${server.name}'),
        button: true,
        selected: selected,
        semanticLabel: '选择服务 ${server.name}',
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        onTap: onSelect,
        builder: (context, hovered, _) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? tokens.active
                : (hovered ? tokens.hover : Colors.transparent),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          ),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: statusColor,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      meta,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12,
                        fontFamily: monoFontFamily ?? 'monospace',
                        fontWeight: FontWeight.w500,
                        color: tokens.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      busy ? 'Updating...' : server.status.displayLabel,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
              ),
              if (isAdmin) ...[
                if (server.status.isActive) ...[
                  AppIconButton.compact(
                    key: Key('preview.server.restart.${server.name}'),
                    semanticLabel: '重启 ${server.name}',
                    tooltip: '重启',
                    onPress: busy ? null : onRestart,
                    child: Icon(
                      FLucideIcons.rotateCw,
                      size: 13,
                      color: tokens.textSecondary,
                    ),
                  ),
                  AppIconButton.compact(
                    key: Key('preview.server.stop.${server.name}'),
                    semanticLabel: '停止 ${server.name}',
                    tooltip: '停止',
                    onPress: busy ? null : onStop,
                    child: Icon(
                      FLucideIcons.square,
                      size: 13,
                      color: tokens.textSecondary,
                    ),
                  ),
                ] else
                  AppIconButton.compact(
                    key: Key('preview.server.start.${server.name}'),
                    semanticLabel: '启动 ${server.name}',
                    tooltip: '启动',
                    onPress: busy ? null : onStart,
                    child: Icon(
                      FLucideIcons.play,
                      size: 13,
                      color: tokens.textPrimary,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PreviewErrorBanner extends StatelessWidget {
  final String message;
  final VoidCallback onDismiss;

  const _PreviewErrorBanner({required this.message, required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return Container(
      key: const Key('preview.errorBanner'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      color: const Color(0xFFFEF2F2),
      child: Row(
        children: [
          const Icon(
            FLucideIcons.triangleAlert,
            size: 14,
            color: Color(0xFFDC2626),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: theme.typography.body.xs.copyWith(
                color: const Color(0xFF991B1B),
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          AppIconButton.compact(
            semanticLabel: '关闭错误提示',
            onPress: onDismiss,
            child: const Icon(
              FLucideIcons.x,
              size: 13,
              color: Color(0xFF991B1B),
            ),
          ),
        ],
      ),
    );
  }
}

class _DetectionConfirmationBanner extends StatelessWidget {
  final PreviewDetectResult detection;
  final bool isAdmin;
  final bool busy;
  final VoidCallback onApproveSave;
  final VoidCallback onApproveAndStart;
  final VoidCallback onDismiss;

  const _DetectionConfirmationBanner({
    required this.detection,
    required this.isAdmin,
    required this.busy,
    required this.onApproveSave,
    required this.onApproveAndStart,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      key: const Key('preview.detectionBanner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(FLucideIcons.sparkles, size: 14, color: tokens.textPrimary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  detection.candidates.isEmpty
                      ? '未检测到常见前端开发服务器，可手动创建 .superagent/launch.json'
                      : '检测到 ${detection.candidates.length} 个开发服务器配置，确认后将写入 .superagent/launch.json',
                  style: theme.typography.body.xs.copyWith(
                    fontWeight: FontWeight.w600,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
              AppIconButton.compact(
                semanticLabel: '取消检测结果',
                onPress: onDismiss,
                child: Icon(
                  FLucideIcons.x,
                  size: 13,
                  color: tokens.textSecondary,
                ),
              ),
            ],
          ),
          if (detection.candidates.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final c in detection.candidates)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text(
                  '• ${c.name} (${c.framework ?? "Dev"}) :${c.port} — ${c.command}',
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 11,
                    color: tokens.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                FButton(
                  key: const Key('preview.detection.confirmSave'),
                  size: FButtonSizeVariant.xs,
                  variant: FButtonVariant.outline,
                  onPress: (isAdmin && !busy) ? onApproveSave : null,
                  child: const Text('确认写入 launch.json'),
                ),
                const SizedBox(width: 8),
                FButton(
                  key: const Key('preview.detection.confirmAndStart'),
                  size: FButtonSizeVariant.xs,
                  onPress: (isAdmin && !busy) ? onApproveAndStart : null,
                  child: const Text('确认并启动'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _PreviewCanvasArea extends StatelessWidget {
  final PreviewState state;
  final bool isAdmin;
  final VoidCallback onDetect;
  final void Function(String name) onStartServer;

  const _PreviewCanvasArea({
    required this.state,
    required this.isAdmin,
    required this.onDetect,
    required this.onStartServer,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final selected = state.selectedServer;

    if (state.rootPath == null && state.projectName == null) {
      return Center(
        child: Text(
          '请先选择一个本地项目以启动预览',
          style: theme.typography.body.sm.copyWith(color: tokens.textSecondary),
        ),
      );
    }

    if (!state.hasLaunchJson &&
        state.servers.isEmpty &&
        state.currentUrl.isEmpty) {
      return Center(
        child: Container(
          key: const Key('preview.emptyState'),
          constraints: const BoxConstraints(maxWidth: 360),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: tokens.card,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            border: Border.all(color: tokens.hairline),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(FLucideIcons.globe, size: 28, color: tokens.textSecondary),
              const SizedBox(height: 10),
              Text(
                '尚未配置开发服务器',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '自动检测项目中的 Vite、Next.js、Flutter Web 或 Node 开发命令，经确认后写入 .superagent/launch.json。',
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 14),
              FButton(
                key: const Key('preview.emptyState.detectButton'),
                size: FButtonSizeVariant.xs,
                onPress: state.detecting ? null : onDetect,
                child: Text(state.detecting ? '正在检测...' : 'Detect Dev Servers'),
              ),
            ],
          ),
        ),
      );
    }

    if (selected != null &&
        !selected.status.isActive &&
        state.currentUrl == selected.url) {
      return Center(
        child: Container(
          key: const Key('preview.stoppedState'),
          constraints: const BoxConstraints(maxWidth: 360),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: tokens.card,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            border: Border.all(color: tokens.hairline),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(FLucideIcons.server, size: 26, color: tokens.textSecondary),
              const SizedBox(height: 10),
              Text(
                '${selected.name} 未运行 (:${selected.port})',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                selected.command,
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FButton(
                key: Key('preview.stoppedState.start.${selected.name}'),
                size: FButtonSizeVariant.xs,
                onPress: (isAdmin && state.mutatingServer == null)
                    ? () => onStartServer(selected.name)
                    : null,
                child: Text(
                  state.mutatingServer == selected.name ? '正在启动...' : '启动开发服务器',
                ),
              ),
            ],
          ),
        ),
      );
    }

    final webview = buildPreviewWebView(
      key: ValueKey('preview-webview-${state.currentUrl}-${state.reloadSeq}'),
      url: state.currentUrl,
      reloadSeq: state.reloadSeq,
      serverName: selected?.name,
      serverRunning: selected?.status == DevServerStatus.running,
    );

    final maxWidth = state.viewport.maxWidth;
    if (maxWidth == null) {
      return webview;
    }
    return Container(
      color: tokens.canvas,
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Container(
          decoration: BoxDecoration(
            border: Border.symmetric(
              vertical: BorderSide(color: tokens.hairline),
            ),
          ),
          child: webview,
        ),
      ),
    );
  }
}

class _ServerLogsDrawer extends StatelessWidget {
  final PreviewState state;
  final String? monoFontFamily;

  const _ServerLogsDrawer({required this.state, required this.monoFontFamily});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final cubit = context.read<PreviewCubit>();
    final selected = state.selectedServer;
    final headerTitle = selected != null
        ? 'Server Logs · ${selected.name} (:${selected.port})'
        : 'Server Logs';
    final isRunning = selected?.status == DevServerStatus.running;

    return Container(
      key: const Key('preview.logs.drawer'),
      decoration: BoxDecoration(
        color: tokens.canvas,
        border: Border(top: BorderSide(color: tokens.hairline)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FocusableInteractiveControl(
            key: const Key('preview.logs.toggle'),
            button: true,
            semanticLabel: state.logsExpanded ? '折叠服务器日志' : '展开服务器日志',
            onTap: cubit.toggleLogsExpanded,
            builder: (context, hovered, _) => Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              color: hovered ? tokens.hover : Colors.transparent,
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isRunning
                          ? const Color(0xFF10B981)
                          : tokens.textTertiary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      headerTitle,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: tokens.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Icon(
                    state.logsExpanded
                        ? FLucideIcons.chevronDown
                        : FLucideIcons.chevronUp,
                    size: 13,
                    color: tokens.textSecondary,
                  ),
                ],
              ),
            ),
          ),
          if (state.logsExpanded)
            Container(
              key: const Key('preview.logs.body'),
              height: 112,
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
              decoration: BoxDecoration(
                color: tokens.card,
                border: Border(top: BorderSide(color: tokens.hairline)),
              ),
              child: state.logs.isEmpty
                  ? Align(
                      alignment: Alignment.topLeft,
                      child: Text(
                        '暂无服务器输出日志',
                        style: theme.typography.body.xs.copyWith(
                          fontFamily: monoFontFamily ?? 'monospace',
                          fontSize: 11,
                          color: tokens.textTertiary,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: state.logs.length,
                      itemBuilder: (context, index) {
                        final entry = state.logs[index];
                        final isErr = entry.stream == 'stderr';
                        return Text(
                          entry.text,
                          style: theme.typography.body.xs.copyWith(
                            fontFamily: monoFontFamily ?? 'monospace',
                            fontSize: 11,
                            height: 1.4,
                            color: isErr
                                ? const Color(0xFFDC2626)
                                : tokens.textSecondary,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        );
                      },
                    ),
            ),
        ],
      ),
    );
  }
}
