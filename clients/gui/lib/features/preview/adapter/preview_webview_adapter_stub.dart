import 'dart:convert';
import 'dart:typed_data';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/preview_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import 'preview_webview_adapter.dart';

class StubPreviewWebViewController implements PreviewWebViewController {
  String? currentUrl;

  @override
  Future<void> loadUrl(String url) async {
    if (isLoopbackPreviewUrl(url)) {
      currentUrl = url;
    }
  }

  @override
  Future<void> reload() async {}

  @override
  Future<void> goBack() async {}

  @override
  Future<void> goForward() async {}

  @override
  void dispose() {}
}

Widget buildPreviewWebView({
  Key? key,
  required String? url,
  required int reloadSeq,
  String? screenshotDataUrl,
  PreviewMountMode mountMode = PreviewMountMode.fallback,
  bool isRunning = false,
  void Function(PreviewWebViewController controller)? onControllerCreated,
  void Function(String url)? onUrlChanged,
}) {
  return PreviewFallbackCanvas(
    key: key,
    url: url,
    reloadSeq: reloadSeq,
    screenshotDataUrl: screenshotDataUrl,
    mountMode: mountMode,
    isRunning: isRunning,
    onControllerCreated: onControllerCreated,
  );
}

class PreviewFallbackCanvas extends StatefulWidget {
  final String? url;
  final int reloadSeq;
  final String? screenshotDataUrl;
  final PreviewMountMode mountMode;
  final bool isRunning;
  final void Function(PreviewWebViewController controller)? onControllerCreated;

  const PreviewFallbackCanvas({
    super.key,
    required this.url,
    required this.reloadSeq,
    this.screenshotDataUrl,
    this.mountMode = PreviewMountMode.fallback,
    this.isRunning = false,
    this.onControllerCreated,
  });

  @override
  State<PreviewFallbackCanvas> createState() => _PreviewFallbackCanvasState();
}

class _PreviewFallbackCanvasState extends State<PreviewFallbackCanvas> {
  late final StubPreviewWebViewController _controller;

  @override
  void initState() {
    super.initState();
    _controller = StubPreviewWebViewController()..currentUrl = widget.url;
    widget.onControllerCreated?.call(_controller);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Uint8List? _decodeScreenshotBytes(String? dataUrl) {
    if (dataUrl == null || !dataUrl.startsWith('data:image/')) return null;
    final comma = dataUrl.indexOf(',');
    if (comma < 0) return null;
    try {
      return base64Decode(dataUrl.substring(comma + 1));
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final validUrl = isLoopbackPreviewUrl(widget.url) ? widget.url! : null;
    final shotBytes = _decodeScreenshotBytes(widget.screenshotDataUrl);

    if (shotBytes != null) {
      return Container(
        key: const Key('preview.canvas.screenshot'),
        color: tokens.canvas,
        alignment: Alignment.topCenter,
        child: SingleChildScrollView(
          child: Image.memory(
            shotBytes,
            fit: BoxFit.contain,
            semanticLabel: buildPreviewScreenshotSemanticLabel(validUrl),
          ),
        ),
      );
    }

    final isLiveMount =
        widget.mountMode != PreviewMountMode.fallback || widget.isRunning;

    return Container(
      key: const Key('preview.canvas.fallback'),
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
                color: isLiveMount
                    ? tokens.statusSuccessSurface
                    : tokens.softCard,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                border: Border.all(
                  color: isLiveMount
                      ? tokens.statusSuccessBorder
                      : tokens.borderSubtle,
                ),
              ),
              child: Icon(
                LucideIcons.globe,
                size: 20,
                color: isLiveMount
                    ? tokens.statusSuccess
                    : tokens.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              validUrl ?? '未连接本地预览地址',
              textAlign: TextAlign.center,
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              widget.mountMode == PreviewMountMode.manualLoopback
                  ? '已挂载手动回环预览地址。可在原生 macOS / Web 客户端直接交互，或点击工具栏截图按钮验证页面。'
                  : isLiveMount
                  ? '开发服务运行中。可点击工具栏「验证」触发无头浏览器实时截图，或在原生 macOS / Web 客户端中直接交互预览。'
                  : '在「$previewDevServersLabel」中启动本地服务，输入手动回环地址，或先点击「检测开发服务」生成 .superagent/launch.json。',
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
}
