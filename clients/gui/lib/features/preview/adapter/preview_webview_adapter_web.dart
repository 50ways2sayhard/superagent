import 'dart:ui_web' as ui_web;

import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import '../../../core/models/preview_models.dart';
import 'preview_webview_adapter.dart';
import 'preview_webview_adapter_stub.dart';

int _nextIframeId = 1;

class _WebIframeController implements PreviewWebViewController {
  final web.HTMLIFrameElement _iframe;

  _WebIframeController(this._iframe);

  @override
  Future<void> loadUrl(String url) async {
    if (isLoopbackPreviewUrl(url)) {
      final frameLabel = buildPreviewFrameAccessibleName(url);
      _iframe
        ..src = url
        ..title = frameLabel
        ..setAttribute('aria-label', frameLabel);
    }
  }

  @override
  Future<void> reload() async {
    final current = _iframe.src;
    if (isLoopbackPreviewUrl(current)) {
      _iframe.src = current;
    }
  }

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
  final shouldMountLive = mountMode != PreviewMountMode.fallback || isRunning;
  if (!isLoopbackPreviewUrl(url) || !shouldMountLive) {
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
  return _WebPreviewIframe(
    key: key,
    url: url!,
    reloadSeq: reloadSeq,
    onControllerCreated: onControllerCreated,
  );
}

class _WebPreviewIframe extends StatefulWidget {
  final String url;
  final int reloadSeq;
  final void Function(PreviewWebViewController controller)? onControllerCreated;

  const _WebPreviewIframe({
    super.key,
    required this.url,
    required this.reloadSeq,
    this.onControllerCreated,
  });

  @override
  State<_WebPreviewIframe> createState() => _WebPreviewIframeState();
}

class _WebPreviewIframeState extends State<_WebPreviewIframe> {
  late final String _viewType;
  late final web.HTMLIFrameElement _iframe;
  late final _WebIframeController _controller;

  @override
  void initState() {
    super.initState();
    _viewType = 'superagent-preview-iframe-${_nextIframeId++}';
    final frameLabel = buildPreviewFrameAccessibleName(widget.url);
    _iframe = web.HTMLIFrameElement()
      ..src = widget.url
      ..title = frameLabel
      ..setAttribute('aria-label', frameLabel)
      ..style.border = 'none'
      ..style.width = '100%'
      ..style.height = '100%'
      ..setAttribute(
        'sandbox',
        'allow-scripts allow-same-origin allow-forms allow-popups allow-modals',
      );
    ui_web.platformViewRegistry.registerViewFactory(
      _viewType,
      (int viewId) => _iframe,
    );
    _controller = _WebIframeController(_iframe);
    widget.onControllerCreated?.call(_controller);
  }

  @override
  void didUpdateWidget(covariant _WebPreviewIframe oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.url != oldWidget.url && isLoopbackPreviewUrl(widget.url)) {
      final frameLabel = buildPreviewFrameAccessibleName(widget.url);
      _iframe
        ..src = widget.url
        ..title = frameLabel
        ..setAttribute('aria-label', frameLabel);
    } else if (widget.reloadSeq != oldWidget.reloadSeq &&
        isLoopbackPreviewUrl(widget.url)) {
      _iframe.src = widget.url;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView(viewType: _viewType);
  }
}
