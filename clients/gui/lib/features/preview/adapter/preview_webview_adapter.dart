import 'package:material_ui/material_ui.dart';

import 'preview_webview_adapter_stub.dart'
    if (dart.library.js_interop) 'preview_webview_adapter_web.dart'
    if (dart.library.io) 'preview_webview_adapter_native.dart'
    as impl;

/// Whether this platform has a native desktop/mobile webview or Web iframe
/// implementation available.
bool get kPreviewWebViewSupported => impl.kPreviewWebViewSupported;

/// Platform-specific factory (native webview on desktop/mobile, iframe on Web).
PreviewWebViewAdapter createPreviewWebViewAdapter({
  Future<void> Function(String url)? onOpenExternalUrl,
}) => impl.createPreviewWebViewAdapter(onOpenExternalUrl: onOpenExternalUrl);

/// Narrow seam between the Right Dock Preview tab and the underlying platform
/// webview / iframe implementation, mirroring [TerminalEmulatorAdapter].
abstract class PreviewWebViewAdapter {
  /// Whether this adapter renders a live embedded webview or iframe.
  bool get isEmbeddedSupported;

  /// Current loaded URL, if any.
  String? get currentUrl;

  Future<void> loadUrl(String url);
  Future<void> goBack();
  Future<void> goForward();
  Future<void> reload();
  Future<bool> canGoBack();
  Future<bool> canGoForward();
  void dispose();

  void Function(String url)? onUrlChanged;
  void Function(String title)? onTitleChanged;
  void Function(bool loading)? onLoadingChanged;
  void Function(String blockedUrl)? onNavigationBlocked;
  void Function(String message)? onLoadError;

  Widget buildView({Key? key, required BuildContext context});
}
