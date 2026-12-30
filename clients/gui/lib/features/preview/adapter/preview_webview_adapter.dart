import 'package:material_ui/material_ui.dart';

import '../../../core/models/preview_models.dart';
import 'preview_webview_adapter_stub.dart'
    if (dart.library.js_interop) 'preview_webview_adapter_web.dart'
    if (dart.library.io) 'preview_webview_adapter_native.dart'
    as impl;

/// Controller for the embedded preview webview (macOS WKWebView, Web iframe,
/// or fallback canvas).
abstract class PreviewWebViewController {
  Future<void> loadUrl(String url);
  Future<void> reload();
  Future<void> goBack();
  Future<void> goForward();
  void dispose();
}

/// Builds the platform-appropriate embedded preview viewport restricted to
/// loopback URLs.
Widget buildPreviewWebView({
  Key? key,
  required String? url,
  required int reloadSeq,
  String? screenshotDataUrl,
  PreviewMountMode mountMode = PreviewMountMode.fallback,
  bool isRunning = false,
  void Function(PreviewWebViewController controller)? onControllerCreated,
  void Function(String url)? onUrlChanged,
}) => impl.buildPreviewWebView(
  key: key,
  url: url,
  reloadSeq: reloadSeq,
  screenshotDataUrl: screenshotDataUrl,
  mountMode: mountMode,
  isRunning: isRunning,
  onControllerCreated: onControllerCreated,
  onUrlChanged: onUrlChanged,
);
