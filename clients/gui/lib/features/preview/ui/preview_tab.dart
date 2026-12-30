import 'dart:async';

import 'package:forui/forui.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/platform/system_fonts.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../adapter/preview_webview_adapter.dart';
import '../state/preview_url_guard.dart';

/// Embedded localhost Preview tab hosted inside the Right Dock.
///
/// Decoupled from `features/shell/` via narrow callbacks so it stays
/// independently testable and respects ADR-0002 module boundaries.
class PreviewTab extends StatefulWidget {
  final String tabId;
  final String? initialUrl;
  final int openSeq;
  final String? projectName;
  final String? rootPath;
  final List<ProjectView> projects;
  final bool canStartDevServer;
  final String? devServerUnavailableReason;
  final void Function({
    String? cwd,
    String? projectName,
    required String command,
  })?
  onStartDevServer;
  final void Function(String url)? onUrlChanged;
  final PreviewWebViewAdapter Function({
    Future<void> Function(String url)? onOpenExternalUrl,
  })?
  adapterFactory;
  final Future<void> Function(String url)? onOpenExternalUrl;
  final Future<bool> Function(Uri uri)? probeUrl;
  final Duration pollInterval;
  final int maxPollAttempts;

  const PreviewTab({
    super.key,
    required this.tabId,
    this.initialUrl,
    this.openSeq = 0,
    this.projectName,
    this.rootPath,
    this.projects = const [],
    this.canStartDevServer = true,
    this.devServerUnavailableReason,
    this.onStartDevServer,
    this.onUrlChanged,
    this.adapterFactory,
    this.onOpenExternalUrl,
    this.probeUrl,
    this.pollInterval = const Duration(seconds: 1),
    this.maxPollAttempts = 30,
  });

  @override
  State<PreviewTab> createState() => _PreviewTabState();
}

class _PreviewTabState extends State<PreviewTab> {
  late final PreviewWebViewAdapter _adapter;
  late final TextEditingController _urlController;
  final FocusNode _urlFocusNode = FocusNode();

  String? _activeUrl;
  String? _blockedUrl;
  String? _loadError;
  bool _loading = false;
  bool _canGoBack = false;
  bool _canGoForward = false;
  PreviewViewportPreset _viewport = PreviewViewportPreset.desktop;
  PreviewDevServerStatus _devServerStatus = PreviewDevServerStatus.idle;
  String? _devServerMessage;
  Timer? _pollTimer;
  int _pollEpoch = 0;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController();
    _adapter =
        (widget.adapterFactory ?? createPreviewWebViewAdapter)(
            onOpenExternalUrl: _openExternal,
          )
          ..onUrlChanged = _handleAdapterUrlChanged
          ..onLoadingChanged = _handleAdapterLoadingChanged
          ..onNavigationBlocked = _handleNavigationBlocked
          ..onLoadError = _handleLoadError;

