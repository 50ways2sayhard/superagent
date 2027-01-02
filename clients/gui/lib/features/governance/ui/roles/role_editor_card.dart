import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/config/model_presets.dart';
import '../../../../core/models/hub_models.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/role_avatar.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../shared/governance_unsaved_guard.dart';
import 'role_card.dart';
import '../shared/thinking_level_options.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Validates role editor fields and returns a localized error message, or `null` when valid.
String? validateRoleForm({
  required String name,
  required List<String> workers,
  String collaboration = 'delegate',
  required String modelId,
  required Iterable<String> existingRoleNames,
  String? editingOriginalName,
}) {
  final cleanName = name.trim();
  if (cleanName.isEmpty) {
    return '请填写角色名称';
  }
  if (RegExp(r'[\s@]').hasMatch(cleanName)) {
    return '角色名称不能包含空格或 @ 符号';
  }
  final duplicate = existingRoleNames.any(
    (r) => r == cleanName && r != editingOriginalName,
  );
  if (duplicate) {
    return '角色名称「$cleanName」已存在';
  }
  if (collaboration != 'solo' && workers.isEmpty) {
    return '请至少选择一个或填写一个执行器';
  }
  if (modelId.trim().isEmpty) {
    return '请选择或填写调度模型标识';
  }
  return null;
}

/// Form card for creating or editing a `roles.yaml` entry.
class RoleEditorCard extends StatefulWidget {
  final GovernanceState gov;
  final RoleView? initialRole;
  final VoidCallback onCancel;
  final void Function(RoleView role, String? renameFrom) onSave;
  final bool embeddedInDialog;

  const RoleEditorCard({
    super.key,
    required this.gov,
    this.initialRole,
    required this.onCancel,
    required this.onSave,
    this.embeddedInDialog = false,
  });

  @override
  State<RoleEditorCard> createState() => _RoleEditorCardState();
}

class _RoleEditorCardState extends State<RoleEditorCard> {
  static const _customModelSentinel = '__custom_model__';

  static const _collabOptionLabels = <String, String>{
    '独立完成（直接交付结果）': 'solo',
    '委派协同（拆分任务分配）': 'delegate',
    '完成后送审（需经审核）': 'review',
  };

  static const _defaultModelsByProvider =
      ModelPresets.defaultRoleModelsByProvider;

  static const _maxReworkOptions = <String, int>{
    '系统默认（3 次）': -1,
    '不返工（0 次）': 0,
    '最多 1 次': 1,
    '最多 2 次': 2,
    '最多 3 次': 3,
    '最多 4 次': 4,
    '最多 5 次': 5,
  };

  static const _maxLeadAnswersOptions = <String, int>{
    '系统默认（2 次）': -1,
    '不自答（0 次）': 0,
    '最多 1 次': 1,
    '最多 2 次': 2,
    '最多 3 次': 3,
    '最多 5 次': 5,
  };

  final _nameController = TextEditingController();
  final _avatarController = TextEditingController();
  final _customModelController = TextEditingController();
  final _workersFallbackController = TextEditingController();
  final _promptController = TextEditingController();

  bool _advancedOpen = false;
  bool _advancedModelCustomized = false;
  String _collaboration = 'solo';
  String _providerName = 'anthropic';
  String _providerKind = 'approved_saas';
  String _modelId = 'claude-opus-5-5';
  String _thinkingLevel = kDefaultThinkingSentinel;
  bool _customModelMode = false;
  Set<String> _selectedWorkers = {};
  Set<String> _selectedSkills = {};
  Set<String> _selectedMcpServers = {};
  int _maxReworkChoice = -1;
  bool _leadFirstAnswer = false;
  bool _leadFirstCustomized = false;
  int _maxLeadAnswersChoice = -1;
  String? _editingOriginalName;
  String? _formError;
  late _RoleFormSnapshot _baselineSnapshot;
  GovernanceEditorDirtyRegistry? _dirtyRegistry;
  GovernanceBloc? _govBloc;
  bool _slicesActivated = false;
  static const _requiredSlices = {GovernanceSlice.integrations};

  bool _checkDirty() => _isDirty;

