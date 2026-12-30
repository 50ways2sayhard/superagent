import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/semantic_heading.dart';

/// User decision returned by [showDetectServersConfirmDialog].
enum DetectServersDialogOutcome { cancel, saveDetected, createEmptyAndOpen }

/// Explicit confirmation dialog before writing `.superagent/launch.json`.
Future<DetectServersDialogOutcome> showDetectServersConfirmDialog(
  BuildContext context, {
  required PreviewDetectResultView detection,
}) async {
  final outcome = await showFDialog<DetectServersDialogOutcome>(
    context: context,
    builder: (dialogCtx, style, animation) => Semantics(
      role: SemanticsRole.dialog,
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: true,
      label: '确认写入开发服务配置',
      child: FDialog(
        style: style,
        animation: animation,
        constraints: responsiveDialogConstraints(
          dialogCtx,
          minWidth: 280,
          maxWidth: 460,
          maxHeight: 620,
        ),
        builder: (ctx, _) {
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
                    FButton(
                      key: const Key('preview.detectDialog.cancel'),
                      variant: FButtonVariant.outline,
                      size: FButtonSizeVariant.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () =>
                          Navigator.of(ctx)
                              .pop(DetectServersDialogOutcome.cancel),
                      child: const Text('取消'),
                    ),
                    if (servers.isEmpty)
                      FButton(
                        key: const Key('preview.detectDialog.createLaunchJson'),
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => Navigator.of(ctx)
                            .pop(DetectServersDialogOutcome.createEmptyAndOpen),
                        child: const Text('创建 .superagent/launch.json'),
                      )
                    else
                      FButton(
                        key: const Key('preview.detectDialog.confirm'),
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () =>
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

/// Explicit confirmation dialog before running a newly configured dev server
/// command for the first time.
Future<bool> showConfirmStartServerDialog(
  BuildContext context, {
  required PreviewServerStateView server,
}) async {
  final confirmed = await showFDialog<bool>(
    context: context,
    builder: (dialogCtx, style, animation) => Semantics(
      role: SemanticsRole.dialog,
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: true,
      label: '确认启动开发服务',
      child: FDialog(
        style: style,
        animation: animation,
        constraints: responsiveDialogConstraints(
          dialogCtx,
          minWidth: 280,
          maxWidth: 420,
          maxHeight: 560,
        ),
        builder: (ctx, _) {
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
                    '首次启动开发服务「${server.name}」',
                    style: theme.typography.body.md.copyWith(
                      fontWeight: FontWeight.w600,
                      color: tokens.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Hub 将在工作区目录运行以下本地命令，并在停止或 Hub 关闭时自动回收整个进程组：',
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
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FButton(
                      key: const Key('preview.startConfirmDialog.cancel'),
                      variant: FButtonVariant.outline,
                      size: FButtonSizeVariant.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => Navigator.of(ctx).pop(false),
                      child: const Text('取消'),
                    ),
                    FButton(
                      key: const Key('preview.startConfirmDialog.confirm'),
                      size: FButtonSizeVariant.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => Navigator.of(ctx).pop(true),
                      child: const Text('确认启动'),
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
