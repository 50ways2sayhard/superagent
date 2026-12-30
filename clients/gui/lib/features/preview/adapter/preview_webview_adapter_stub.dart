import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import 'preview_webview_adapter.dart';

bool get kPreviewWebViewSupported => false;

PreviewWebViewAdapter createPreviewWebViewAdapter({
  Future<void> Function(String url)? onOpenExternalUrl,
}) => StubPreviewWebViewAdapter();

class StubPreviewWebViewAdapter implements PreviewWebViewAdapter {
  String? _currentUrl;

  @override
  bool get isEmbeddedSupported => false;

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
    _currentUrl = url;
    onUrlChanged?.call(url);
  }

  @override
  Future<void> goBack() async {}

  @override
  Future<void> goForward() async {}

  @override
  Future<void> reload() async {}

  @override
  Future<bool> canGoBack() async => false;

  @override
  Future<bool> canGoForward() async => false;

  @override
  void dispose() {}

  @override
  Widget buildView({Key? key, required BuildContext context}) {
    final theme = context.theme;
    return Center(
      key: key ?? const Key('shell.preview.unsupported'),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Text(
          '当前平台暂不支持内置预览',
          style: theme.typography.body.sm.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
      ),
    );
  }
}