  @override
  void initState() {
    super.initState();
    final role = widget.initialRole;
    if (role != null) {
      _advancedModelCustomized = true;
      _editingOriginalName = role.name;
      _nameController.text = role.name;
      _avatarController.text = role.avatar ?? '';
      _collaboration = role.collaboration;
      _providerName = role.providerName.isNotEmpty
          ? role.providerName
          : 'anthropic';
      _providerKind = role.providerKind.isNotEmpty
          ? role.providerKind
          : 'approved_saas';
      _modelId = role.modelId;
      _thinkingLevel = role.thinkingLevel ?? kDefaultThinkingSentinel;
      _customModelController.text = role.modelId;
      _selectedWorkers = role.workers.toSet();
      _selectedSkills = role.skills.toSet();
      _selectedMcpServers = role.mcpServers.toSet();
      _workersFallbackController.text = role.workers.join(', ');
      _maxReworkChoice = role.maxRework ?? -1;
      _leadFirstAnswer = role.leadFirstAnswer ?? (role.collaboration != 'solo');
      _leadFirstCustomized = role.leadFirstAnswer != null;
      _maxLeadAnswersChoice = role.maxLeadAnswers ?? -1;
      _promptController.text = role.prompt;
      _baselineSnapshot = _currentSnapshot();
      return;
    }

    final catalog = widget.gov.modelCatalog;
    final firstProfile = widget.gov.profiles.firstOrNull;
    final defaultProvider = firstProfile?.providerName.isNotEmpty == true
        ? firstProfile!.providerName
        : (catalog?.defaultProvider?.isNotEmpty == true
              ? catalog!.defaultProvider!
              : 'anthropic');
    final defaultKind = firstProfile?.providerKind.isNotEmpty == true
        ? firstProfile!.providerKind
        : (defaultProvider == 'ollama' ? 'private' : 'approved_saas');
    final catalogModels =
        catalog?.modelIdsForProvider(defaultProvider) ?? const [];
    final defaultModel = firstProfile?.model?.isNotEmpty == true
        ? firstProfile!.model!
        : (defaultProvider == catalog?.defaultProvider &&
                  catalog?.defaultModelId?.isNotEmpty == true
              ? catalog!.defaultModelId!
              : (catalogModels.firstOrNull ??
                    _defaultModelsByProvider[defaultProvider]?.first ??
                    'claude-opus-5-5'));
    _providerName = defaultProvider;
    _providerKind = defaultKind;
    _modelId = defaultModel;
    _customModelController.text = defaultModel;
    _selectedWorkers = firstProfile != null ? {firstProfile.id} : {};
    _workersFallbackController.text = firstProfile?.id ?? '';
    _baselineSnapshot = _currentSnapshot();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bloc = context.read<GovernanceBloc?>();
    _govBloc = bloc;
    if (!_slicesActivated && bloc != null) {
      _slicesActivated = true;
      bloc.add(const GovernanceSlicesActivated(_requiredSlices));
    }
    final nextRegistry = GovernanceEditorGuardScope.maybeOf(context);
    if (!identical(_dirtyRegistry, nextRegistry)) {
      _dirtyRegistry?.unregister(_checkDirty);
      _dirtyRegistry = nextRegistry;
      _dirtyRegistry?.register(
        _checkDirty,
        title: '放弃未保存的角色修改？',
        description: '当前角色配置有尚未保存的更改，关闭后将丢失。',
      );
    }
  }

