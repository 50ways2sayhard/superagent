import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/preview_models.dart';
import 'preview_webview_adapter.dart';
import 'preview_webview_adapter_stub.dart';

class _MacOsWebViewController implements PreviewWebViewController {
  final MethodChannel _channel;

  _MacOsWebViewController(this._channel);

  @override
  Future<void> loadUrl(String url) async {
    if (!isLoopbackPreviewUrl(url)) return;
    await _channel.invokeMethod('loadUrl', {'url': url});
  }

  @override
  Future<void> reload() async {
    await _channel.invokeMethod('reload');
  }

  @override
  Future<void> goBack() async {
    await _channel.invokeMethod('goBack');
  }

  @override
  Future<void> goForward() async {
    await _channel.invokeMethod('goForward');
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
  }
}

bool _isFlutterTestBinding() {
  final name = WidgetsBinding.instance.runtimeType.toString();
  return name.contains('Test');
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
  final shouldMountLive = mountMode != PreviewMountMode.fallback || isRunning;
  if (!Platform.isMacOS ||
      _isFlutterTestBinding() ||
      !isLoopbackPreviewUrl(url) ||
      !shouldMountLive) {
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
  return _MacOsPreviewWebView(
    key: key,
    url: url!,
    reloadSeq: reloadSeq,
    onControllerCreated: onControllerCreated,
    onUrlChanged: onUrlChanged,
  );
}

class _MacOsPreviewWebView extends StatefulWidget {
  final String url;
  final int reloadSeq;
  final void Function(PreviewWebViewController controller)? onControllerCreated;
  final void Function(String url)? onUrlChanged;

  const _MacOsPreviewWebView({
    super.key,
    required this.url,
    required this.reloadSeq,
    this.onControllerCreated,
    this.onUrlChanged,
  });

  @override
  State<_MacOsPreviewWebView> createState() => _MacOsPreviewWebViewState();
}

class _MacOsPreviewWebViewState extends State<_MacOsPreviewWebView> {
  _MacOsWebViewController? _controller;

  @override
  void didUpdateWidget(covariant _MacOsPreviewWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.url != oldWidget.url && isLoopbackPreviewUrl(widget.url)) {
      _controller?.loadUrl(widget.url);
    } else if (widget.reloadSeq != oldWidget.reloadSeq) {
      _controller?.reload();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppKitView(
      viewType: 'superagent/preview_webview',
      creationParams: {'url': widget.url},
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: (int viewId) {
        final channel = MethodChannel('superagent/preview_webview_$viewId');
        channel.setMethodCallHandler((call) async {
          if (call.method == 'onNavigationChanged') {
            final args = call.arguments as Map?;
            final nextUrl = args?['url'] as String?;
            if (nextUrl != null && isLoopbackPreviewUrl(nextUrl)) {
              widget.onUrlChanged?.call(nextUrl);
            }
          }
        });
        final controller = _MacOsWebViewController(channel);
        _controller = controller;
        widget.onControllerCreated?.call(controller);
      },
    );
  }
}
