import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../core/theme/app_visual_tokens.dart';

Widget buildPreviewWebView({
  Key? key,
  required String url,
  required int reloadSeq,
  String? serverName,
  bool serverRunning = false,
}) {
  return _FallbackPreviewSurface(
    key: key,
    url: url,
    serverName: serverName,
    serverRunning: serverRunning,
  );
}

class _FallbackPreviewSurface extends StatelessWidget {
  final String url;
  final String? serverName;
  final bool serverRunning;

  const _FallbackPreviewSurface({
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
        constraints: const BoxConstraints(maxWidth: 420),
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
              serverRunning ? '本地预览已就绪' : '预览画布',
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              url.isNotEmpty ? url : '请选择或启动本地开发服务器',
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