  _RoleFormSnapshot _currentSnapshot() {
    final workers = _workerItems().isNotEmpty
        ? _selectedWorkers.toSet()
        : _workersFallbackController.text
              .split(',')
              .map((w) => w.trim())
              .where((w) => w.isNotEmpty)
              .toSet();
    final effectiveModel = _customModelMode
        ? _customModelController.text.trim()
        : _modelId.trim();
    final usesWorkers = _collaboration != 'solo' || workers.isNotEmpty;
    return _RoleFormSnapshot(
      name: _nameController.text.trim(),
      avatar: _avatarController.text.trim(),
      prompt: _promptController.text.trim(),
      collaboration: _collaboration,
      providerName: _providerName.trim(),
      providerKind: _providerKind.trim(),
      modelId: effectiveModel,
      thinkingLevel: _thinkingLevel,
      workers: workers,
      skills: _selectedSkills.toSet(),
      mcpServers: _selectedMcpServers.toSet(),
      maxReworkChoice: _collaboration == 'solo' ? -1 : _maxReworkChoice,
      leadFirstAnswer: usesWorkers ? _leadFirstAnswer : false,
      maxLeadAnswersChoice: usesWorkers && _leadFirstAnswer
          ? _maxLeadAnswersChoice
          : -1,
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
        title: '放弃未保存的角色修改？',
        description: '当前角色配置有尚未保存的更改，关闭后将丢失。',
      );
      if (!discard || !mounted) return;
    }
    widget.onCancel();
  }

  @override
  void dispose() {
    final bloc = _govBloc;
    if (_slicesActivated && bloc != null && !bloc.isClosed) {
      bloc.add(const GovernanceSlicesDeactivated(_requiredSlices));
    }
    _dirtyRegistry?.unregister(_checkDirty);
    _nameController.dispose();
    _avatarController.dispose();
    _customModelController.dispose();
    _workersFallbackController.dispose();
    _promptController.dispose();
    super.dispose();
  }

  Map<String, String> _providerNameItems() {
    final map = <String, String>{};
    void addProvider(String raw) {
      final key = raw.trim();
      if (key.isEmpty || map.containsValue(key)) return;
      map[roleProviderLabel(key)] = key;
    }

    final catalog = widget.gov.modelCatalog;
    if (catalog != null && catalog.providers.isNotEmpty) {
      for (final p in catalog.providers) {
        addProvider(p.id);
      }
    }
    for (final p in widget.gov.profiles) {
      addProvider(p.providerName);
    }
    for (final r in widget.gov.roles) {
      addProvider(r.providerName);
    }
    if (catalog == null || catalog.providers.isEmpty) {
      for (final key in kRoleProviderLabels.keys) {
        addProvider(key);
      }
    }
    addProvider(_providerName);
    return map;
  }

  Map<String, String> _modelIdItems() {
    final models = <String>{};
    final catalog = widget.gov.modelCatalog;
    if (catalog != null) {
      models.addAll(catalog.modelIdsForProvider(_providerName));
    }
    for (final p in widget.gov.profiles) {
      final m = p.model?.trim();
      if (m != null && m.isNotEmpty && p.providerName == _providerName) {
        models.add(m);
      }
    }
    for (final r in widget.gov.roles) {
      if (r.providerName == _providerName && r.modelId.trim().isNotEmpty) {
        models.add(r.modelId.trim());
      }
    }
    if (catalog == null || catalog.modelIdsForProvider(_providerName).isEmpty) {
      for (final m in _defaultModelsByProvider[_providerName] ?? const []) {
        models.add(m);
      }
    }
    if (!_customModelMode && _modelId.trim().isNotEmpty) {
      models.add(_modelId.trim());
    }
    return <String, String>{
      for (final m in models) m: m,
      '手动输入其他模型…': _customModelSentinel,
    };
  }

  Map<String, String> _workerItems() {
    final map = <String, String>{};
    for (final p in widget.gov.profiles) {
      final agentText = p.agent.trim();
      final label = agentText.isEmpty ? p.id : '${p.id}（$agentText）';
      map[label] = p.id;
    }
    for (final w in _selectedWorkers) {
      if (w.isNotEmpty && !map.containsValue(w)) {
        map[w] = w;
      }
    }
    return map;
  }

  Map<String, String> _skillItems() {
    final map = <String, String>{};
    for (final s in widget.gov.skills) {
      final desc = s.description?.trim();
      final label = desc != null && desc.isNotEmpty
          ? '${s.name} — ${desc.length > 36 ? "${desc.substring(0, 36)}…" : desc}'
          : s.name;
      map[label] = s.name;
    }
    for (final name in _selectedSkills) {
      if (name.isNotEmpty && !map.containsValue(name)) {
        map[name] = name;
      }
    }
    return map;
  }

  void _onWorkersChanged(Set<String> next) {
    FleetProfileView? firstMatch;
    for (final p in widget.gov.profiles) {
      if (next.contains(p.id)) {
        firstMatch = p;
        break;
      }
    }
    setState(() {
      _selectedWorkers = next;
      if (firstMatch != null) {
        if (firstMatch.providerKind.isNotEmpty) {
          _providerKind = firstMatch.providerKind;
        }
        if (!_advancedModelCustomized) {
          if (firstMatch.providerName.isNotEmpty) {
            _providerName = firstMatch.providerName;
          }
          final catalogDefault = widget.gov.modelCatalog
              ?.modelIdsForProvider(_providerName)
              .firstOrNull;
          final matchedModel = firstMatch.model?.trim().isNotEmpty == true
              ? firstMatch.model!.trim()
              : (catalogDefault ??
                    _defaultModelsByProvider[_providerName]?.firstOrNull);
          if (matchedModel != null && matchedModel.isNotEmpty) {
            _modelId = matchedModel;
            _customModelController.text = matchedModel;
          }
        }
      }
    });
  }

  void _onProviderChanged(String? next) {
    if (next == null || next.isEmpty) return;
    final matchingProfile = widget.gov.profiles
        .where((p) => p.providerName == next)
        .firstOrNull;
    final catalogModels =
        widget.gov.modelCatalog?.modelIdsForProvider(next) ?? const [];
    final suggestedModel =
        matchingProfile?.model ??
        catalogModels.firstOrNull ??
        _defaultModelsByProvider[next]?.firstOrNull ??
        _modelId;
    setState(() {
      _advancedModelCustomized = true;
      _providerName = next;
      if (matchingProfile != null && matchingProfile.providerKind.isNotEmpty) {
        _providerKind = matchingProfile.providerKind;
      } else if (next == 'ollama') {
        _providerKind = 'private';
      }
      if (!_customModelMode && suggestedModel.isNotEmpty) {
        _modelId = suggestedModel;
        _customModelController.text = suggestedModel;
      }
    });
  }

  void _save() {
    final workerMap = _workerItems();
    final workers = workerMap.isNotEmpty
        ? _selectedWorkers.toList()
        : _workersFallbackController.text
              .split(',')
              .map((w) => w.trim())
              .where((w) => w.isNotEmpty)
              .toList();
    final effectiveModel = _customModelMode
        ? _customModelController.text.trim()
        : _modelId.trim();
    final error = validateRoleForm(
      name: _nameController.text,
      workers: workers,
      collaboration: _collaboration,
      modelId: effectiveModel,
      existingRoleNames: widget.gov.roles.map((r) => r.name),
      editingOriginalName: _editingOriginalName,
    );
    if (error != null) {
      setState(() => _formError = error);
      return;
    }
    setState(() => _formError = null);
    final rawAvatar = _avatarController.text.trim();
    final usesWorkers = _collaboration != 'solo' || workers.isNotEmpty;
    final role = RoleView(
      name: _nameController.text.trim(),
      avatar: rawAvatar.isEmpty ? null : rawAvatar,
      prompt: _promptController.text.trim(),
      providerKind: _providerKind.trim(),
      providerName: _providerName.trim(),
      modelId: effectiveModel,
      thinkingLevel: _thinkingLevel == kDefaultThinkingSentinel
          ? null
          : _thinkingLevel,
      workers: workers,
      skills: _selectedSkills.toList()..sort(),
      mcpServers: _selectedMcpServers.toList()..sort(),
      collaboration: _collaboration,
      maxRework: _collaboration == 'solo'
          ? null
          : (_maxReworkChoice >= 0 ? _maxReworkChoice : null),
      leadFirstAnswer: usesWorkers ? _leadFirstAnswer : null,
      maxLeadAnswers:
          usesWorkers && _leadFirstAnswer && _maxLeadAnswersChoice >= 0
          ? _maxLeadAnswersChoice
          : null,
    );
    widget.onSave(role, _editingOriginalName);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final providerItems = _providerNameItems();
    final modelItems = _modelIdItems();
    final workerItems = _workerItems();
    final skillItems = _skillItems();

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
                    _editingOriginalName == null
                        ? '新建角色'
                        : '编辑角色：$_editingOriginalName',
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
        SaTextField(
          key: const Key('shell.roles.nameField'),
          controller: _nameController,
          onChanged: (_) => setState(() {}),
          labelWidget: const Text('角色名称'),
          hint: '例如：开发工程师 / 调研助理 / 代码审查员',
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: RoleAvatar(
                roleName: _nameController.text.trim().isEmpty
                    ? '?'
                    : _nameController.text.trim(),
                avatar: _avatarController.text.trim(),
                size: 36,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SaTextField(
                key: const Key('shell.roles.avatarField'),
                controller: _avatarController,
                onChanged: (_) => setState(() {}),
                labelWidget: const Text('角色头像（可选）'),
                hint: '点击下方表情选择，或粘贴表情 / 图片链接',
              ),
            ),
            if (_avatarController.text.trim().isNotEmpty) ...[
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: SaButton.custom(
                  key: const Key('shell.roles.avatarClear'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => setState(() {
                    _avatarController.clear();
                  }),
                  child: const Text('清除'),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final emoji in kRoleAvatarPresets)
              SaButton.custom(
                key: Key('shell.roles.avatarPreset.$emoji'),
                variant: _avatarController.text.trim() == emoji
                    ? SaButtonVariant.primary
                    : SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: () => setState(() {
                  _avatarController.text = emoji;
                }),
                child: Text(emoji),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: SaSelect<String>(
                key: const Key('shell.roles.collabSelect'),
                labelWidget: const Text('协作模式'),
                placeholder: '选择协作方式',
                options: [
                  for (final entry in (_collabOptionLabels).entries)
                    SaSelectOption<String>(
                      value: entry.value,
                      label: entry.key,
                    ),
                ],
                value: _collaboration,
                onChangedNullable: (v) {
                  if (v != null) {
                    setState(() {
                      _collaboration = v;
                      if (!_leadFirstCustomized) {
                        _leadFirstAnswer = v != 'solo';
                      }
                    });
                  }
                },
              ),
            ),
            if (_collaboration != 'solo') ...[
              const SizedBox(width: 8),
              Expanded(
                child: SaSelect<int>(
                  key: const Key('shell.roles.maxReworkSelect'),
                  labelWidget: const Text('最大返工次数'),
                  placeholder: '选择返工上限',
                  options: [
                    for (final entry in (_maxReworkOptions).entries)
                      SaSelectOption<int>(value: entry.value, label: entry.key),
                  ],
                  value: _maxReworkOptions.containsValue(_maxReworkChoice)
                      ? _maxReworkChoice
                      : -1,
                  onChangedNullable: (v) {
                    if (v != null) {
                      setState(() => _maxReworkChoice = v);
                    }
                  },
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        if (workerItems.isNotEmpty)
          SaMultiSelect<String>(
            key: const Key('shell.roles.workersSelect'),
            labelWidget: Text(
              _collaboration == 'solo' ? '可选执行器（留空则由角色直接完成）' : '可用执行器',
            ),
            hintWidget: Text(
              _collaboration == 'solo' ? '可选：不选则由角色亲自完成' : '点击选择可用执行器',
            ),
            items: workerItems,
            selectedValues: _selectedWorkers,
            emptyText: '暂无可用执行器',
            onChanged: _onWorkersChanged,
          )
        else
          SaTextField(
            key: const Key('shell.roles.workersField'),
            controller: _workersFallbackController,
            labelWidget: Text(
              _collaboration == 'solo'
                  ? '可选执行器标识（留空则由角色直接完成）'
                  : '执行器标识（多个请用逗号分隔）',
            ),
            hint: '输入已配置的执行器编号',
          ),
        if (skillItems.isNotEmpty) ...[
          const SizedBox(height: 10),
          SaMultiSelect<String>(
            key: const Key('shell.roles.skillsSelect'),
            labelWidget: const Text('绑定本地技能（可选）'),
            hintWidget: const Text('选择该角色执行时固定注入的本地 Skill'),
            items: skillItems,
            selectedValues: _selectedSkills,
            emptyText: '暂无可用的本地技能',
            onChanged: (next) => setState(() => _selectedSkills = next),
          ),
        ],
        if (widget.gov.integrations.any((i) => i.isMcp)) ...[
          const SizedBox(height: 10),
          Text(
            '授权 MCP Server（默认不授权，按需勾选）',
            style: theme.typography.body.xs.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          for (final srv in widget.gov.integrations.where((i) => i.isMcp))
            SaCheckbox(
              key: Key('shell.roles.mcp.${srv.id}'),
              labelWidget: Text(
                '${srv.name.isEmpty ? srv.id : srv.name} (${srv.id} · ${srv.accessMode == 'read_write' ? '读写' : '只读'})',
                style: theme.typography.body.xs,
              ),
              value: _selectedMcpServers.contains(srv.id),
              onChanged: (raw) {
                final v = raw ?? false;
                setState(() {
                  if (v) {
                    _selectedMcpServers.add(srv.id);
                  } else {
                    _selectedMcpServers.remove(srv.id);
                  }
                });
              },
            ),
        ],
        if (_collaboration != 'solo' ||
            _selectedWorkers.isNotEmpty ||
            _workersFallbackController.text.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: SaCheckbox(
                  key: const Key('shell.roles.leadFirstSwitch'),
                  labelWidget: const Text('优先由角色回答执行器提问'),
                  descriptionWidget: const Text(
                    '执行器遇到上下文内可解答的问题时，先由该角色自动解惑，减少打扰',
                  ),
                  value: _leadFirstAnswer,
                  onChanged: (raw) {
                    final v = raw ?? false;
                    setState(() {
                      _leadFirstAnswer = v;
                      _leadFirstCustomized = true;
                    });
                  },
                ),
              ),
              if (_leadFirstAnswer) ...[
                const SizedBox(width: 10),
                SizedBox(
                  width: 170,
                  child: SaSelect<int>(
                    key: const Key('shell.roles.maxLeadAnswersSelect'),
                    labelWidget: const Text('最大自答次数'),
                    placeholder: '选择上限',
                    options: [
                      for (final entry in (_maxLeadAnswersOptions).entries)
                        SaSelectOption<int>(
                          value: entry.value,
                          label: entry.key,
                        ),
                    ],
                    value:
                        _maxLeadAnswersOptions.containsValue(
                          _maxLeadAnswersChoice,
                        )
                        ? _maxLeadAnswersChoice
                        : -1,
                    onChangedNullable: (v) {
                      if (v != null) {
                        setState(() => _maxLeadAnswersChoice = v);
                      }
                    },
                  ),
                ),
              ],
            ],
          ),
        ],
        const SizedBox(height: 10),
        SaTextField(
          key: const Key('shell.roles.promptField'),
          controller: _promptController,
          labelWidget: const Text('角色职责说明'),
          hint: '描述该角色的职责范围、工作方式与汇报要求…',
          maxLines: 3,
        ),
        const SizedBox(height: 8),
        FocusableInteractiveControl(
          key: const Key('shell.roles.advancedToggle'),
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
                    _advancedModelCustomized
                        ? '高级设置：调度模型（$_providerName / ${_customModelMode ? _customModelController.text.trim() : _modelId}${_thinkingLevel != kDefaultThinkingSentinel ? ' · ${thinkingLevelLabel(_thinkingLevel)}' : ''}）'
                        : '高级设置：调度模型（跟随执行器：$_providerName / $_modelId${_thinkingLevel != kDefaultThinkingSentinel ? ' · ${thinkingLevelLabel(_thinkingLevel)}' : ''}）',
                    maxLines: 1,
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
                    child: SaSelect<String>(
                      key: const Key('shell.roles.providerNameSelect'),
                      labelWidget: const Text('模型服务商'),
                      placeholder: '选择服务商',
                      options: [
                        for (final entry in (providerItems).entries)
                          SaSelectOption<String>(
                            value: entry.value,
                            label: entry.key,
                          ),
                      ],
                      value: _providerName,
                      onChangedNullable: _onProviderChanged,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SaSelect<String>(
                      key: const Key('shell.roles.modelIdSelect'),
                      labelWidget: const Text('使用模型'),
                      placeholder: '选择模型',
                      options: [
                        for (final entry in (modelItems).entries)
                          SaSelectOption<String>(
                            value: entry.value,
                            label: entry.key,
                          ),
                      ],
                      value: _customModelMode ? _customModelSentinel : _modelId,
                      onChangedNullable: (v) {
                        if (v == null) return;
                        setState(() {
                          _advancedModelCustomized = true;
                          if (v == _customModelSentinel) {
                            _customModelMode = true;
                            if (_customModelController.text.isEmpty) {
                              _customModelController.text = _modelId;
                            }
                          } else {
                            _customModelMode = false;
                            _modelId = v;
                            _customModelController.text = v;
                          }
                        });
                      },
                    ),
                  ),
                ],
              ),
              if (_customModelMode) ...[
                const SizedBox(height: 8),
                SaTextField(
                  key: const Key('shell.roles.modelIdField'),
                  controller: _customModelController,
                  onChanged: (_) => _advancedModelCustomized = true,
                  labelWidget: const Text('自定义模型标识'),
                  hint: '输入完整模型名称',
                ),
              ],
              const SizedBox(height: 8),
              SaSelect<String>(
                key: const Key('shell.roles.thinkingSelect'),
                labelWidget: const Text('思考强度'),
                placeholder: '选择思考强度',
                options: [
                  for (final entry in (thinkingLevelSelectItems(
                    allowedLevels: kAllThinkingLevels,
                    currentValue: _thinkingLevel == kDefaultThinkingSentinel
                        ? null
                        : _thinkingLevel,
                  )).entries)
                    SaSelectOption<String>(
                      value: entry.value,
                      label: entry.key,
                    ),
                ],
                value: _thinkingLevel,
                onChangedNullable: (v) {
                  if (v != null) {
                    setState(() => _thinkingLevel = v);
                  }
                },
              ),
            ],
          ),
        ),
        if (_formError != null || widget.gov.saveError != null) ...[
          const SizedBox(height: 10),
          FormErrorBanner(
            message: _formError ?? widget.gov.saveError!,
            messageKey: const Key('shell.roles.formError'),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            SaButton.custom(
              key: const Key('shell.roles.saveButton'),
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              leading: widget.gov.isSaving
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: SaSpinner(size: SaSpinnerSize.sm),
                    )
                  : null,
              onPressed: widget.gov.isSaving ? null : _save,
              child: Text(widget.gov.isSaving ? '保存中…' : '保存并应用'),
            ),
            const SizedBox(width: 8),
            SaButton.custom(
              key: const Key('shell.roles.cancelButton'),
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
        key: const Key('shell.roles.editorCard'),
        child: formContent,
      );
    }
    return SaCard(
      padding: EdgeInsets.zero,
      key: const Key('shell.roles.editorCard'),
      child: Padding(padding: const EdgeInsets.all(14), child: formContent),
    );
  }
}

