import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../../core/config/model_presets.dart';
import '../../../../core/models/hub_models.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import 'executor_card.dart';
import '../shared/thinking_level_options.dart';

/// Validates local executor form fields and returns a localized error, or `null`.
String? validateExecutorForm({
  required String id,
  required String agent,
  required String providerName,
  required String providerKind,
  required List<String> satisfies,
  required Iterable<String> existingIds,
  String? editingOriginalId,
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
  if (!const {'claude_code', 'codex', 'pi'}.contains(agent.trim())) {
    return '请选择有效的 Agent 类型';
  }
  if (providerName.trim().isEmpty || providerKind.trim().isEmpty) {
    return '请填写模型服务商名称与类型';
  }
  if (satisfies.isEmpty) {
    return '请至少选择一个适用能力类';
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

class _ExecutorEditorCardState extends State<ExecutorEditorCard> {
  static const _defaultClaudeArgs = ['--permission-mode', 'bypassPermissions'];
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

  String _agent = 'claude_code';
  String _providerKind = 'approved_saas';
  String _model = _defaultModelSentinel;
  bool _customModelMode = false;
  String _effort = kDefaultThinkingSentinel;
  Set<String> _selectedSatisfies = {'coder.high'};
  bool _advancedOpen = false;
  bool _providerCustomized = false;
  bool _capabilitiesCustomized = false;
  bool _argsCustomized = false;
  String? _editingOriginalId;
  String? _formError;

  @override
  void initState() {
    super.initState();
    final p = widget.initialProfile;
    if (p != null) {
      _editingOriginalId = p.id;
      _providerCustomized = true;
      _capabilitiesCustomized = true;
      _argsCustomized = true;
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
      _argsController.text = formatExecutorArgs(p.args);
      return;
    }

    _agent = 'claude_code';
    final (provName, provKind) = _defaultProviderForAgent(_agent);
    _providerNameController.text = provName;
    _providerKind = provKind;
    _selectedSatisfies = {'coder.high'};
    _capabilitiesController.text = _defaultCapabilitiesFor(_selectedSatisfies);
    _argsController.text = formatExecutorArgs(_defaultClaudeArgs);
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

  bool get _isDirty {
    final p = widget.initialProfile;
    final effectiveModel = _customModelMode
        ? _customModelController.text.trim()
        : _model.trim();
    final effectiveEffort = _effort == kDefaultThinkingSentinel
        ? null
        : _effort;
    if (p == null) {
      return _idController.text.trim().isNotEmpty ||
          effectiveModel.isNotEmpty ||
          effectiveEffort != null ||
          _binController.text.trim().isNotEmpty;
    }
    return _idController.text.trim() != p.id ||
        _agent != p.agent ||
        _providerNameController.text.trim() != p.providerName ||
        _providerKind != p.providerKind ||
        effectiveModel != (p.model ?? '') ||
        effectiveEffort != p.effort ||
        _piProviderController.text.trim() != (p.piProvider ?? '') ||
        !setEquals(_selectedSatisfies, p.satisfies.toSet()) ||
        !listEquals(_parsedCapabilities(), p.capabilities) ||
        _binController.text.trim() != (p.bin ?? '') ||
        !listEquals(parseExecutorArgs(_argsController.text), p.args);
  }

  Future<void> _handleCancel() async {
    if (_isDirty && _editingOriginalId != null) {
      final discard = await showConfirmActionDialog(
        context,
        title: '放弃未保存的执行器修改？',
        description: '当前执行器配置有尚未保存的更改，关闭后将丢失。',
        confirmLabel: '放弃修改',
        destructive: true,
      );
      if (!discard) return;
    }
    widget.onCancel();
  }

  @override
  void dispose() {
    _idController.dispose();
    _customModelController.dispose();
    _piProviderController.dispose();
    _providerNameController.dispose();
    _capabilitiesController.dispose();
    _binController.dispose();
    _argsController.dispose();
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

  void _onAgentChanged(String? next) {
    if (next == null || next.isEmpty) return;
    setState(() {
      _agent = next;
      if (!_providerCustomized) {
        final (name, kind) = _defaultProviderForAgent(next);
        _providerNameController.text =
            next == 'pi' && _piProviderController.text.trim().isNotEmpty
            ? _piProviderController.text.trim()
            : name;
        _providerKind = kind;
      }
      if (!_argsCustomized) {
        _argsController.text = next == 'claude_code'
            ? formatExecutorArgs(_defaultClaudeArgs)
            : '';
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
    final satisfies = _selectedSatisfies.toList();
    final providerName = _providerNameController.text.trim();
    final error = validateExecutorForm(
      id: _idController.text,
      agent: _agent,
      providerName: providerName,
      providerKind: _providerKind,
      satisfies: satisfies,
      existingIds: widget.gov.profiles.map((p) => p.id),
      editingOriginalId: _editingOriginalId,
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
    final args = parseExecutorArgs(_argsController.text);
    final capabilities = _parsedCapabilities();
    final profile = FleetProfileView(
      id: _idController.text.trim(),
      agent: _agent,
      providerKind: _providerKind.trim(),
      providerName: providerName,
      model: model.isEmpty ? null : model,
      effort: effort,
      satisfies: satisfies,
      capabilities: capabilities,
      bin: bin.isEmpty ? null : bin,
      args: args,
      piProvider: _agent == 'pi' && piProvider.isNotEmpty ? piProvider : null,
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
        Row(
          children: [
            Expanded(
              child: Text(
                _editingOriginalId == null
                    ? '新建本机执行器'
                    : '编辑本机执行器：$_editingOriginalId',
                style: theme.typography.body.md.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (widget.embeddedInDialog)
              AppIconButton(
                key: const Key('shell.executors.closeEditorButton'),
                semanticLabel: '关闭编辑器',
                variant: FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                onPress: widget.gov.isSaving ? null : _handleCancel,
                child: const Icon(FLucideIcons.x, size: 15),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: FTextField(
                key: const Key('shell.executors.idField'),
                control: FTextFieldControl.managed(
                  controller: _idController,
                  onChange: (_) => setState(() {}),
                ),
                label: const Text('执行器标识'),
                hint: '例如：claude-opus / codex-review',
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FSelect<String>(
                key: const Key('shell.executors.agentSelect'),
                label: const Text('Agent 类型'),
                hint: '选择本地编码 Agent',
                items: agentItems,
                control: FSelectControl.lifted(
                  value: _agent,
                  onChange: _onAgentChanged,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        FMultiSelect<String>(
          key: const Key('shell.executors.satisfiesSelect'),
          label: const Text('适用能力类'),
          hint: const Text('选择该执行器可承接的能力类型'),
          items: satisfiesItems,
          control: FMultiValueControl.lifted(
            value: _selectedSatisfies,
            onChange: _onSatisfiesChanged,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: FSelect<String>(
                key: const Key('shell.executors.modelSelect'),
                label: const Text('指定模型（可选）'),
                hint: '选择模型',
                items: modelItems,
                control: FSelectControl.lifted(
                  value: _customModelMode ? _customModelSentinel : _model,
                  onChange: (v) {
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
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FSelect<String>(
                key: const Key('shell.executors.effortSelect'),
                label: const Text('思考强度'),
                hint: '选择思考强度',
                items: thinkingLevelSelectItems(
                  allowedLevels: allowedThinkingLevelsForAgent(_agent),
                  currentValue: _effort == kDefaultThinkingSentinel
                      ? null
                      : _effort,
                ),
                control: FSelectControl.lifted(
                  value: _effort,
                  onChange: (v) {
                    if (v != null) {
                      setState(() => _effort = v);
                    }
                  },
                ),
              ),
            ),
          ],
        ),
        if (_customModelMode) ...[
          const SizedBox(height: 10),
          FTextField(
            key: const Key('shell.executors.customModelField'),
            control: FTextFieldControl.managed(
              controller: _customModelController,
            ),
            label: const Text('自定义模型标识'),
            hint: '输入完整模型名称，例如：opus / gpt-5.5',
          ),
        ],
        if (_agent == 'pi') ...[
          const SizedBox(height: 10),
          FTextField(
            key: const Key('shell.executors.piProviderField'),
            control: FTextFieldControl.managed(
              controller: _piProviderController,
              onChange: (v) {
                setState(() {
                  if (!_providerCustomized && v.text.trim().isNotEmpty) {
                    _providerNameController.text = v.text.trim();
                  }
                });
              },
            ),
            label: const Text('pi 模型服务标识（pi_provider）'),
            hint: '对应 ~/.pi/agent/models.json 中的 provider 键名',
          ),
        ],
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
                Text(
                  '高级设置：服务商（${_providerNameController.text.trim()} / $_providerKind）· 权限与 CLI 参数',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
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
                    child: FTextField(
                      key: const Key('shell.executors.providerNameField'),
                      control: FTextFieldControl.managed(
                        controller: _providerNameController,
                        onChange: (_) =>
                            setState(() => _providerCustomized = true),
                      ),
                      label: const Text('模型服务商名称'),
                      hint: '例如：anthropic / openai / corp-llm',
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FSelect<String>(
                      key: const Key('shell.executors.providerKindSelect'),
                      label: const Text('服务商类型'),
                      hint: '选择服务商类型',
                      items: providerKindItems,
                      control: FSelectControl.lifted(
                        value: _providerKind,
                        onChange: (v) {
                          if (v == null) return;
                          setState(() {
                            _providerCustomized = true;
                            _providerKind = v;
                          });
                        },
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              FTextField(
                key: const Key('shell.executors.capabilitiesField'),
                control: FTextFieldControl.managed(
                  controller: _capabilitiesController,
                  onChange: (_) => _capabilitiesCustomized = true,
                ),
                label: const Text('声明权限（逗号分隔）'),
                hint: '例如：tools:write, network:git 或 tools:readonly',
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FTextField(
                      key: const Key('shell.executors.binField'),
                      control: FTextFieldControl.managed(
                        controller: _binController,
                      ),
                      label: const Text('可执行文件路径（可选）'),
                      hint: '留空使用 PATH 中的默认命令',
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FTextField(
                      key: const Key('shell.executors.argsField'),
                      control: FTextFieldControl.managed(
                        controller: _argsController,
                        onChange: (_) => _argsCustomized = true,
                      ),
                      label: const Text('附加 CLI 参数（可选）'),
                      hint: '空格分隔，例如：--permission-mode bypassPermissions',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (_formError != null || widget.gov.saveError != null) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: theme.colors.destructive.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: theme.colors.destructive.withValues(alpha: 0.35),
              ),
            ),
            child: Text(
              _formError ?? widget.gov.saveError!,
              key: const Key('shell.executors.formError'),
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.destructive,
              ),
            ),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            FButton(
              key: const Key('shell.executors.saveButton'),
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              prefix: widget.gov.isSaving
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: FCircularProgress(
                        size: FCircularProgressSizeVariant.xs,
                      ),
                    )
                  : null,
              onPress: widget.gov.isSaving ? null : _save,
              child: Text(widget.gov.isSaving ? '保存中…' : '保存并应用'),
            ),
            const SizedBox(width: 8),
            FButton(
              key: const Key('shell.executors.cancelButton'),
              variant: FButtonVariant.outline,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: widget.gov.isSaving ? null : _handleCancel,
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
    return FCard(
      key: const Key('shell.executors.editorCard'),
      child: Padding(padding: const EdgeInsets.all(14), child: formContent),
    );
  }
}
