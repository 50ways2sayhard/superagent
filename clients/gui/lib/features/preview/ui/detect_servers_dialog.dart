import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/semantic_heading.dart';

/// User decision returned by [showDetectServersConfirmDialog].
enum DetectServersDialogOutcome { cancel, saveDetected, createEmptyAndOpen }

/// Explicit confirmation dialog before writing `.superagent/launch.json`.
Future<DetectServersDialogOutcome> showDetectServersConfirmDialog(
  BuildContext context, {
  required PreviewDetectResultView detection,
}) async {
  final outcome = await showAppDialog<DetectServersDialogOutcome>(
    context: context,
    builder: (dialogCtx) => SaDialog.custom(
      constraints: responsiveDialogConstraints(
        dialogCtx,
        minWidth: 280,
        maxWidth: 460,
        maxHeight: 620,
      ),
      semanticLabel: '确认写入开发服务配置',
      namesRoute: true,
      child: Builder(
        builder: (ctx) {
          final tokens = ctx.visualTokens;
          final theme = ctx.theme;
          final servers = detection.suggestedConfig.servers;
          return SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SemanticHeading(
                  level: 2,
                  child: Text(
                    '检测到 ${servers.length} 个开发服务',
                    style: theme.typography.body.md.copyWith(
                      fontWeight: FontWeight.w600,
                      color: tokens.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '确认后将写入 .superagent/launch.json，所有预览地址均限制为本地回环地址。',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textSecondary,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 12),
                if (servers.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: tokens.softCard,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusSm,
                      ),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Text(
                      '未自动识别到常见前端/后端开发服务（Vite / Next.js / Flutter Web / Node）。可直接创建 .superagent/launch.json 模板并在编辑器中手动配置。',
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textSecondary,
                        height: 1.45,
                      ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 240),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final s in servers)
                            Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: tokens.card,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusSm,
                                ),
                                border: Border.all(color: tokens.borderSubtle),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          s.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.typography.body.xs
                                              .copyWith(
                                                fontWeight: FontWeight.w600,
                                                color: tokens.textPrimary,
                                              ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        ':${s.port}',
                                        style: theme.typography.body.xs
                                            .copyWith(
                                              color: tokens.textSecondary,
                                            ),
                                      ),
                                      if (s.framework != null &&
                                          s.framework!.isNotEmpty) ...[
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 1,
                                            ),
                                            decoration: BoxDecoration(
                                              color: tokens.statusInfoSurface,
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppVisualTokens.radiusXs,
                                                  ),
                                            ),
                                            child: Text(
                                              s.framework!,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: theme.typography.body.xs
                                                  .copyWith(
                                                    fontSize: 10,
                                                    color: tokens.statusInfo,
                                                  ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${s.command}  (${s.cwd})',
                                    style: theme.typography.body.xs.copyWith(
                                      fontSize: 11,
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 14),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    SaButton.custom(
                      key: const Key('preview.detectDialog.cancel'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: () =>
                          Navigator.of(ctx)
                              .pop(DetectServersDialogOutcome.cancel),
                      child: const Text('取消'),
                    ),
                    if (servers.isEmpty)
                      SaButton.custom(
                        key: const Key('preview.detectDialog.createLaunchJson'),
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () => Navigator.of(ctx)
                            .pop(DetectServersDialogOutcome.createEmptyAndOpen),
                        child: const Text('创建 .superagent/launch.json'),
                      )
                    else
                      SaButton.custom(
                        key: const Key('preview.detectDialog.confirm'),
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () =>
                            Navigator.of(ctx)
                                .pop(DetectServersDialogOutcome.saveDetected),
                        child: const Text('确认写入配置'),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
  return outcome ?? DetectServersDialogOutcome.cancel;
}

/// Explicit confirmation dialog before running a newly configured or modified
/// dev server command (for initial start or restart).
Future<bool> showConfirmStartServerDialog(
  BuildContext context, {
  required PreviewServerStateView server,
  bool isRestart = false,
}) async {
  final sortedEnv = server.env.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (dialogCtx) => SaDialog.custom(
      constraints: responsiveDialogConstraints(
        dialogCtx,
        minWidth: 280,
        maxWidth: 420,
        maxHeight: 560,
      ),
      semanticLabel: isRestart ? '确认重启开发服务' : '确认启动开发服务',
      namesRoute: true,
      child: Builder(
        builder: (ctx) {
          final tokens = ctx.visualTokens;
          final theme = ctx.theme;
          return SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SemanticHeading(
                  level: 2,
                  child: Text(
                    isRestart
                        ? '确认重启开发服务「${server.name}」'
                        : '首次启动开发服务「${server.name}」',
                    style: theme.typography.body.md.copyWith(
                      fontWeight: FontWeight.w600,
                      color: tokens.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  isRestart
                      ? '该服务的命令或环境变量尚未确认或已变更。确认后 Hub 将重启该本地开发服务进程，并在停止或 Hub 关闭时自动回收整个进程组：'
                      : 'Hub 将在工作区目录运行以下本地命令，并在停止或 Hub 关闭时自动回收整个进程组：',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textSecondary,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: tokens.codeBg,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        server.command,
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '目录：${server.cwd}  ·  地址：${server.url}',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          color: tokens.textSecondary,
                        ),
                      ),
                      if (sortedEnv.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          '环境变量：${sortedEnv.map((e) => '${e.key}=${e.value}').join(', ')}',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    SaButton.custom(
                      key: Key(
                        isRestart
                            ? 'preview.restartConfirmDialog.cancel'
                            : 'preview.startConfirmDialog.cancel',
                      ),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: const Text('取消'),
                    ),
                    SaButton.custom(
                      key: Key(
                        isRestart
                            ? 'preview.restartConfirmDialog.confirm'
                            : 'preview.startConfirmDialog.confirm',
                      ),
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: () => Navigator.of(ctx).pop(true),
                      child: Text(isRestart ? '确认重启' : '确认启动'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
  return confirmed == true;
}