class _RoleFormSnapshot {
  final String name;
  final String avatar;
  final String prompt;
  final String collaboration;
  final String providerName;
  final String providerKind;
  final String modelId;
  final String thinkingLevel;
  final Set<String> workers;
  final Set<String> skills;
  final Set<String> mcpServers;
  final int maxReworkChoice;
  final bool leadFirstAnswer;
  final int maxLeadAnswersChoice;

  const _RoleFormSnapshot({
    required this.name,
    required this.avatar,
    required this.prompt,
    required this.collaboration,
    required this.providerName,
    required this.providerKind,
    required this.modelId,
    required this.thinkingLevel,
    required this.workers,
    required this.skills,
    required this.mcpServers,
    required this.maxReworkChoice,
    required this.leadFirstAnswer,
    required this.maxLeadAnswersChoice,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _RoleFormSnapshot &&
          name == other.name &&
          avatar == other.avatar &&
          prompt == other.prompt &&
          collaboration == other.collaboration &&
          providerName == other.providerName &&
          providerKind == other.providerKind &&
          modelId == other.modelId &&
          thinkingLevel == other.thinkingLevel &&
          setEquals(workers, other.workers) &&
          setEquals(skills, other.skills) &&
          setEquals(mcpServers, other.mcpServers) &&
          maxReworkChoice == other.maxReworkChoice &&
          leadFirstAnswer == other.leadFirstAnswer &&
          maxLeadAnswersChoice == other.maxLeadAnswersChoice;

  @override
  int get hashCode => Object.hash(
    name,
    avatar,
    prompt,
    collaboration,
    providerName,
    providerKind,
    modelId,
    thinkingLevel,
    Object.hashAllUnordered(workers),
    Object.hashAllUnordered(skills),
    Object.hashAllUnordered(mcpServers),
    maxReworkChoice,
    leadFirstAnswer,
    maxLeadAnswersChoice,
  );
}
