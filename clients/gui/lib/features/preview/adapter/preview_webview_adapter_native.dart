import 'dart:async';

import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../state/preview_url_guard.dart';
import 'preview_webview_adapter.dart';

bool get kPreviewWebViewSupported => WebViewPlatform.instance != null;

PreviewWebViewAdapter createPreviewWebViewAdapter({
  Future<void> Function(String url)? onOpenExternalUrl,
}) => NativePreviewWebViewAdapter(onOpenExternalUrl: onOpenExternalUrl);

/// Desktop/mobile webview adapter backed by `webview_flutter` (WKWebView on
/// macOS/iOS, WebView on Android). When `WebViewPlatform.instance` is null
/// (e.g., Linux desktop or headless widget tests), degrades gracefully with
/// zero unhandled platform exceptions.
class NativePreviewWebViewAdapter implements PreviewWebViewAdapter {
  final Future<void> Function(String url)? onOpenExternalUrl;
  WebViewController? _controller;
  final List<String> _fallbackHistory = <String>[];
  int _fallbackIndex = -1;
  String? _currentUrl;

  NativePreviewWebViewAdapter({this.onOpenExternalUrl}) {
    if (WebViewPlatform.instance != null) {
      try {
        final ctrl = WebViewController()
          ..setJavaScriptMode(JavaScriptMode.unrestricted)
          ..setNavigationDelegate(
            NavigationDelegate(
              onNavigationRequest: (request) {
                final uri = Uri.tryParse(request.url);
                if (uri == null || !isAllowedLoopbackUri(uri)) {
                  onNavigationBlocked?.call(request.url);
                  return NavigationDecision.prevent;
                }
                return NavigationDecision.navigate;
              },
              onPageStarted: (url) {
                _currentUrl = url;
                onLoadingChanged?.call(true);
                onUrlChanged?.call(url);
              },
              onPageFinished: (url) {
                _currentUrl = url;
                onLoadingChanged?.call(false);
                onUrlChanged?.call(url);
                unawaited(_syncTitle());
              },
              onUrlChange: (change) {
                final next = change.url;
                if (next != null && next.isNotEmpty) {
                  _currentUrl = next;
                  onUrlChanged?.call(next);
                }
              },
              onWebResourceError: (error) {
                if (error.isForMainFrame ?? true) {
                  onLoadingChanged?.call(false);
                  onLoadError?.call(error.description);
                }
              },
            ),
          );
        _controller = ctrl;
      } catch (_) {
        _controller = null;
      }
    }
  }

  Future<void> _syncTitle() async {
    final ctrl = _controller;
    if (ctrl == null) return;
    try {
      final title = await ctrl.getTitle();
      if (title != null && title.trim().isNotEmpty) {
        onTitleChanged?.call(title.trim());
      }
    } catch (_) {
      // Ignore platform title read failures.
    }
  }

  @override
  bool get isEmbeddedSupported => _controller != null;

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
    final ctrl = _controller;
    if (ctrl != null) {
      await ctrl.loadRequest(uri);
      return;
    }
    if (_fallbackIndex >= 0 && _fallbackIndex < _fallbackHistory.length - 1) {
      _fallbackHistory.removeRange(_fallbackIndex + 1, _fallbackHistory.length);
    }
    if (_fallbackHistory.isEmpty || _fallbackHistory.last != normalized) {
      _fallbackHistory.add(normalized);
      _fallbackIndex = _fallbackHistory.length - 1;
    }
    onUrlChanged?.call(normalized);
    onLoadingChanged?.call(false);
  }

  @override
  Future<void> goBack() async {
    final ctrl = _controller;
    if (ctrl != null) {
      if (await ctrl.canGoBack()) {
        await ctrl.goBack();
      }
      return;
    }
    if (_fallbackIndex > 0) {
      _fallbackIndex--;
      _currentUrl = _fallbackHistory[_fallbackIndex];
      onUrlChanged?.call(_currentUrl!);
    }
  }

  @override
  Future<void> goForward() async {
    final ctrl = _controller;
    if (ctrl != null) {
      if (await ctrl.canGoForward()) {
        await ctrl.goForward();
      }
      return;
    }
    if (_fallbackIndex >= 0 && _fallbackIndex < _fallbackHistory.length - 1) {
      _fallbackIndex++;
      _currentUrl = _fallbackHistory[_fallbackIndex];
      onUrlChanged?.call(_currentUrl!);
    }
  }

  @override
  Future<void> reload() async {
    final ctrl = _controller;
    if (ctrl != null) {
      await ctrl.reload();
      return;
    }
    if (_currentUrl != null) {
      onUrlChanged?.call(_currentUrl!);
    }
  }

  @override
  Future<bool> canGoBack() async {
    final ctrl = _controller;
    if (ctrl != null) {
      return ctrl.canGoBack();
    }
    return _fallbackIndex > 0;
  }

  @override
  Future<bool> canGoForward() async {
    final ctrl = _controller;
    if (ctrl != null) {
      return ctrl.canGoForward();
    }
    return _fallbackIndex >= 0 && _fallbackIndex < _fallbackHistory.length - 1;
  }

  @override
  void dispose() {
    _controller = null;
  }

  @override
  Widget buildView({Key? key, required BuildContext context}) {
    final ctrl = _controller;
    if (ctrl != null) {
      return WebViewWidget(key: key, controller: ctrl);
    }
    final theme = context.theme;
    final url = _currentUrl;
    return Center(
      key: key ?? const Key('shell.preview.nativeFallback'),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                FLucideIcons.globe,
                size: 28,
                color: theme.colors.mutedForeground,
              ),
              const SizedBox(height: 10),
              Text(
                '当前平台暂不支持内置 WebView',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                url != null && url.isNotEmpty
                    ? '目标地址：$url'
                    : '请在 macOS 桌面端或外部浏览器中预览本地应用。',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
                textAlign: TextAlign.center,
              ),
              if (url != null &&
                  url.isNotEmpty &&
                  onOpenExternalUrl != null) ...[
                const SizedBox(height: 12),
                FButton(
                  key: const Key('shell.preview.fallbackOpenExternal'),
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  prefix: const Icon(FLucideIcons.externalLink, size: 13),
                  onPress: () => unawaited(onOpenExternalUrl!(url)),
                  child: const Text('在外部浏览器打开'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
