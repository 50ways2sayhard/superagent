import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/preview_models.dart';
import '../../../core/theme/app_visual_tokens.dart';

Widget buildPreviewWebView({
  Key? key,
  required String url,
  required int reloadSeq,
  String? serverName,
  bool serverRunning = false,
}) {
  final isFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
  if (Platform.isMacOS && !isFlutterTest) {
    return _MacOsPreviewWebView(key: key, url: url, reloadSeq: reloadSeq);
  }
  return _DesktopFallbackPreviewSurface(
    key: key,
    url: url,
    serverName: serverName,
    serverRunning: serverRunning,
  );
}

class _MacOsPreviewWebView extends StatefulWidget {
  final String url;
  final int reloadSeq;

  const _MacOsPreviewWebView({
    super.key,
    required this.url,
    required this.reloadSeq,
  });

  @override
  State<_MacOsPreviewWebView> createState() => _MacOsPreviewWebViewState();
}

class _MacOsPreviewWebViewState extends State<_MacOsPreviewWebView> {
  MethodChannel? _channel;

  void _onPlatformViewCreated(int id) {
    _channel = MethodChannel('superagent/preview_webview_$id');
    if (isLoopbackPreviewUrl(widget.url)) {
      _channel?.invokeMethod<void>('loadUrl', {'url': widget.url});
    }
  }

  @override
  void didUpdateWidget(covariant _MacOsPreviewWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final channel = _channel;
    if (channel == null) return;
    if (oldWidget.url != widget.url && isLoopbackPreviewUrl(widget.url)) {
      channel.invokeMethod<void>('loadUrl', {'url': widget.url});
    } else if (oldWidget.reloadSeq != widget.reloadSeq) {
      channel.invokeMethod<void>('reload');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppKitView(
      viewType: 'superagent/preview_webview',
      creationParams: <String, dynamic>{
        'url': isLoopbackPreviewUrl(widget.url) ? widget.url : '',
      },
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onPlatformViewCreated,
    );
  }
}

class _DesktopFallbackPreviewSurface extends StatelessWidget {
  final String url;
  final String? serverName;
  final bool serverRunning;

  const _DesktopFallbackPreviewSurface({
    super.key,
    required this.url,
    this.serverName,
    this.serverRunning = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Center(
      child: Container(
        key: const Key('preview.canvas.surface'),
        constraints: const BoxConstraints(maxWidth: 440),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: tokens.card,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          border: Border.all(color: tokens.hairline),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              FLucideIcons.globe,
              size: 28,
              color: serverRunning ? tokens.textPrimary : tokens.textSecondary,
            ),
            const SizedBox(height: 10),
            Text(
              serverRunning ? '正在预览 ${serverName ?? "本地服务"}' : '本地预览画布',
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              url.isNotEmpty ? url : '请选择或启动 .superagent/launch.json 中的开发服务器',
              style: theme.typography.body.xs.copyWith(
                color: tokens.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
