import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/config/model_presets.dart';
import '../../../../core/models/hub_models.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/error_callout.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/live_status_region.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../shared/governance_unsaved_guard.dart';
import '../shared/thinking_level_options.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Extracts the `--permission-mode` value from a Claude Code CLI argument list.
String? extractClaudePermissionModeArg(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final token = args[i];
    if (token == '--permission-mode') {
      return i + 1 < args.length ? args[i + 1] : '';
    }
    if (token.startsWith('--permission-mode=')) {
      return token.substring('--permission-mode='.length);
    }
  }
  return null;
}

/// Returns whether [args] contains Claude Code's `--dangerously-skip-permissions` flag.
bool hasClaudeDangerousSkipPermissionsArg(List<String> args) {
  return args.any((token) => token == '--dangerously-skip-permissions');
}

/// Extracts the `-s` / `--sandbox` value from a Codex CLI argument list.
String? extractCodexSandboxArg(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final token = args[i];
    if (token == '-s' || token == '--sandbox') {
      return i + 1 < args.length ? args[i + 1] : '';
    }
    if (token.startsWith('--sandbox=')) {
      return token.substring('--sandbox='.length);
    }
    if (token.startsWith('-s=')) {
      return token.substring('-s='.length);
    }
  }
  return null;
}

/// Strips `--permission-mode` flags from a CLI argument list.
List<String> stripClaudePermissionModeArgs(List<String> args) {
  final out = <String>[];
  for (var i = 0; i < args.length; i++) {
    final token = args[i];
    if (token == '--permission-mode') {
      i++;
      continue;
    }
    if (token.startsWith('--permission-mode=')) {
      continue;
    }
    out.add(token);
  }
  return out;
}

/// Strips `-s` / `--sandbox` flags from a CLI argument list.
List<String> stripCodexSandboxArgs(List<String> args) {
  final out = <String>[];
  for (var i = 0; i < args.length; i++) {
    final token = args[i];
    if (token == '-s' || token == '--sandbox') {
      i++;
      continue;
    }
    if (token.startsWith('--sandbox=') || token.startsWith('-s=')) {
      continue;
    }
    out.add(token);
  }
  return out;
}

/// Pattern for valid POSIX environment variable names.
final RegExp kProfileEnvKeyPattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

const Set<String> _kBlockedProfileEnvVars = {
  'CLAUDECODE',
  'CLAUDE_CODE_ENTRYPOINT',
  'CLAUDE_CODE_SSE_PORT',
  'CODEX_THREAD_ID',
  'PI_SESSION_ID',
  'SUPERAGENT_CONFIG',
  'GITHUB_WEBHOOK_SECRET',
  'LD_PRELOAD',
  'NODE_OPTIONS',
};

/// Extracts all `--max-budget-usd` values from a Claude Code CLI argument list.
List<String> extractAllClaudeMaxBudgetUsdArgs(List<String> args) {
  final out = <String>[];
  for (var i = 0; i < args.length; i++) {
    final token = args[i];
    if (token == '--max-budget-usd') {
      out.add(i + 1 < args.length ? args[i + 1] : '');
      i++;
    } else if (token.startsWith('--max-budget-usd=')) {
      out.add(token.substring('--max-budget-usd='.length));
    }
  }
  return out;
}

/// Extracts all `--max-turns` values from a Claude Code CLI argument list.
List<String> extractAllClaudeMaxTurnsArgs(List<String> args) {
  final out = <String>[];
  for (var i = 0; i < args.length; i++) {
    final token = args[i];
    if (token == '--max-turns') {
      out.add(i + 1 < args.length ? args[i + 1] : '');
      i++;
    } else if (token.startsWith('--max-turns=')) {
      out.add(token.substring('--max-turns='.length));
    }
  }
  return out;
}

/// Extracts the effective `--max-budget-usd` value from a Claude Code CLI argument list.
String? extractClaudeMaxBudgetUsdArg(List<String> args) {
  final all = extractAllClaudeMaxBudgetUsdArgs(args);
  return all.isEmpty ? null : all.last;
}

/// Extracts the effective `--max-turns` value from a Claude Code CLI argument list.
String? extractClaudeMaxTurnsArg(List<String> args) {
  final all = extractAllClaudeMaxTurnsArgs(args);
  return all.isEmpty ? null : all.last;
}

