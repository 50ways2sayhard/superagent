import 'package:material_ui/material_ui.dart';

import 'preview_webview_stub.dart'
    if (dart.library.js_interop) 'preview_webview_web.dart'
    if (dart.library.io) 'preview_webview_native.dart'
    as impl;

/// Platform-aware embedded loopback preview surface:
/// - Web: renders an `HTMLIFrameElement` via `HtmlElementView`.
/// - macOS Desktop: renders a native `WKWebView` via `AppKitView`.
/// - Linux/Windows/Tests: renders a graceful non-crashing loopback preview card.
Widget buildPreviewWebView({
  Key? key,
  required String url,
  required int reloadSeq,
  String? serverName,
  bool serverRunning = false,
}) => impl.buildPreviewWebView(
  key: key,
  url: url,
  reloadSeq: reloadSeq,
  serverName: serverName,
  serverRunning: serverRunning,
);
