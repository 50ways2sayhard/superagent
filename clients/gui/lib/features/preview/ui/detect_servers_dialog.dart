import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/live_status_region.dart';
import '../../../core/widgets/semantic_heading.dart';

/// User decision returned by [showDetectServersConfirmDialog].
enum DetectServersDialogOutcome { cancel, saveDetected, createEmptyAndOpen }

/// Result returned by [showDetectServersConfirmDialog], including the
/// user-edited [LaunchConfigView] when [outcome] is
/// [DetectServersDialogOutcome.saveDetected].
class DetectServersDialogResult {
  final DetectServersDialogOutcome outcome;
  final LaunchConfigView? config;

  const DetectServersDialogResult._(this.outcome, [this.config]);

  const DetectServersDialogResult.cancel()
    : this._(DetectServersDialogOutcome.cancel);

  const DetectServersDialogResult.createEmptyAndOpen()
    : this._(DetectServersDialogOutcome.createEmptyAndOpen);

  const DetectServersDialogResult.saveDetected(LaunchConfigView config)
    : this._(DetectServersDialogOutcome.saveDetected, config);
}

final RegExp _validServerNameRe = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$');

/// Explicit confirmation and inline-editing dialog before writing
/// `.superagent/launch.json`.
Future<DetectServersDialogResult> showDetectServersConfirmDialog(
  BuildContext context, {
  required PreviewDetectResultView detection,
}) async {
  final result = await showAppDialog<DetectServersDialogResult>(
    context: context,
    builder: (dialogCtx) => SaDialog.custom(
      constraints: responsiveDialogConstraints(
        dialogCtx,
        minWidth: 280,
        maxWidth: 720,
        maxHeight: 680,
      ),
      semanticLabel: '确认写入开发服务配置',
      namesRoute: true,
      child: _DetectServersDialogBody(detection: detection),
    ),
  );
  return result ?? const DetectServersDialogResult.cancel();
}

class _EditableServerEntry {
  final int id;
  bool selected;
  final String? framework;
  final Map<String, String>? env;
  final int? readyTimeoutMs;
  final bool? autoVerify;
  final String originalUrl;
  final TextEditingController nameController;
  final TextEditingController portController;
  final TextEditingController cwdController;
  final TextEditingController commandController;
  final TextEditingController readyPathController;

  _EditableServerEntry({
    required this.id,
    required this.selected,
    required this.framework,
    required this.env,
    required this.readyTimeoutMs,
    required this.autoVerify,
    required this.originalUrl,
    required String name,
    required int port,
    required String cwd,
    required String command,
    required String readyPath,
  }) : nameController = TextEditingController(text: name),
       portController = TextEditingController(text: port.toString()),
       cwdController = TextEditingController(text: cwd),
       commandController = TextEditingController(text: command),
       readyPathController = TextEditingController(text: readyPath);

  factory _EditableServerEntry.fromServer(int id, LaunchServerConfigView s) {
    return _EditableServerEntry(
      id: id,
      selected: true,
      framework: s.framework,
      env: s.env,
      readyTimeoutMs: s.readyTimeoutMs,
      autoVerify: s.autoVerify,
      originalUrl: s.url,
      name: s.name,
      port: s.port,
      cwd: s.cwd,
      command: s.command,
      readyPath: (s.readyPath != null && s.readyPath!.trim().isNotEmpty)
          ? s.readyPath!.trim()
          : '/',
    );
  }

  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    nameController.dispose();
    portController.dispose();
    cwdController.dispose();
    commandController.dispose();
    readyPathController.dispose();
  }
}

class _DetectServersDialogBody extends StatefulWidget {
  final PreviewDetectResultView detection;

  const _DetectServersDialogBody({required this.detection});

  @override
  State<_DetectServersDialogBody> createState() =>
      _DetectServersDialogBodyState();
}