/// Validates local executor form fields and returns a localized error, or `null`.
String? validateExecutorForm({
  required String id,
  required String agent,
  required String providerName,
  required String providerKind,
  required List<String> satisfies,
  required Iterable<String> existingIds,
  String? editingOriginalId,
  String? permissionMode,
  String? sandboxPolicy,
  String? maxConcurrentText,
  String? maxCostUsdText,
  String? maxTurnsText,
  List<({String key, String value})> envEntries = const [],
  Set<String> savedEnvKeys = const {},
  List<String> args = const [],
}) {
  final cleanId = id.trim();
  if (cleanId.isEmpty) {
    return '请填写执行器标识';
  }
  if (RegExp(r'\s').hasMatch(cleanId)) {
    return '执行器标识不能包含空格';
  }
  final duplicate = existingIds.any(
    (e) => e == cleanId && e != editingOriginalId,
  );
  if (duplicate) {
    return '执行器标识「$cleanId」已存在';
  }
  final cleanAgent = agent.trim();
  if (!const {'claude_code', 'codex', 'pi'}.contains(cleanAgent)) {
    return '请选择有效的 Agent 类型';
  }
  if (providerName.trim().isEmpty || providerKind.trim().isEmpty) {
    return '请填写模型服务商名称与类型';
  }
  if (satisfies.isEmpty) {
    return '请至少选择一个适用能力类';
  }
  if (cleanAgent == 'claude_code' &&
      hasClaudeDangerousSkipPermissionsArg(args)) {
    return '附加 CLI 参数中不允许使用 --dangerously-skip-permissions，请移除该参数并改用上方的「权限模式」配置';
  }
  final cleanPerm = permissionMode?.trim();
  if (cleanPerm != null && cleanPerm.isNotEmpty) {
    if (cleanAgent != 'claude_code') {
      return '权限模式仅适用于 Claude Code 执行器';
    }
    if (!kClaudePermissionModeLabels.containsKey(cleanPerm)) {
      return '不支持的权限模式：$cleanPerm';
    }
    final argMode = extractClaudePermissionModeArg(args);
    if (argMode != null && argMode != cleanPerm) {
      return '权限模式「$cleanPerm」与附加 CLI 参数中的 --permission-mode${argMode.isEmpty ? '' : ' $argMode'} 冲突，请移除重复参数';
    }
  }
  final cleanSandbox = sandboxPolicy?.trim();
  if (cleanSandbox != null && cleanSandbox.isNotEmpty) {
    if (cleanAgent != 'codex') {
      return '沙箱策略仅适用于 Codex 执行器';
    }
    if (!kCodexSandboxPolicyLabels.containsKey(cleanSandbox)) {
      return '不支持的沙箱策略：$cleanSandbox';
    }
    final argSandbox = extractCodexSandboxArg(args);
    if (argSandbox != null && argSandbox != cleanSandbox) {
      return '沙箱策略「$cleanSandbox」与附加 CLI 参数中的 -s/--sandbox${argSandbox.isEmpty ? '' : ' $argSandbox'} 冲突，请移除重复参数';
    }
  }
  final cleanMaxConcurrent = maxConcurrentText?.trim() ?? '';
  if (cleanMaxConcurrent.isNotEmpty) {
    final parsed = int.tryParse(cleanMaxConcurrent);
    if (parsed == null || parsed < 1) {
      return '最大并发数必须是大于等于 1 的整数';
    }
  }
  double? parsedMaxCost;
  final cleanMaxCost = maxCostUsdText?.trim() ?? '';
  if (cleanMaxCost.isNotEmpty) {
    if (!agentSupportsMaxCostUsd(cleanAgent)) {
      return '单次费用上限 (USD) 仅适用于 Claude Code 和 pi 执行器';
    }
    parsedMaxCost = double.tryParse(cleanMaxCost);
    if (parsedMaxCost == null ||
        !parsedMaxCost.isFinite ||
        parsedMaxCost <= 0) {
      return '单次费用上限 (USD) 必须是大于 0 的数值';
    }
  }
  int? parsedMaxTurns;
  final cleanMaxTurns = maxTurnsText?.trim() ?? '';
  if (cleanMaxTurns.isNotEmpty) {
    parsedMaxTurns = int.tryParse(cleanMaxTurns);
    if (parsedMaxTurns == null || parsedMaxTurns < 1) {
      return '最大轮次必须是大于等于 1 的整数';
    }
  }
  if (cleanAgent == 'claude_code') {
    if (parsedMaxCost != null) {
      for (final argBudget in extractAllClaudeMaxBudgetUsdArgs(args)) {
        final argVal = double.tryParse(argBudget.trim());
        if (argVal == null || argVal != parsedMaxCost) {
          return '单次费用上限「$cleanMaxCost」与附加 CLI 参数中的 --max-budget-usd${argBudget.isEmpty ? '' : ' $argBudget'} 冲突，请移除重复参数';
        }
      }
    }
    if (parsedMaxTurns != null) {
      for (final argTurns in extractAllClaudeMaxTurnsArgs(args)) {
        final argVal = int.tryParse(argTurns.trim());
        if (argVal == null || argVal != parsedMaxTurns) {
          return '最大轮次「$cleanMaxTurns」与附加 CLI 参数中的 --max-turns${argTurns.isEmpty ? '' : ' $argTurns'} 冲突，请移除重复参数';
        }
      }
    }
  }
  final seenEnvKeys = <String>{};
  for (final entry in envEntries) {
    final k = entry.key.trim();
    final v = entry.value;
    if (k.isEmpty && v.isEmpty) continue;
    if (k.isEmpty) {
      return '环境变量名称不能为空';
    }
    if (!kProfileEnvKeyPattern.hasMatch(k)) {
      return '环境变量名称「$k」格式无效（仅支持字母、数字和下划线，且不能以数字开头）';
    }
    final upper = k.toUpperCase();
    if (upper.startsWith('SA_')) {
      return '环境变量「$k」使用了系统保留前缀 SA_，不允许覆盖';
    }
    if (upper.startsWith('DYLD_') || _kBlockedProfileEnvVars.contains(upper)) {
      return '环境变量「$k」为系统受限变量，不允许在执行器中配置';
    }
    if (v == kProfileEnvMask && !savedEnvKeys.contains(k)) {
      return '环境变量「$k」不能直接使用脱敏占位符，请输入真实变量值';
    }
    if (!seenEnvKeys.add(k)) {
      return '环境变量「$k」重复';
    }
  }
  return null;
}

/// Splits a CLI argument string on whitespace while preserving single/double-quoted tokens.
List<String> parseExecutorArgs(String raw) {
  final out = <String>[];
  final buf = StringBuffer();
  String? quote;
  var hasToken = false;

  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (quote != null) {
      if (ch == quote) {
        quote = null;
      } else if (ch == r'\' && quote == '"' && i + 1 < raw.length) {
        buf.write(raw[++i]);
      } else {
        buf.write(ch);
      }
      hasToken = true;
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
      hasToken = true;
    } else if (ch.trim().isEmpty) {
      if (hasToken) {
        out.add(buf.toString());
        buf.clear();
        hasToken = false;
      }
    } else if (ch == r'\' && i + 1 < raw.length) {
      buf.write(raw[++i]);
      hasToken = true;
    } else {
      buf.write(ch);
      hasToken = true;
    }
  }
  if (hasToken) {
    out.add(buf.toString());
  }
  return out;
}

/// Formats CLI arguments into a single editable string, quoting tokens containing whitespace.
String formatExecutorArgs(List<String> args) {
  return args
      .map((a) {
        if (!RegExp(r'''[\s"']''').hasMatch(a)) return a;
        final escaped = a.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
        return '"$escaped"';
      })
      .join(' ');
}

/// Form card for creating or editing a local executor (`workers.yaml` profile).
class ExecutorEditorCard extends StatefulWidget {
  final GovernanceState gov;
  final FleetProfileView? initialProfile;
  final VoidCallback onCancel;
  final void Function(FleetProfileView profile, String? renameFrom) onSave;
  final bool embeddedInDialog;

  const ExecutorEditorCard({
    super.key,
    required this.gov,
    this.initialProfile,
    required this.onCancel,
    required this.onSave,
    this.embeddedInDialog = false,
  });

  @override
  State<ExecutorEditorCard> createState() => _ExecutorEditorCardState();
}