    final startUrl = widget.initialUrl?.trim() ?? _resolvedProject?.previewUrl;
    if (startUrl != null && startUrl.isNotEmpty) {
      _urlController.text = startUrl;
      unawaited(_navigateTo(startUrl));
    }
  }

  @override
  void didUpdateWidget(covariant PreviewTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextUrl = widget.initialUrl?.trim();
    if (nextUrl != null &&
        nextUrl.isNotEmpty &&
        (widget.openSeq != oldWidget.openSeq ||
            nextUrl != oldWidget.initialUrl?.trim())) {
      _urlController.text = nextUrl;
      unawaited(_navigateTo(nextUrl));
    }
  }

  @override
  void dispose() {
    _cancelPolling();
    _adapter.dispose();
    _urlController.dispose();
    _urlFocusNode.dispose();
    super.dispose();
  }

  ProjectView? get _resolvedProject {
    final name = widget.projectName?.trim();
    if (name != null && name.isNotEmpty) {
      for (final p in widget.projects) {
        if (p.name == name || p.id == name) return p;
      }
    }
    final root = widget.rootPath?.trim();
    if (root != null && root.isNotEmpty) {
      for (final p in widget.projects) {
        if (p.path?.trim() == root) return p;
      }
    }
    for (final p in widget.projects) {
      if ((p.previewCommand?.isNotEmpty ?? false) ||
          (p.previewUrl?.isNotEmpty ?? false)) {
        return p;
      }
    }
    return widget.projects.isNotEmpty ? widget.projects.first : null;
  }

  void _handleAdapterUrlChanged(String url) {
    if (!mounted) return;
    setState(() {
      _activeUrl = url;
      _blockedUrl = null;
      _loadError = null;
      if (!_urlFocusNode.hasFocus) {
        _urlController.text = url;
      }
    });
    widget.onUrlChanged?.call(url);
    unawaited(_refreshNavCapabilities());
  }

  void _handleAdapterLoadingChanged(bool loading) {
    if (!mounted) return;
    setState(() => _loading = loading);
  }

  void _handleNavigationBlocked(String blockedUrl) {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _blockedUrl = blockedUrl;
    });
  }

  void _handleLoadError(String message) {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadError = message;
    });
  }

  Future<void> _refreshNavCapabilities() async {
    final back = await _adapter.canGoBack();
    final forward = await _adapter.canGoForward();
    if (!mounted) return;
    if (back != _canGoBack || forward != _canGoForward) {
      setState(() {
        _canGoBack = back;
        _canGoForward = forward;
      });
    }
  }

  Future<void> _navigateTo(String raw) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    final parsed = parsePreviewUri(trimmed);
    if (parsed == null) {
      if (!mounted) return;
      setState(() {
        _blockedUrl = null;
        _loadError = '请输入有效的本地 HTTP(S) 地址，例如 http://localhost:3000';
      });
      return;
    }
    if (!isAllowedLoopbackUri(parsed)) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = null;
        _blockedUrl = parsed.toString();
      });
      return;
    }
    final normalized = parsed.toString();
    if (mounted) {
      setState(() {
        _blockedUrl = null;
        _loadError = null;
        _activeUrl = normalized;
        _urlController.text = normalized;
      });
    }
    widget.onUrlChanged?.call(normalized);
    await _adapter.loadUrl(normalized);
    await _refreshNavCapabilities();
  }

  Future<void> _openExternal(String rawUrl) async {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return;
    if (widget.onOpenExternalUrl != null) {
      await widget.onOpenExternalUrl!(trimmed);
      return;
    }
    final uri = parsePreviewUri(trimmed);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Ignore platform launcher failures.
    }
  }

  void _cancelPolling() {
    _pollEpoch++;
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<bool> _defaultProbe(Uri uri) async {
    final client = http.Client();
    try {
      final resp = await client.get(uri).timeout(const Duration(seconds: 2));
      return resp.statusCode < 500;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  Future<void> _startDevServer(ProjectView project) async {
    final cmd = project.previewCommand?.trim() ?? '';
    if (cmd.isEmpty) return;
    final targetUrl =
        project.previewUrl?.trim() ?? _activeUrl ?? 'http://localhost:3000';
    final targetUri = parsePreviewUri(targetUrl);

    widget.onStartDevServer?.call(
      cwd: project.path ?? widget.rootPath,
      projectName: project.name,
      command: cmd,
    );

    _cancelPolling();
    final epoch = _pollEpoch;
    if (!mounted) return;
    setState(() {
      _devServerStatus = PreviewDevServerStatus.starting;
      _devServerMessage = '已在终端启动，正在探测 $targetUrl …';
    });

    if (targetUri == null || !isAllowedLoopbackUri(targetUri)) {
      if (!mounted) return;
      setState(() {
        _devServerStatus = PreviewDevServerStatus.running;
        _devServerMessage = '已在终端启动命令';
      });
      return;
    }

    final probe = widget.probeUrl ?? _defaultProbe;
    var attempts = 0;

    Future<void> tick() async {
      if (!mounted || epoch != _pollEpoch) return;
      attempts++;
      final ready = await probe(targetUri);
      if (!mounted || epoch != _pollEpoch) return;
      if (ready) {
        _cancelPolling();
        setState(() {
          _devServerStatus = PreviewDevServerStatus.running;
          _devServerMessage = '服务已就绪';
        });
        if (_activeUrl == targetUri.toString()) {
          await _adapter.reload();
        } else {
          await _navigateTo(targetUri.toString());
        }
        return;
      }
      if (attempts >= widget.maxPollAttempts) {
        _cancelPolling();
        setState(() {
          _devServerStatus = PreviewDevServerStatus.error;
          _devServerMessage = '等待超时，请检查终端日志后手动刷新';
        });
        return;
      }
      _pollTimer = Timer(widget.pollInterval, () => unawaited(tick()));
    }

    unawaited(tick());
  }

  Color _statusDotColor(BuildContext context) {
    final tokens = context.visualTokens;
    return switch (_devServerStatus) {
      PreviewDevServerStatus.running => const Color(0xFF006C49),
      PreviewDevServerStatus.starting => const Color(0xFFD97706),
      PreviewDevServerStatus.error => context.theme.colors.destructive,
      PreviewDevServerStatus.idle => tokens.textTertiary,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final project = _resolvedProject;
    final effectiveExternalUrl =
        _blockedUrl ?? _activeUrl ?? _urlController.text.trim();

    return Column(
      key: Key('shell.preview.tab.${widget.tabId}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Slim browser toolbar matching the approved Stitch design.
        Container(
          key: const Key('shell.preview.toolbar'),
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: tokens.canvas,
            border: Border(bottom: BorderSide(color: tokens.hairline)),
          ),
          child: Row(
            children: [
              // Left navigation controls: Back, Forward, Reload
              AppIconButton(
                key: const Key('shell.preview.backButton'),
                semanticLabel: '后退',
                variant: FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                onPress: _canGoBack
                    ? () => unawaited(() async {
                        await _adapter.goBack();
                        await _refreshNavCapabilities();
                      }())
                    : null,
                child: const Icon(FLucideIcons.arrowLeft, size: 14),
              ),
              AppIconButton(
                key: const Key('shell.preview.forwardButton'),
                semanticLabel: '前进',
                variant: FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                onPress: _canGoForward
                    ? () => unawaited(() async {
                        await _adapter.goForward();
                        await _refreshNavCapabilities();
                      }())
                    : null,
                child: const Icon(FLucideIcons.arrowRight, size: 14),
              ),
              AppIconButton(
                key: const Key('shell.preview.reloadButton'),
                semanticLabel: '刷新页面',
                variant: FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                onPress: _activeUrl != null
                    ? () => unawaited(_adapter.reload())
                    : null,
                child: Icon(
                  FLucideIcons.refreshCw,
                  size: 14,
                  color: _loading ? theme.colors.primary : null,
                ),
              ),
              const SizedBox(width: 6),
              // Center editable localhost URL pill
              Expanded(
                child: Container(
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: tokens.card,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _blockedUrl != null
                            ? FLucideIcons.shieldAlert
                            : FLucideIcons.lock,
                        size: 12,
                        color: _blockedUrl != null
                            ? theme.colors.destructive
                            : tokens.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          key: const Key('shell.preview.urlField'),
                          controller: _urlController,
                          focusNode: _urlFocusNode,
                          textInputAction: TextInputAction.go,
                          style: buildMonoTextStyle(
                            fontSize: 12,
                            color: tokens.textPrimary,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            contentPadding: EdgeInsets.zero,
                            hintText: 'http://localhost:3000',
                            hintStyle: buildMonoTextStyle(
                              fontSize: 12,
                              color: tokens.textTertiary,
                            ),
                          ),
                          onSubmitted: (value) => unawaited(_navigateTo(value)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // Segmented viewport presets: Desktop / Tablet / Mobile
              Container(
                key: const Key('shell.preview.viewportToggle'),
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: tokens.hover,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _ViewportButton(
                      key: const Key('shell.preview.viewport.desktop'),
                      icon: FLucideIcons.monitor,
                      label: '桌面视图',
                      active: _viewport == PreviewViewportPreset.desktop,
                      onTap: () => setState(
                        () => _viewport = PreviewViewportPreset.desktop,
                      ),
                    ),
                    _ViewportButton(
                      key: const Key('shell.preview.viewport.tablet'),
                      icon: FLucideIcons.tablet,
                      label: '平板视图 (768px)',
                      active: _viewport == PreviewViewportPreset.tablet,
                      onTap: () => setState(
                        () => _viewport = PreviewViewportPreset.tablet,
                      ),
                    ),
                    _ViewportButton(
                      key: const Key('shell.preview.viewport.mobile'),
                      icon: FLucideIcons.smartphone,
                      label: '手机视图 (390px)',
                      active: _viewport == PreviewViewportPreset.mobile,
                      onTap: () => setState(
                        () => _viewport = PreviewViewportPreset.mobile,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              // Dev Server status button & popover
              FPopover(
                popoverAnchor: Alignment.topRight,
                childAnchor: Alignment.bottomRight,
                spacing: const FPortalSpacing(6),
                popoverBuilder: (popoverCtx, controller) =>
                    _buildDevServerPopover(popoverCtx, controller, project),
                builder: (context, controller, _) =>
                    FocusableInteractiveControl(
                      key: const Key('shell.preview.devServerButton'),
                      button: true,
                      semanticLabel: 'Dev Server 控制面板',
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusSm,
                      ),
                      onTap: controller.toggle,
                      builder: (context, hovered, _) => Container(
                        height: 28,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        decoration: BoxDecoration(
                          color: hovered ? tokens.hover : tokens.card,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusSm,
                          ),
                          border: Border.all(color: tokens.borderSubtle),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: _statusDotColor(context),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Dev Server',
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: tokens.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
              ),
              const SizedBox(width: 4),
              // Open in External Browser
              AppIconButton(
                key: const Key('shell.preview.openExternalButton'),
                semanticLabel: '在外部浏览器打开',
                variant: FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                onPress: effectiveExternalUrl.isNotEmpty
                    ? () => unawaited(_openExternal(effectiveExternalUrl))
                    : null,
                child: const Icon(FLucideIcons.externalLink, size: 14),
              ),
            ],
          ),
        ),
        // Body: guardrail notice, empty state, or viewport-framed webview
        Expanded(child: _buildBody(context, project)),
      ],
    );
  }

  Widget _buildDevServerPopover(
    BuildContext context,
    FPopoverController controller,
    ProjectView? project,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final command = project?.previewCommand?.trim() ?? '';
    final url = project?.previewUrl?.trim() ?? '';
    final hasCommand = command.isNotEmpty;
    final canLaunch =
        widget.canStartDevServer &&
        widget.onStartDevServer != null &&
        project != null &&
        hasCommand;

    return Container(
      key: const Key('shell.preview.devServerPopover'),
      width: 300,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: _statusDotColor(context),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  project != null
                      ? 'Dev Server · ${project.name}'
                      : 'Dev Server',
                  style: theme.typography.body.sm.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                _devServerStatus.label,
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (hasCommand) ...[
            Text(
              '启动命令',
              style: theme.typography.body.xs.copyWith(
                color: tokens.textSecondary,
              ),
            ),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: tokens.canvas,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Text(
                command,
                style: buildMonoTextStyle(
                  fontSize: 12,
                  color: tokens.textPrimary,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (url.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '预览地址：$url',
                style: buildMonoTextStyle(
                  fontSize: 11,
                  color: tokens.textSecondary,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ] else ...[
            Text(
              '当前项目尚未配置 previewCommand / previewUrl，可在「设置 → 项目」中编辑并保存。',
              style: theme.typography.body.xs.copyWith(
                color: tokens.textSecondary,
              ),
            ),
          ],
          if (_devServerMessage != null) ...[
            const SizedBox(height: 8),
            Text(
              _devServerMessage!,
              style: theme.typography.body.xs.copyWith(
                color: _devServerStatus == PreviewDevServerStatus.error
                    ? theme.colors.destructive
                    : tokens.textSecondary,
              ),
            ),
          ],
          if (!widget.canStartDevServer &&
              widget.devServerUnavailableReason != null) ...[
            const SizedBox(height: 8),
            Text(
              widget.devServerUnavailableReason!,
              style: theme.typography.body.xs.copyWith(
                color: tokens.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              FButton(
                key: const Key('shell.preview.devServerStartButton'),
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                prefix: Icon(
                  _devServerStatus == PreviewDevServerStatus.running
                      ? FLucideIcons.rotateCw
                      : FLucideIcons.play,
                  size: 13,
                ),
                onPress: canLaunch
                    ? () {
                        controller.hide();
                        unawaited(_startDevServer(project));
                      }
                    : null,
                child: Text(
                  _devServerStatus == PreviewDevServerStatus.running
                      ? '重启服务'
                      : '启动服务',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, ProjectView? project) {
    final theme = context.theme;
    final tokens = context.visualTokens;

    if (_blockedUrl != null) {
      return Center(
        key: const Key('shell.preview.guardrailNotice'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: tokens.card,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        FLucideIcons.shieldAlert,
                        size: 18,
                        color: theme.colors.destructive,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '仅允许在内置预览中加载本地回环地址',
                          style: theme.typography.body.sm.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '为防止任意外网浏览或 SSRF，内置预览仅支持 localhost、127.0.0.1 与 [::1]。',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.canvas,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusSm,
                      ),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Text(
                      _blockedUrl!,
                      style: buildMonoTextStyle(
                        fontSize: 12,
                        color: tokens.textPrimary,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      FButton(
                        key: const Key('shell.preview.guardrailDismiss'),
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => setState(() => _blockedUrl = null),
                        child: const Text('返回'),
                      ),
                      const SizedBox(width: 8),
                      FButton(
                        key: const Key('shell.preview.guardrailOpenExternal'),
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        prefix: const Icon(FLucideIcons.externalLink, size: 13),
                        onPress: () => unawaited(_openExternal(_blockedUrl!)),
                        child: const Text('在外部浏览器打开'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (_activeUrl == null) {
      final hasProjectServer =
          project != null && (project.previewCommand?.isNotEmpty ?? false);
      return Center(
        key: const Key('shell.preview.emptyState'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(FLucideIcons.globe, size: 28, color: tokens.textTertiary),
                const SizedBox(height: 10),
                Text(
                  '输入本地开发地址开始预览',
                  style: theme.typography.body.sm.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _loadError ?? '支持 http://localhost:<port>、http://127.0.0.1:<port> 或 http://[::1]:<port>',
                  style: theme.typography.body.xs.copyWith(
                    color: _loadError != null
                        ? theme.colors.destructive
                        : tokens.textSecondary,
                  ),
                  textAlign: TextAlign.center,
                ),
                if (hasProjectServer &&
                    widget.canStartDevServer &&
                    widget.onStartDevServer != null) ...[
                  const SizedBox(height: 14),
                  FButton(
                    key: const Key('shell.preview.emptyStartServerButton'),
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    prefix: const Icon(FLucideIcons.play, size: 13),
                    onPress: () => unawaited(_startDevServer(project)),
                    child: Text('启动 ${project.name} Dev Server'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    final webView = _adapter.buildView(
      key: ValueKey('preview-view-${widget.tabId}'),
      context: context,
    );

    final maxWidth = _viewport.maxWidth;
    if (maxWidth == null) {
      return Container(color: tokens.canvas, child: webView);
    }

    return Container(
      key: Key('shell.preview.viewportFrame.${_viewport.name}'),
      color: tokens.canvas,
      alignment: Alignment.topCenter,
      padding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Container(
          decoration: BoxDecoration(
            color: tokens.card,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            border: Border.all(color: tokens.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: webView,
        ),
      ),
    );
  }
}

class _ViewportButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ViewportButton({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      button: true,
      selected: active,
      semanticLabel: label,
      borderRadius: BorderRadius.circular(4),
      onTap: onTap,
      builder: (context, hovered, _) => Container(
        width: 24,
        height: 22,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active
              ? tokens.card
              : hovered
              ? tokens.active
              : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Icon(
          icon,
          size: 13,
          color: active ? tokens.textPrimary : tokens.textSecondary,
        ),
      ),
    );
  }
}
