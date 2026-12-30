import 'dart:ui_web' as ui_web;

import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import '../../../core/models/preview_models.dart';

Widget buildPreviewWebView({
  Key? key,
  required String url,
  required int reloadSeq,
  String? serverName,
  bool serverRunning = false,
}) {
  return _WebPreviewIframe(key: key, url: url, reloadSeq: reloadSeq);
}

class _WebPreviewIframe extends StatefulWidget {
  final String url;
  final int reloadSeq;

  const _WebPreviewIframe({
    super.key,
    required this.url,
    required this.reloadSeq,
  });

  @override
  State<_WebPreviewIframe> createState() => _WebPreviewIframeState();
}

class _WebPreviewIframeState extends State<_WebPreviewIframe> {
  static int _nextViewId = 0;
  late final String _viewType;
  web.HTMLIFrameElement? _iframe;

  @override
  void initState() {
    super.initState();
    _viewType = 'superagent-preview-iframe-${_nextViewId++}';
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (int _) {
      final iframe = web.HTMLIFrameElement()
        ..style.width = '100%'
        ..style.height = '100%'
        ..style.border = 'none'
        ..setAttribute(
          'sandbox',
          'allow-scripts allow-same-origin allow-forms allow-popups allow-modals',
        );
      if (isLoopbackPreviewUrl(widget.url)) {
        iframe.src = widget.url;
      }
      _iframe = iframe;
      return iframe;
    });
  }

  @override
  void didUpdateWidget(covariant _WebPreviewIframe oldWidget) {
    super.didUpdateWidget(oldWidget);
    final iframe = _iframe;
    if (iframe == null) return;
    if (oldWidget.url != widget.url ||
        oldWidget.reloadSeq != widget.reloadSeq) {
      if (isLoopbackPreviewUrl(widget.url)) {
        iframe.src = widget.url;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView(viewType: _viewType);
  }
}