class _EnvRow {
  final TextEditingController keyCtrl;
  final TextEditingController valueCtrl;
  final String? originalSavedKey;
  bool obscure;

  _EnvRow({
    String key = '',
    String value = '',
    this.originalSavedKey,
    this.obscure = true,
  }) : keyCtrl = TextEditingController(text: key),
       valueCtrl = TextEditingController(text: value);

  bool get hasUnchangedSavedValue =>
      originalSavedKey != null &&
      keyCtrl.text.trim() == originalSavedKey &&
      valueCtrl.text.isEmpty;

  bool get canReveal => valueCtrl.text.isNotEmpty;

  void dispose() {
    keyCtrl.dispose();
    valueCtrl.dispose();
  }
}

class _ExecutorEditorCardState extends State<ExecutorEditorCard> {
  static const _defaultClaudePermissionMode = 'acceptEdits';
  static const _defaultCodexSandboxPolicy = 'workspace-write';
  static const _defaultModelSentinel = '';
  static const _customModelSentinel = '__custom_model__';

  static const _fallbackModelsByAgent =
      ModelPresets.defaultExecutorModelsByAgent;

  static const _satisfiesPresetLabels = <String, String>{
    'coder.high（编码开发）': 'coder.high',
    'reviewer.readonly（只读审查）': 'reviewer.readonly',
  };

  final _idController = TextEditingController();
  final _customModelController = TextEditingController();
  final _piProviderController = TextEditingController();
  final _providerNameController = TextEditingController();
  final _capabilitiesController = TextEditingController();
  final _binController = TextEditingController();
  final _argsController = TextEditingController();
  final _maxConcurrentController = TextEditingController();
  final _maxCostUsdController = TextEditingController();
  final _disabledMaxCostUsdController = TextEditingController();
  final _maxTurnsController = TextEditingController();
  final List<_EnvRow> _envRows = [];

  String _agent = 'claude_code';
  String _providerKind = 'approved_saas';
  String _model = _defaultModelSentinel;
  bool _customModelMode = false;
  String _effort = kDefaultThinkingSentinel;
  String _permissionMode = _defaultClaudePermissionMode;
  String _sandboxPolicy = _defaultCodexSandboxPolicy;
  bool _isolatedSandboxConfirmed = false;
  Set<String> _selectedSatisfies = {'coder.high'};
  bool _advancedOpen = false;
  bool _providerCustomized = false;
  bool _capabilitiesCustomized = false;
  String? _editingOriginalId;
  String? _formError;
  late _ExecutorFormSnapshot _baselineSnapshot;
  GovernanceEditorDirtyRegistry? _dirtyRegistry;

  bool _checkDirty() => _isDirty;

  @override
  void initState() {
    super.initState();
    final p = widget.initialProfile;
    if (p != null) {
      _editingOriginalId = p.id;
      _providerCustomized = true;
      _capabilitiesCustomized = true;
      _idController.text = p.id;
      _agent = kExecutorAgentLabels.containsKey(p.agent)
          ? p.agent
          : 'claude_code';
      _providerNameController.text = p.providerName.isNotEmpty
          ? p.providerName
          : _defaultProviderForAgent(_agent).$1;
      _providerKind = kExecutorProviderKindLabels.containsValue(p.providerKind)
          ? p.providerKind
          : (p.providerKind.isNotEmpty ? p.providerKind : 'approved_saas');
      final initialModel = p.model?.trim() ?? '';
      _model = initialModel.isEmpty ? _defaultModelSentinel : initialModel;
      _customModelController.text = initialModel;
      _customModelMode = false;
      _effort = p.effort ?? kDefaultThinkingSentinel;
      _piProviderController.text = p.piProvider ?? '';
      _selectedSatisfies = p.satisfies.isNotEmpty
          ? p.satisfies.toSet()
          : {'coder.high'};
      _capabilitiesController.text = p.capabilities.join(', ');
      _binController.text = p.bin ?? '';
      _maxConcurrentController.text = p.maxConcurrent?.toString() ?? '';
      _maxCostUsdController.text = agentSupportsMaxCostUsd(_agent)
          ? (p.maxCostUsd?.toString() ?? '')
          : '';
      _maxTurnsController.text = p.maxTurns?.toString() ?? '';
      for (final entry in p.env.entries) {
        final isMasked = entry.value == kProfileEnvMask;
        _envRows.add(
          _EnvRow(
            key: entry.key,
            value: isMasked ? '' : entry.value,
            originalSavedKey: isMasked ? entry.key : null,
            obscure: true,
          ),
        );
      }

      var editableArgs = List<String>.from(p.args);
      if (_agent == 'claude_code') {
        final typedMode = p.permissionMode?.trim();
        if (typedMode != null &&
            kClaudePermissionModeLabels.containsKey(typedMode)) {
          _permissionMode = typedMode;
        } else {
          final legacyMode = extractClaudePermissionModeArg(editableArgs);
          if (legacyMode != null &&
              kClaudePermissionModeLabels.containsKey(legacyMode)) {
            _permissionMode = legacyMode;
            editableArgs = stripClaudePermissionModeArgs(editableArgs);
          } else {
            _permissionMode = _defaultClaudePermissionMode;
          }
        }
        _sandboxPolicy = _defaultCodexSandboxPolicy;
      } else if (_agent == 'codex') {
        final typedPolicy = p.sandboxPolicy?.trim();
        if (typedPolicy != null &&
            kCodexSandboxPolicyLabels.containsKey(typedPolicy)) {
          _sandboxPolicy = typedPolicy;
        } else {
          final legacyPolicy = extractCodexSandboxArg(editableArgs);
          if (legacyPolicy != null &&
              kCodexSandboxPolicyLabels.containsKey(legacyPolicy)) {
            _sandboxPolicy = legacyPolicy;
            editableArgs = stripCodexSandboxArgs(editableArgs);
          } else {
            _sandboxPolicy = _defaultCodexSandboxPolicy;
          }
        }
        _permissionMode = _defaultClaudePermissionMode;
      } else {
        _permissionMode = _defaultClaudePermissionMode;
        _sandboxPolicy = _defaultCodexSandboxPolicy;
      }
      _argsController.text = formatExecutorArgs(editableArgs);
      _baselineSnapshot = _currentSnapshot();
      return;
    }

    _agent = 'claude_code';
    final (provName, provKind) = _defaultProviderForAgent(_agent);
    _providerNameController.text = provName;
    _providerKind = provKind;
    _selectedSatisfies = {'coder.high'};
    _capabilitiesController.text = _defaultCapabilitiesFor(_selectedSatisfies);
    _permissionMode = _defaultClaudePermissionMode;
    _sandboxPolicy = _defaultCodexSandboxPolicy;
    _argsController.text = '';
    _baselineSnapshot = _currentSnapshot();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextRegistry = GovernanceEditorGuardScope.maybeOf(context);
    if (!identical(_dirtyRegistry, nextRegistry)) {
      _dirtyRegistry?.unregister(_checkDirty);
      _dirtyRegistry = nextRegistry;
      _dirtyRegistry?.register(
        _checkDirty,
        title: '放弃未保存的执行器修改？',
        description: '当前执行器配置有尚未保存的更改，关闭后将丢失。',
      );
    }
  }