class _DetectServersDialogBodyState extends State<_DetectServersDialogBody> {
  final List<_EditableServerEntry> _entries = [];
  final List<_EditableServerEntry> _pendingDispose = [];
  int _nextId = 0;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final initialServers = widget.detection.suggestedConfig.servers.isNotEmpty
        ? widget.detection.suggestedConfig.servers
        : widget.detection.detected;
    for (final s in initialServers) {
      _entries.add(_EditableServerEntry.fromServer(_nextId++, s));
    }
  }

  @override
  void dispose() {
    for (final entry in _entries) {
      entry.dispose();
    }
    for (final entry in _pendingDispose) {
      entry.dispose();
    }
    _pendingDispose.clear();
    super.dispose();
  }

  void _addCustomServer() {
    final usedNames = _entries
        .map((e) => e.nameController.text.trim())
        .where((n) => n.isNotEmpty)
        .toSet();
    var name = 'custom';
    var idx = 2;
    while (usedNames.contains(name)) {
      name = 'custom-${idx++}';
    }

    final usedPorts = _entries
        .map((e) => int.tryParse(e.portController.text.trim()))
        .whereType<int>()
        .toSet();
    var port = 3000;
    while (usedPorts.contains(port) && port < 65535) {
      port++;
    }

    setState(() {
      _validationError = null;
      _entries.add(
        _EditableServerEntry(
          id: _nextId++,
          selected: true,
          framework: 'custom',
          env: null,
          readyTimeoutMs: null,
          autoVerify: null,
          originalUrl: 'http://localhost:$port',
          name: name,
          port: port,
          cwd: '.',
          command: 'npm run dev',
          readyPath: '/',
        ),
      );
    });
  }

  void _removeEntry(int index) {
    final removed = _entries[index];
    setState(() {
      _entries.removeAt(index);
      _validationError = null;
    });
    _pendingDispose.add(removed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingDispose.remove(removed);
      removed.dispose();
    });
  }

  String _buildLoopbackUrl(String originalUrl, int port) {
    final trimmed = originalUrl.trim();
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null &&
        (parsed.scheme == 'http' || parsed.scheme == 'https') &&
        isLoopbackPreviewUrl(trimmed)) {
      return parsed.replace(port: port).toString();
    }
    return 'http://localhost:$port';
  }

  void _handleConfirmSave() {
    final selectedEntries = _entries.where((e) => e.selected).toList();
    final seenNames = <String>{};
    final servers = <LaunchServerConfigView>[];

    for (var i = 0; i < selectedEntries.length; i++) {
      final entry = selectedEntries[i];
      final label = '第 ${i + 1} 个已选服务';

      final name = entry.nameController.text.trim();
      if (name.isEmpty || !_validServerNameRe.hasMatch(name)) {
        setState(() {
          _validationError = '$label 名称无效（需以字母或数字开头，仅含字母/数字/._-）';
        });
        return;
      }
      if (!seenNames.add(name)) {
        setState(() {
          _validationError = '服务名称「$name」重复，请修改后再保存';
        });
        return;
      }

      final port = int.tryParse(entry.portController.text.trim());
      if (port == null || port < 1 || port > 65535) {
        setState(() {
          _validationError = '服务「$name」端口必须是 1 到 65535 之间的整数';
        });
        return;
      }

      final command = entry.commandController.text.trim();
      if (command.isEmpty) {
        setState(() {
          _validationError = '服务「$name」启动命令不能为空';
        });
        return;
      }

      final rawCwd = entry.cwdController.text.trim();
      final cwd = rawCwd.isEmpty ? '.' : rawCwd;

      final rawReadyPath = entry.readyPathController.text.trim();
      final readyPath = rawReadyPath.isEmpty
          ? '/'
          : (rawReadyPath.startsWith('/') ? rawReadyPath : '/$rawReadyPath');

      servers.add(
        LaunchServerConfigView(
          name: name,
          framework: entry.framework,
          command: command,
          cwd: cwd,
          port: port,
          url: _buildLoopbackUrl(entry.originalUrl, port),
          env: entry.env,
          readyPath: readyPath,
          readyTimeoutMs: entry.readyTimeoutMs,
          autoVerify: entry.autoVerify,
        ),
      );
    }

    final config = LaunchConfigView(
      version: widget.detection.suggestedConfig.version,
      autoVerify: widget.detection.suggestedConfig.autoVerify,
      servers: servers,
    );
    Navigator.of(context).pop(DetectServersDialogResult.saveDetected(config));
  }

  Widget _buildLabeledField({
    required Key fieldKey,
    required String label,
    required TextEditingController controller,
    required bool enabled,
    required AppVisualTokens tokens,
    required AppThemeData theme,
    bool mono = false,
    String? hint,
    TextInputType? keyboardType,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.typography.body.xs.copyWith(
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
            color: tokens.textSecondary,
          ),
        ),
        const SizedBox(height: 4),
        SaTextField(
          key: fieldKey,
          controller: controller,
          semanticLabel: label,
          hint: hint,
          mono: mono,
          enabled: enabled,
          keyboardType: keyboardType,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 6,
          ),
          onChanged: (_) {
            if (_validationError != null) {
              setState(() => _validationError = null);
            }
          },
        ),
      ],
    );
  }

  Widget _buildServerCard(
    BuildContext context,
    int index,
    _EditableServerEntry entry,
    AppVisualTokens tokens,
    AppThemeData theme,
  ) {
    final nameField = _buildLabeledField(
      fieldKey: Key('preview.detectDialog.name.$index'),
      label: 'Name',
      controller: entry.nameController,
      enabled: entry.selected,
      tokens: tokens,
      theme: theme,
      hint: 'web',
    );
    final portField = _buildLabeledField(
      fieldKey: Key('preview.detectDialog.port.$index'),
      label: 'Port',
      controller: entry.portController,
      enabled: entry.selected,
      tokens: tokens,
      theme: theme,
      mono: true,
      hint: '3000',
      keyboardType: TextInputType.number,
    );
    final cwdField = _buildLabeledField(
      fieldKey: Key('preview.detectDialog.cwd.$index'),
      label: 'Directory',
      controller: entry.cwdController,
      enabled: entry.selected,
      tokens: tokens,
      theme: theme,
      mono: true,
      hint: '.',
    );
    final commandField = _buildLabeledField(
      fieldKey: Key('preview.detectDialog.command.$index'),
      label: 'Command',
      controller: entry.commandController,
      enabled: entry.selected,
      tokens: tokens,
      theme: theme,
      mono: true,
      hint: 'npm run dev',
    );
    final readyPathField = _buildLabeledField(
      fieldKey: Key('preview.detectDialog.readyPath.$index'),
      label: 'Ready Path',
      controller: entry.readyPathController,
      enabled: entry.selected,
      tokens: tokens,
      theme: theme,
      mono: true,
      hint: '/',
    );

    return Container(
      key: Key('preview.detectDialog.card.$index'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: entry.selected ? tokens.card : tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(
          color: entry.selected ? tokens.borderSubtle : tokens.hairline,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SaCheckbox(
                key: Key('preview.detectDialog.checkbox.$index'),
                value: entry.selected,
                semanticLabel: '启用服务 ${entry.nameController.text}',
                onChanged: (val) {
                  setState(() {
                    entry.selected = val ?? false;
                    _validationError = null;
                  });
                },
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: ValueListenableBuilder<TextEditingValue>(
                        valueListenable: entry.nameController,
                        builder: (_, value, _) {
                          final displayName = value.text.trim().isEmpty
                              ? '未命名服务'
                              : value.text.trim();
                          return Text(
                            displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              fontWeight: FontWeight.w600,
                              color: entry.selected
                                  ? tokens.textPrimary
                                  : tokens.textTertiary,
                            ),
                          );
                        },
                      ),
                    ),
                    if (entry.framework != null &&
                        entry.framework!.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.statusInfoSurface,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusXs,
                            ),
                          ),
                          child: Text(
                            entry.framework!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 10,
                              color: tokens.statusInfo,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              AppIconButton.compact(
                key: Key('preview.detectDialog.delete.$index'),
                semanticLabel: '删除服务',
                tooltip: '删除服务',
                onPress: () => _removeEntry(index),
                child: Icon(
                  LucideIcons.trash2,
                  size: 13,
                  color: tokens.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Opacity(
            opacity: entry.selected ? 1.0 : 0.6,
            child: LayoutBuilder(
              builder: (ctx, constraints) {
                if (constraints.maxWidth >= 520) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 3, child: nameField),
                      const SizedBox(width: 8),
                      Expanded(flex: 2, child: portField),
                      const SizedBox(width: 8),
                      Expanded(flex: 3, child: cwdField),
                      const SizedBox(width: 8),
                      Expanded(flex: 3, child: commandField),
                      const SizedBox(width: 8),
                      Expanded(flex: 2, child: readyPathField),
                    ],
                  );
                }
                if (constraints.maxWidth >= 320) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 3, child: nameField),
                          const SizedBox(width: 8),
                          Expanded(flex: 2, child: portField),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 3, child: cwdField),
                          const SizedBox(width: 8),
                          Expanded(flex: 2, child: readyPathField),
                        ],
                      ),
                      const SizedBox(height: 8),
                      commandField,
                    ],
                  );
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    nameField,
                    const SizedBox(height: 6),
                    portField,
                    const SizedBox(height: 6),
                    cwdField,
                    const SizedBox(height: 6),
                    commandField,
                    const SizedBox(height: 6),
                    readyPathField,
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SemanticHeading(
            level: 2,
            child: Text(
              '检测到 ${_entries.length} 个开发服务',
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
          if (_entries.isEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: tokens.softCard,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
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
              constraints: const BoxConstraints(maxHeight: 380),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < _entries.length; i++)
                      KeyedSubtree(
                        key: ValueKey('detect-entry-${_entries[i].id}'),
                        child: _buildServerCard(
                          context,
                          i,
                          _entries[i],
                          tokens,
                          theme,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 8),
          SaButton.custom(
            key: const Key('preview.detectDialog.addCustom'),
            variant: SaButtonVariant.outline,
            size: SaButtonSize.xs,
            onPressed: _addCustomServer,
            leading: const Icon(LucideIcons.plus, size: 13),
            child: const Text('添加自定义服务'),
          ),
          if (_validationError != null) ...[
            const SizedBox(height: 10),
            Container(
              key: const Key('preview.detectDialog.validationError'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.dangerSurface,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                border: Border.all(color: tokens.alertBorder),
              ),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.circleAlert,
                    size: 14,
                    color: tokens.dangerText,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: LiveStatusRegion(
                      label: _validationError!,
                      kind: LiveStatusKind.alert,
                      child: Text(
                        _validationError!,
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.dangerText,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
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
                    Navigator.of(context)
                        .pop(const DetectServersDialogResult.cancel()),
                child: const Text('取消'),
              ),
              if (_entries.isEmpty)
                SaButton.custom(
                  key: const Key('preview.detectDialog.createLaunchJson'),
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => Navigator.of(
                    context,
                  ).pop(const DetectServersDialogResult.createEmptyAndOpen()),
                  child: const Text('创建 .superagent/launch.json'),
                )
              else
                SaButton.custom(
                  key: const Key('preview.detectDialog.confirm'),
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: _handleConfirmSave,
                  child: const Text('确认写入配置'),
                ),
            ],
          ),
        ],
      ),
    );
  }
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
