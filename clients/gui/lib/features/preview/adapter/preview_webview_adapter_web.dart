import 'dart:async';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import '../state/preview_url_guard.dart';
import 'preview_webview_adapter.dart';

bool get kPreviewWebViewSupported => true;

PreviewWebViewAdapter createPreviewWebViewAdapter({
  Future<void> Function(String url)? onOpenExternalUrl,
}) => WebPreviewWebViewAdapter(onOpenExternalUrl: onOpenExternalUrl);

/// Web client fallback: renders allowed loopback URLs inside a sandboxed
/// `HTMLIFrameElement` and provides a clear one-click Open in External Browser
/// bar for dev servers that block framing (`X-Frame-Options` / CSP).
class WebPreviewWebViewAdapter implements PreviewWebViewAdapter {
  static int _nextViewId = 0;

  final Future<void> Function(String url)? onOpenExternalUrl;
  final String _viewType;
  late final web.HTMLIFrameElement _iframe;
  final List<String> _history = <String>[];
  int _historyIndex = -1;
  String? _currentUrl;

  WebPreviewWebViewAdapter({this.onOpenExternalUrl})
    : _viewType = 'superagent-preview-iframe-${++_nextViewId}' {
    _iframe = web.HTMLIFrameElement()
      ..style.border = 'none'
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.backgroundColor = '#ffffff';
    _iframe.addEventListener(
      'load',
      ((web.Event _) {
        onLoadingChanged?.call(false);
      }).toJS,
    );
    ui_web.platformViewRegistry.registerViewFactory(
      _viewType,
      (int _) => _iframe,
    );
  }

  @override
  bool get isEmbeddedSupported => true;

  @override
  String? get currentUrl => _currentUrl;

  @override
  void Function(String url)? onUrlChanged;

  @override
  void Function(String title)? onTitleChanged;

  @override
  void Function(bool loading)? onLoadingChanged;

  @override
  void Function(String blockedUrl)? onNavigationBlocked;

  @override
  void Function(String message)? onLoadError;

  @override
  Future<void> loadUrl(String url) async {
    final uri = parsePreviewUri(url);
    if (uri == null || !isAllowedLoopbackUri(uri)) {
      onNavigationBlocked?.call(url);
      return;
    }
    final normalized = uri.toString();
    _currentUrl = normalized;
    if (_historyIndex >= 0 && _historyIndex < _history.length - 1) {
      _history.removeRange(_historyIndex + 1, _history.length);
    }
    if (_history.isEmpty || _history.last != normalized) {
      _history.add(normalized);
      _historyIndex = _history.length - 1;
    }
    onLoadingChanged?.call(true);
    _iframe.src = normalized;
    onUrlChanged?.call(normalized);
  }

  @override
  Future<void> goBack() async {
    if (_historyIndex > 0) {
      _historyIndex--;
      final target = _history[_historyIndex];
      _currentUrl = target;
      onLoadingChanged?.call(true);
      _iframe.src = target;
      onUrlChanged?.call(target);
    }
  }

  @override
  Future<void> goForward() async {
    if (_historyIndex >= 0 && _historyIndex < _history.length - 1) {
      _historyIndex++;
      final target = _history[_historyIndex];
      _currentUrl = target;
      onLoadingChanged?.call(true);
      _iframe.src = target;
      onUrlChanged?.call(target);
    }
  }

  @override
  Future<void> reload() async {
    final url = _currentUrl;
    if (url == null || url.isEmpty) return;
    onLoadingChanged?.call(true);
    _iframe.src = url;
  }

  @override
  Future<bool> canGoBack() async => _historyIndex > 0;

  @override
  Future<bool> canGoForward() async =>
      _historyIndex >= 0 && _historyIndex < _history.length - 1;

  @override
  void dispose() {
    _iframe.src = 'about:blank';
  }

  @override
  Widget buildView({Key? key, required BuildContext context}) {
    final theme = context.theme;
    final url = _currentUrl;
    return Column(
      key: key ?? const Key('shell.preview.webIframe'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (url != null && url.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: theme.colors.secondary.withValues(alpha: 0.35),
              border: Border(bottom: BorderSide(color: theme.colors.border)),
            ),
            child: Row(
              children: [
                Icon(
                  FLucideIcons.info,
                  size: 13,
                  color: theme.colors.mutedForeground,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '若目标服务禁止 iframe 嵌入（X-Frame-Options / CSP），请使用外部浏览器打开。',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (onOpenExternalUrl != null) ...[
                  const SizedBox(width: 8),
                  FButton(
                    key: const Key('shell.preview.webOpenExternal'),
                    variant: FButtonVariant.outline,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    prefix: const Icon(FLucideIcons.externalLink, size: 12),
                    onPress: () => unawaited(onOpenExternalUrl!(url)),
                    child: const Text('外部打开'),
                  ),
                ],
              ],
            ),
          ),
        Expanded(child: HtmlElementView(viewType: _viewType)),
      ],
    );
  }
}