  static (String, String) _defaultProviderForAgent(String agent) {
    return switch (agent) {
      'codex' => ('openai', 'approved_saas'),
      'pi' => ('corp-llm', 'private'),
      _ => ('anthropic', 'approved_saas'),
    };
  }

  static String _defaultCapabilitiesFor(Set<String> satisfies) {
    final caps = <String>[];
    if (satisfies.contains('coder.high')) {
      caps.addAll(['tools:write', 'network:git']);
    }
    if (satisfies.contains('reviewer.readonly') &&
        !satisfies.contains('coder.high')) {
      caps.add('tools:readonly');
    }
    return caps.join(', ');
  }

  List<String> _parsedCapabilities() {
    return _capabilitiesController.text
        .split(RegExp(r'[,，\s]+'))
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toSet()
        .toList();
  }

  bool get _isDangerousMode =>
      (_agent == 'claude_code' && isDangerousPermissionMode(_permissionMode)) ||
      (_agent == 'codex' && isDangerousSandboxPolicy(_sandboxPolicy));

  bool get _canSave =>
      !widget.gov.isSaving && (!_isDangerousMode || _isolatedSandboxConfirmed);

  String? get _effectivePermissionMode =>
      _agent == 'claude_code' ? _permissionMode : null;

  String? get _effectiveSandboxPolicy =>
      _agent == 'codex' ? _sandboxPolicy : null;

  bool get _supportsMaxCostUsd => agentSupportsMaxCostUsd(_agent);

  String? get _effectiveMaxCostUsdText =>
      _supportsMaxCostUsd ? _maxCostUsdController.text : null;

  double? get _legacyUnsupportedMaxCostUsd {
    final initial = widget.initialProfile;
    if (initial == null ||
        initial.maxCostUsd == null ||
        _supportsMaxCostUsd ||
        agentSupportsMaxCostUsd(initial.agent)) {
      return null;
    }
    return initial.maxCostUsd;
  }

  Map<String, String> _parsedEnvMap() {
    final map = <String, String>{};
    for (final row in _envRows) {
      final k = row.keyCtrl.text.trim();
      final v = row.valueCtrl.text;
      if (k.isEmpty && v.isEmpty) continue;
      if (k.isNotEmpty) {
        if (row.hasUnchangedSavedValue) {
          map[k] = kProfileEnvMask;
        } else {
          map[k] = v;
        }
      }
    }
    return map;
  }

  int get _configuredEnvCount =>
      _envRows.where((r) => r.keyCtrl.text.trim().isNotEmpty).length;

  void _addEnvRow() {
    setState(() {
      _envRows.add(_EnvRow(obscure: true));
    });
  }

  void _removeEnvRow(int index) {
    if (index < 0 || index >= _envRows.length) return;
    final removed = _envRows.removeAt(index);
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
  }

  _ExecutorFormSnapshot _currentSnapshot() {
    final effectiveModel = _customModelMode
        ? _customModelController.text.trim()
        : _model.trim();
    final effectiveEffort = _effort == kDefaultThinkingSentinel
        ? null
        : _effort;
    return _ExecutorFormSnapshot(
      id: _idController.text.trim(),
      agent: _agent,
      providerName: _providerNameController.text.trim(),
      providerKind: _providerKind,
      model: effectiveModel,
      effort: effectiveEffort,
      permissionMode: _effectivePermissionMode,
      sandboxPolicy: _effectiveSandboxPolicy,
      piProvider: _agent == 'pi' ? _piProviderController.text.trim() : '',
      satisfies: _selectedSatisfies.toSet(),
      capabilities: _parsedCapabilities(),
      bin: _binController.text.trim(),
      maxConcurrent: _maxConcurrentController.text.trim(),
      maxCostUsd: _supportsMaxCostUsd ? _maxCostUsdController.text.trim() : '',
      maxTurns: _maxTurnsController.text.trim(),
      env: _parsedEnvMap(),
      args: parseExecutorArgs(_argsController.text),
    );
  }

  bool get _isDirty => _currentSnapshot() != _baselineSnapshot;

  Future<void> _handleCancel() async {
    if (_dirtyRegistry != null) {
      widget.onCancel();
      return;
    }
    if (_isDirty) {
      final discard = await confirmDiscardGovernanceChanges(
        context,
        title: '放弃未保存的执行器修改？',
        description: '当前执行器配置有尚未保存的更改，关闭后将丢失。',
      );
      if (!discard || !mounted) return;
    }
    widget.onCancel();
  }

  @override
  void dispose() {
    _dirtyRegistry?.unregister(_checkDirty);
    _idController.dispose();
    _customModelController.dispose();
    _piProviderController.dispose();
    _providerNameController.dispose();
    _capabilitiesController.dispose();
    _binController.dispose();
    _argsController.dispose();
    _maxConcurrentController.dispose();
    _maxCostUsdController.dispose();
    _disabledMaxCostUsdController.dispose();
    _maxTurnsController.dispose();
    for (final row in _envRows) {
      row.dispose();
    }
    super.dispose();
  }

  Map<String, String> _modelItems() {
    final knownModels = <String>{};
    final piProv = _piProviderController.text.trim();
    final lookupProvider = _agent == 'pi' && piProv.isNotEmpty
        ? piProv
        : _providerNameController.text.trim();
    final catalog = widget.gov.modelCatalog;
    if (catalog != null && lookupProvider.isNotEmpty) {
      knownModels.addAll(catalog.modelIdsForProvider(lookupProvider));
    }
    if (knownModels.isEmpty && catalog != null) {
      final fallbackProv = _providerNameController.text.trim();
      if (fallbackProv.isNotEmpty) {
        knownModels.addAll(catalog.modelIdsForProvider(fallbackProv));
      }
    }
    if (catalog != null && (_agent == 'claude_code' || _agent == 'codex')) {
      knownModels.addAll(catalog.localGatewayModelIds());
    }
    if (_agent == 'claude_code' &&
        (lookupProvider == 'anthropic' || lookupProvider.isEmpty)) {
      knownModels.addAll(_fallbackModelsByAgent['claude_code']!);
    } else if (knownModels.isEmpty) {
      knownModels.addAll(_fallbackModelsByAgent[_agent] ?? const []);
    }
    final current = _model.trim();
    return <String, String>{
      'Agent 默认（不指定）': _defaultModelSentinel,
      for (final m in knownModels) m: m,
      if (!_customModelMode &&
          current.isNotEmpty &&
          !knownModels.contains(current))
        '$current（当前配置，不在目录中）': current,
      '手动输入其他模型…': _customModelSentinel,
    };
  }

  Map<String, String> _agentItems() {
    return <String, String>{
      for (final entry in kExecutorAgentLabels.entries) entry.value: entry.key,
    };
  }

  Map<String, String> _providerKindItems() {
    final map = <String, String>{
      for (final entry in kExecutorProviderKindLabels.entries)
        entry.value: entry.key,
    };
    if (_providerKind.isNotEmpty && !map.containsValue(_providerKind)) {
      map[_providerKind] = _providerKind;
    }
    return map;
  }

  Map<String, String> _satisfiesItems() {
    final map = Map<String, String>.from(_satisfiesPresetLabels);
    for (final p in widget.gov.profiles) {
      for (final s in p.satisfies) {
        if (s.isNotEmpty && !map.containsValue(s)) {
          map[s] = s;
        }
      }
    }
    for (final s in _selectedSatisfies) {
      if (s.isNotEmpty && !map.containsValue(s)) {
        map[s] = s;
      }
    }
    return map;
  }

  Map<String, String> _permissionModeItems() {
    return <String, String>{
      for (final entry in kClaudePermissionModeLabels.entries)
        entry.value: entry.key,
    };
  }

  Map<String, String> _sandboxPolicyItems() {
    return <String, String>{
      for (final entry in kCodexSandboxPolicyLabels.entries)
        entry.value: entry.key,
    };
  }

  void _onAgentChanged(String? next) {
    if (next == null || next.isEmpty) return;
    setState(() {
      _agent = next;
      _isolatedSandboxConfirmed = false;
      if (!_providerCustomized) {
        final (name, kind) = _defaultProviderForAgent(next);
        _providerNameController.text =
            next == 'pi' && _piProviderController.text.trim().isNotEmpty
            ? _piProviderController.text.trim()
            : name;
        _providerKind = kind;
      }
      if (!allowedThinkingLevelsForAgent(next).contains(_effort)) {
        _effort = kDefaultThinkingSentinel;
      }
    });
  }

  void _onSatisfiesChanged(Set<String> next) {
    setState(() {
      _selectedSatisfies = next;
      if (!_capabilitiesCustomized) {
        _capabilitiesController.text = _defaultCapabilitiesFor(next);
      }
    });
  }

  void _save() {
    if (!_canSave) return;
    final satisfies = _selectedSatisfies.toList();
    final providerName = _providerNameController.text.trim();
    final args = parseExecutorArgs(_argsController.text);
    final permissionMode = _effectivePermissionMode;
    final sandboxPolicy = _effectiveSandboxPolicy;
    final envEntries = [
      for (final row in _envRows)
        (
          key: row.keyCtrl.text,
          value: row.hasUnchangedSavedValue
              ? kProfileEnvMask
              : row.valueCtrl.text,
        ),
    ];
    final savedEnvKeys = {
      for (final row in _envRows)
        if (row.hasUnchangedSavedValue && row.originalSavedKey != null)
          row.originalSavedKey!,
    };
    final error = validateExecutorForm(
      id: _idController.text,
      agent: _agent,
      providerName: providerName,
      providerKind: _providerKind,
      satisfies: satisfies,
      existingIds: widget.gov.profiles.map((p) => p.id),
      editingOriginalId: _editingOriginalId,
      permissionMode: permissionMode,
      sandboxPolicy: sandboxPolicy,
      maxConcurrentText: _maxConcurrentController.text,
      maxCostUsdText: _effectiveMaxCostUsdText,
      maxTurnsText: _maxTurnsController.text,
      envEntries: envEntries,
      savedEnvKeys: savedEnvKeys,
      args: args,
    );
    if (error != null) {
      setState(() => _formError = error);
      return;
    }
    setState(() => _formError = null);
    final model = (_customModelMode ? _customModelController.text : _model)
        .trim();
    final effort = _effort == kDefaultThinkingSentinel ? null : _effort;
    final bin = _binController.text.trim();
    final piProvider = _piProviderController.text.trim();
    final capabilities = _parsedCapabilities();
    final maxConcurrent = _maxConcurrentController.text.trim().isEmpty
        ? null
        : int.parse(_maxConcurrentController.text.trim());
    final maxCostUsd =
        !_supportsMaxCostUsd || _maxCostUsdController.text.trim().isEmpty
        ? null
        : double.parse(_maxCostUsdController.text.trim());
    final maxTurns = _maxTurnsController.text.trim().isEmpty
        ? null
        : int.parse(_maxTurnsController.text.trim());
    final env = _parsedEnvMap();
    final profile = FleetProfileView(
      id: _idController.text.trim(),
      agent: _agent,
      providerKind: _providerKind.trim(),
      providerName: providerName,
      model: model.isEmpty ? null : model,
      effort: effort,
      permissionMode: permissionMode,
      sandboxPolicy: sandboxPolicy,
      satisfies: satisfies,
      capabilities: capabilities,
      bin: bin.isEmpty ? null : bin,
      args: args,
      piProvider: _agent == 'pi' && piProvider.isNotEmpty ? piProvider : null,
      maxConcurrent: maxConcurrent,
      maxCostUsd: maxCostUsd,
      maxTurns: maxTurns,
      env: env,
    );
    widget.onSave(profile, _editingOriginalId);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final agentItems = _agentItems();
    final providerKindItems = _providerKindItems();
    final satisfiesItems = _satisfiesItems();
    final modelItems = _modelItems();

    final formContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!widget.embeddedInDialog) ...[
          Row(
            children: [
              Expanded(
                child: SemanticHeading(
                  level: 3,
                  child: Text(
                    _editingOriginalId == null
                        ? '新建本机执行器'
                        : '编辑本机执行器：$_editingOriginalId',
                    style: theme.typography.body.md.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: SaTextField(
                key: const Key('shell.executors.idField'),
                controller: _idController,
                onChanged: (_) => setState(() {}),
                labelWidget: const Text('执行器标识'),
                hint: '例如：claude-opus / codex-review',
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SaSelect<String>(
                key: const Key('shell.executors.agentSelect'),
                labelWidget: const Text('Agent 类型'),
                placeholder: '选择本地编码 Agent',
                options: [
                  for (final entry in (agentItems).entries)
                    SaSelectOption<String>(
                      value: entry.value,
                      label: entry.key,
                    ),
                ],
                value: _agent,
                onChangedNullable: _onAgentChanged,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SaMultiSelect<String>(
          key: const Key('shell.executors.satisfiesSelect'),
          labelWidget: const Text('适用能力类'),
          hintWidget: const Text('选择该执行器可承接的能力类型'),
          items: satisfiesItems,
          selectedValues: _selectedSatisfies,
          onChanged: _onSatisfiesChanged,
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: SaSelect<String>(
                key: const Key('shell.executors.modelSelect'),
                labelWidget: const Text('指定模型（可选）'),
                placeholder: '选择模型',
                options: [
                  for (final entry in (modelItems).entries)
                    SaSelectOption<String>(
                      value: entry.value,
                      label: entry.key,
                    ),
                ],
                value: _customModelMode ? _customModelSentinel : _model,
                onChangedNullable: (v) {
                  if (v == null) return;
                  setState(() {
                    if (v == _customModelSentinel) {
                      _customModelMode = true;
                      if (_customModelController.text.isEmpty &&
                          _model.isNotEmpty) {
                        _customModelController.text = _model;
                      }
                    } else {
                      _customModelMode = false;
                      _model = v;
                      _customModelController.text = v;
                    }
                  });
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SaSelect<String>(
                key: const Key('shell.executors.effortSelect'),
                labelWidget: const Text('思考强度'),
                placeholder: '选择思考强度',
                options: [
                  for (final entry in (thinkingLevelSelectItems(
                    allowedLevels: allowedThinkingLevelsForAgent(_agent),
                    currentValue: _effort == kDefaultThinkingSentinel
                        ? null
                        : _effort,
                  )).entries)
                    SaSelectOption<String>(
                      value: entry.value,
                      label: entry.key,
                    ),
                ],
                value: _effort,
                onChangedNullable: (v) {
                  if (v != null) {
                    setState(() => _effort = v);
                  }
                },
              ),
            ),
          ],
        ),
        if (_customModelMode) ...[
          const SizedBox(height: 10),
          SaTextField(
            key: const Key('shell.executors.customModelField'),
            controller: _customModelController,
            labelWidget: const Text('自定义模型标识'),
            hint: '输入完整模型名称，例如：opus / gpt-5.5',
          ),
        ],
        if (_agent == 'pi') ...[
          const SizedBox(height: 10),
          SaTextField(
            key: const Key('shell.executors.piProviderField'),
            controller: _piProviderController,
            onChanged: (v) {
              setState(() {
                if (!_providerCustomized && v.trim().isNotEmpty) {
                  _providerNameController.text = v.trim();
                }
              });
            },
            labelWidget: const Text('pi 模型服务标识（pi_provider）'),
            hint: '对应 ~/.pi/agent/models.json 中的 provider 键名',
          ),
        ],
        const SizedBox(height: 12),
        Container(
          key: const Key('shell.executors.permissionsSection'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: context.visualTokens.panel,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            border: Border.all(color: context.visualTokens.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '权限与沙箱',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: SaSelect<String>(
                      key: const Key('shell.executors.permissionModeSelect'),
                      enabled: _agent == 'claude_code',
                      labelWidget: const Text('权限模式（Permission Mode）'),
                      placeholder: _agent == 'claude_code'
                          ? '选择 Claude Code 权限模式'
                          : '仅 Claude Code 适用',
                      options: [
                        for (final entry in (_permissionModeItems()).entries)
                          SaSelectOption<String>(
                            value: entry.value,
                            label: entry.key,
                          ),
                      ],
                      value: _agent == 'claude_code' ? _permissionMode : null,
                      onChangedNullable: (v) {
                        if (v == null) return;
                        setState(() {
                          _permissionMode = v;
                          if (!isDangerousPermissionMode(v)) {
                            _isolatedSandboxConfirmed = false;
                          }
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SaSelect<String>(
                      key: const Key('shell.executors.sandboxPolicySelect'),
                      enabled: _agent == 'codex',
                      labelWidget: const Text('沙箱策略（Sandbox Policy）'),
                      placeholder: _agent == 'codex'
                          ? '选择 Codex 沙箱策略'
                          : '仅 Codex CLI 适用',
                      options: [
                        for (final entry in (_sandboxPolicyItems()).entries)
                          SaSelectOption<String>(
                            value: entry.value,
                            label: entry.key,
                          ),
                      ],
                      value: _agent == 'codex' ? _sandboxPolicy : null,
                      onChangedNullable: (v) {
                        if (v == null) return;
                        setState(() {
                          _sandboxPolicy = v;
                          if (!isDangerousSandboxPolicy(v)) {
                            _isolatedSandboxConfirmed = false;
                          }
                        });
                      },
                    ),
                  ),
                ],
              ),
              if (_isDangerousMode) ...[
                const SizedBox(height: 10),
                ErrorCallout.custom(
                  key: const Key('shell.executors.bypassWarningBanner'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  borderRadius: AppVisualTokens.radiusXs,
                  width: double.infinity,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Icon(
                          LucideIcons.shieldAlert,
                          size: 15,
                          color: context.visualTokens.dangerText,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Builder(
                          builder: (_) {
                            final warningMessage = _agent == 'claude_code'
                                ? 'Bypass 模式会跳过所有工具审批，仅建议在隔离容器或虚拟机中使用。'
                                : 'danger-full-access 会关闭沙箱文件系统限制，仅建议在隔离容器或虚拟机中使用。';
                            return LiveStatusRegion(
                              label: warningMessage,
                              kind: LiveStatusKind.alert,
                              child: Text(
                                warningMessage,
                                style: theme.typography.body.xs.copyWith(
                                  color: context.visualTokens.dangerText,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                SaCheckbox(
                  key: const Key('shell.executors.isolatedSandboxCheckbox'),
                  labelWidget: Text(
                    '我确认此执行器运行在隔离沙箱环境中',
                    style: theme.typography.body.xs,
                  ),
                  value: _isolatedSandboxConfirmed,
                  onChanged: (raw) {
                    final v = raw ?? false;
                    setState(() => _isolatedSandboxConfirmed = v);
                  },
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          key: const Key('shell.executors.runLimitsSection'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: context.visualTokens.panel,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
            border: Border.all(color: context.visualTokens.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '运行限制与保护',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, constraints) {
                  final maxConcurrentField = SaTextField(
                    key: const Key('shell.executors.maxConcurrentField'),
                    controller: _maxConcurrentController,
                    onChanged: (_) => setState(() {}),
                    keyboardType: TextInputType.number,
                    labelWidget: const Text('最大并发数'),
                    hint: '例如：2',
                    descriptionWidget: const Text('留空表示不限制'),
                  );
                  final supportsMaxCostUsd = _supportsMaxCostUsd;
                  final agentLabel = executorAgentLabel(_agent);
                  final maxCostUsdField = SaTextField(
                    key: const Key('shell.executors.maxCostUsdField'),
                    enabled: supportsMaxCostUsd,
                    controller: supportsMaxCostUsd
                        ? _maxCostUsdController
                        : _disabledMaxCostUsdController,
                    onChanged: (_) => setState(() {}),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    labelWidget: const Text('单次费用上限 (USD)'),
                    hint: supportsMaxCostUsd ? '例如：5.00' : '$agentLabel 暂不支持',
                    descriptionWidget: Text(
                      supportsMaxCostUsd
                          ? '单次运行硬上限'
                          : '$agentLabel 不上报费用，请改用「最大轮次」控制上限',
                    ),
                  );
                  final maxTurnsField = SaTextField(
                    key: const Key('shell.executors.maxTurnsField'),
                    controller: _maxTurnsController,
                    onChanged: (_) => setState(() {}),
                    keyboardType: TextInputType.number,
                    labelWidget: const Text('最大轮次'),
                    hint: '例如：40',
                    descriptionWidget: const Text('最大 Agent 轮次'),
                  );
                  final compact =
                      constraints.maxWidth < 520 ||
                      MediaQuery.sizeOf(context).width < 768;
                  if (compact) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        maxConcurrentField,
                        const SizedBox(height: 8),
                        maxCostUsdField,
                        const SizedBox(height: 8),
                        maxTurnsField,
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: maxConcurrentField),
                      const SizedBox(width: 8),
                      Expanded(child: maxCostUsdField),
                      const SizedBox(width: 8),
                      Expanded(child: maxTurnsField),
                    ],
                  );
                },
              ),
              if (_legacyUnsupportedMaxCostUsd != null) ...[
                const SizedBox(height: 10),
                Builder(
                  builder: (context) {
                    final tokens = context.visualTokens;
                    final legacyAmount = formatBudgetUsd(
                      _legacyUnsupportedMaxCostUsd!,
                    );
                    return Container(
                      key: const Key('shell.executors.legacyMaxCostNotice'),
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.statusWarningSurface,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        border: Border.all(color: tokens.statusWarningBorder),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(
                              LucideIcons.info,
                              size: 15,
                              color: tokens.statusWarning,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '该配置包含历史费用上限（\$$legacyAmount），保存后将自动清除此未生效项。',
                              style: theme.typography.body.xs.copyWith(
                                color: tokens.statusWarning,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 8),
        FocusableInteractiveControl(
          key: const Key('shell.executors.advancedToggle'),
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          expanded: _advancedOpen,
          onTap: () => setState(() => _advancedOpen = !_advancedOpen),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedDisclosureChevron(
                  expanded: _advancedOpen,
                  size: 14,
                  color: theme.colors.mutedForeground,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    '高级设置：服务商（${_providerNameController.text.trim()} / $_providerKind）· ${_configuredEnvCount > 0 ? '环境变量（$_configuredEnvCount 项）' : '环境变量'}与附加 CLI 参数',
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedDisclosure(
          expanded: _advancedOpen,
          builder: (_) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: SaTextField(
                      key: const Key('shell.executors.providerNameField'),
                      controller: _providerNameController,
                      onChanged: (_) =>
                          setState(() => _providerCustomized = true),
                      labelWidget: const Text('模型服务商名称'),
                      hint: '例如：anthropic / openai / corp-llm',
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SaSelect<String>(
                      key: const Key('shell.executors.providerKindSelect'),
                      labelWidget: const Text('服务商类型'),
                      placeholder: '选择服务商类型',
                      options: [
                        for (final entry in (providerKindItems).entries)
                          SaSelectOption<String>(
                            value: entry.value,
                            label: entry.key,
                          ),
                      ],
                      value: _providerKind,
                      onChangedNullable: (v) {
                        if (v == null) return;
                        setState(() {
                          _providerCustomized = true;
                          _providerKind = v;
                        });
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SaTextField(
                key: const Key('shell.executors.capabilitiesField'),
                controller: _capabilitiesController,
                onChanged: (_) => _capabilitiesCustomized = true,
                labelWidget: const Text('声明权限（逗号分隔）'),
                hint: '例如：tools:write, network:git 或 tools:readonly',
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: SaTextField(
                      key: const Key('shell.executors.binField'),
                      controller: _binController,
                      labelWidget: const Text('可执行文件路径（可选）'),
                      hint: '留空使用 PATH 中的默认命令',
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SaTextField(
                      key: const Key('shell.executors.argsField'),
                      controller: _argsController,
                      onChanged: (_) => setState(() {}),
                      labelWidget: const Text('附加 CLI 参数（可选）'),
                      hint: '空格分隔，例如：--verbose',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                key: const Key('shell.executors.envSection'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: context.visualTokens.panel,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                  border: Border.all(color: context.visualTokens.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '环境变量',
                                style: theme.typography.body.xs.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: theme.colors.foreground,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '仅注入此执行器子进程；归档与接口返回均不暴露明文（SA_* 为系统保留前缀）',
                                style: theme.typography.body.xs.copyWith(
                                  color: theme.colors.mutedForeground,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        SaButton.custom(
                          key: const Key('shell.executors.addEnvButton'),
                          variant: SaButtonVariant.outline,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          leading: const Icon(LucideIcons.plus, size: 13),
                          onPressed: _addEnvRow,
                          child: const Text('添加变量'),
                        ),
                      ],
                    ),
                    if (_envRows.isEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        '未配置自定义环境变量，默认继承宿主机安全环境。',
                        style: theme.typography.body.xs.copyWith(
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                    ] else ...[
                      const SizedBox(height: 8),
                      for (var i = 0; i < _envRows.length; i++) ...[
                        if (i > 0) const SizedBox(height: 6),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              flex: 2,
                              child: Semantics(
                                label: '环境变量名 ${i + 1}',
                                child: SaTextField(
                                  key: Key('shell.executors.envKey.$i'),
                                  controller: _envRows[i].keyCtrl,
                                  onChanged: (_) => setState(() {}),
                                  hint: '例如：ANTHROPIC_BASE_URL',
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 3,
                              child: Semantics(
                                label: '环境变量值 ${i + 1}',
                                child: SaTextField(
                                  key: Key('shell.executors.envValue.$i'),
                                  controller: _envRows[i].valueCtrl,
                                  onChanged: (_) => setState(() {}),
                                  obscureText: _envRows[i].obscure,
                                  hint: _envRows[i].hasUnchangedSavedValue
                                      ? '已保存（留空保持不变）'
                                      : '输入变量值',
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            AppIconButton.compact(
                              key: Key('shell.executors.envReveal.$i'),
                              semanticLabel: _envRows[i].obscure
                                  ? '显示变量值'
                                  : '隐藏变量值',
                              tooltip: _envRows[i].canReveal
                                  ? (_envRows[i].obscure ? '显示变量值' : '隐藏变量值')
                                  : '输入新值后可切换显示',
                              onPress: _envRows[i].canReveal
                                  ? () => setState(
                                      () => _envRows[i].obscure =
                                          !_envRows[i].obscure,
                                    )
                                  : null,
                              child: Icon(
                                _envRows[i].obscure
                                    ? LucideIcons.eye
                                    : LucideIcons.eyeOff,
                                size: 15,
                                color: _envRows[i].canReveal
                                    ? theme.colors.mutedForeground
                                    : theme.colors.disable(
                                        theme.colors.mutedForeground,
                                      ),
                              ),
                            ),
                            const SizedBox(width: 2),
                            AppIconButton.compact(
                              key: Key('shell.executors.envRemove.$i'),
                              semanticLabel: '删除环境变量',
                              tooltip: '删除环境变量',
                              onPress: () => _removeEnvRow(i),
                              child: Icon(
                                LucideIcons.trash2,
                                size: 15,
                                color: theme.colors.destructive,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_formError != null || widget.gov.saveError != null) ...[
          const SizedBox(height: 10),
          FormErrorBanner(
            message: _formError ?? widget.gov.saveError!,
            messageKey: const Key('shell.executors.formError'),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            SaButton.custom(
              key: const Key('shell.executors.saveButton'),
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              leading: widget.gov.isSaving
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: SaSpinner(size: SaSpinnerSize.sm),
                    )
                  : null,
              onPressed: _canSave ? _save : null,
              child: Text(widget.gov.isSaving ? '保存中…' : '保存并应用'),
            ),
            const SizedBox(width: 8),
            SaButton.custom(
              key: const Key('shell.executors.cancelButton'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: widget.gov.isSaving ? null : _handleCancel,
              child: const Text('取消'),
            ),
          ],
        ),
      ],
    );

    if (widget.embeddedInDialog) {
      return KeyedSubtree(
        key: const Key('shell.executors.editorCard'),
        child: formContent,
      );
    }
    return SaCard(
      padding: EdgeInsets.zero,
      key: const Key('shell.executors.editorCard'),
      child: Padding(padding: const EdgeInsets.all(14), child: formContent),
    );
  }
}

class _ExecutorFormSnapshot {
  final String id;
  final String agent;
  final String providerName;
  final String providerKind;
  final String model;
  final String? effort;
  final String? permissionMode;
  final String? sandboxPolicy;
  final String piProvider;
  final Set<String> satisfies;
  final List<String> capabilities;
  final String bin;
  final String maxConcurrent;
  final String maxCostUsd;
  final String maxTurns;
  final Map<String, String> env;
  final List<String> args;

  const _ExecutorFormSnapshot({
    required this.id,
    required this.agent,
    required this.providerName,
    required this.providerKind,
    required this.model,
    required this.effort,
    required this.permissionMode,
    required this.sandboxPolicy,
    required this.piProvider,
    required this.satisfies,
    required this.capabilities,
    required this.bin,
    required this.maxConcurrent,
    required this.maxCostUsd,
    required this.maxTurns,
    required this.env,
    required this.args,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _ExecutorFormSnapshot &&
          id == other.id &&
          agent == other.agent &&
          providerName == other.providerName &&
          providerKind == other.providerKind &&
          model == other.model &&
          effort == other.effort &&
          permissionMode == other.permissionMode &&
          sandboxPolicy == other.sandboxPolicy &&
          piProvider == other.piProvider &&
          setEquals(satisfies, other.satisfies) &&
          listEquals(capabilities, other.capabilities) &&
          bin == other.bin &&
          maxConcurrent == other.maxConcurrent &&
          maxCostUsd == other.maxCostUsd &&
          maxTurns == other.maxTurns &&
          mapEquals(env, other.env) &&
          listEquals(args, other.args);

  @override
  int get hashCode => Object.hash(
    id,
    agent,
    providerName,
    providerKind,
    model,
    effort,
    permissionMode,
    sandboxPolicy,
    piProvider,
    Object.hashAllUnordered(satisfies),
    Object.hashAll(capabilities),
    bin,
    maxConcurrent,
    maxCostUsd,
    maxTurns,
    Object.hashAllUnordered(
      env.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAll(args),
  );
}
