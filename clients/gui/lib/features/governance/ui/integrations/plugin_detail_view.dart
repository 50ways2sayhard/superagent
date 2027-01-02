import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/person_source_avatar.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../executors/executor_editor_card.dart';
import '../shared/governance_detail_chrome.dart';
import '../shared/governance_detail_lifecycle.dart';
import '../shared/plan_selector_field.dart';
import 'mcp_form_helpers.dart';
import 'plugin_editor_section.dart';
import 'plugin_entry_model.dart';
import 'watches_summary_card.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

class _DetailKvRow {
  final TextEditingController keyCtrl;
  final TextEditingController valueCtrl;

  _DetailKvRow({String key = '', String value = ''})
    : keyCtrl = TextEditingController(text: key),
      valueCtrl = TextEditingController(text: value);

  void dispose() {
    keyCtrl.dispose();
    valueCtrl.dispose();
  }
}

/// Paseo-inspired single-plugin detail view with header `...` maintenance menu,
/// clean on/off switch, contextual attention banner, auth status, webhook URL,
/// and inline schema-driven settings.
class PluginDetailView extends StatefulWidget {
  final PluginListEntry entry;
  final bool isAdmin;
  final bool isBusy;
  final int? saveSuccessNonce;
  final int? saveErrorNonce;
  final String? lastSaveAction;
  final String? lastSaveTargetId;
  final String? saveError;
  final String? saveErrorAction;
  final VoidCallback? onClearSaveError;
  final String? testingIntegrationId;
  final IntegrationTestResultView? lastTestResult;
  final bool enableAfterSave;
  final ScrollController scrollController;
  final List<ExternalWatchView> watches;
  final VoidCallback onBack;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onTest;
  final VoidCallback? onSetup;
  final VoidCallback? onUpdate;
  final VoidCallback? onReload;
  final VoidCallback? onViewLogs;
  final VoidCallback onRemove;
  final VoidCallback onLogin;
  final VoidCallback onLogout;
  final VoidCallback onRecheck;
  final void Function(IntegrationView integration, List<String> clearSecrets)
  onSave;

  const PluginDetailView({
    super.key,
    required this.entry,
    required this.isAdmin,
    required this.isBusy,
    this.saveSuccessNonce,
    this.saveErrorNonce,
    this.lastSaveAction,
    this.lastSaveTargetId,
    this.saveError,
    this.saveErrorAction,
    this.onClearSaveError,
    this.testingIntegrationId,
    this.lastTestResult,
    this.enableAfterSave = false,
    required this.scrollController,
    required this.watches,
    required this.onBack,
    required this.onToggleEnabled,
    required this.onTest,
    this.onSetup,
    this.onUpdate,
    this.onReload,
    this.onViewLogs,
    required this.onRemove,
    required this.onLogin,
    required this.onLogout,
    required this.onRecheck,
    required this.onSave,
  });

  @override
  State<PluginDetailView> createState() => _PluginDetailViewState();
}

class _PluginDetailViewState extends State<PluginDetailView> {
  final _commandCtrl = TextEditingController();
  final _argsCtrl = TextEditingController();
  final _rawConfigJsonCtrl = TextEditingController(text: '{}');
  final _allowedSendersCtrl = TextEditingController();
  final _actorLoginCtrl = TextEditingController();

  final Map<String, TextEditingController> _schemaTextCtrls = {};
  final Map<String, bool> _schemaBoolVals = {};
  final Map<String, String> _schemaEnumVals = {};
  final Map<String, List<_DetailKvRow>> _schemaKvRows = {};
  final Set<String> _clearedSecrets = {};

  String _defaultTargetKind = 'watches_only';
  int? _targetPlanId;
  bool _advancedOpen = false;
  bool _testedHere = false;
  String? _formError;
  late _PluginFormSnapshot _baselineSnapshot;
  final GovernanceDetailSaveTracker _saveTracker = GovernanceDetailSaveTracker(
    expectedAction: 'integration.save',
  );
  late final GovernanceDetailDirtyGuard _dirtyGuard =
      GovernanceDetailDirtyGuard(
        isDirty: () => _isDirty,
        leaveTitle: '放弃未保存的插件设置？',
        leaveDescription: '当前插件有尚未保存的更改，离开后将丢失。',
        backDescription: '当前插件有尚未保存的更改，返回列表后将丢失。',
      );

  @override
  void initState() {
    super.initState();
    _loadFromEntry(widget.entry);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dirtyGuard.attach(context);
  }

  String get _saveTargetId => widget.entry.config?.id ?? widget.entry.id;

  @override
  void didUpdateWidget(covariant PluginDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final entryChanged =
        oldWidget.entry.id != widget.entry.id ||
        oldWidget.entry.manifest?.id != widget.entry.manifest?.id ||
        (oldWidget.entry.config == null) != (widget.entry.config == null);
    if (entryChanged) {
      _testedHere = false;
      _saveTracker.reset();
      _formError = null;
      _loadFromEntry(widget.entry);
      return;
    }
    final outcome = _saveTracker.handleUpdate(
      saveSuccessNonce: widget.saveSuccessNonce,
      saveErrorNonce: widget.saveErrorNonce,
      lastSaveAction: widget.lastSaveAction,
      lastSaveTargetId: widget.lastSaveTargetId,
      fallbackPayloadChanged:
          oldWidget.entry.config?.settings != widget.entry.config?.settings ||
          oldWidget.entry.config?.secretStatus !=
              widget.entry.config?.secretStatus,
      wasBusy: oldWidget.isBusy,
      isBusy: widget.isBusy,
      previousSaveError: oldWidget.saveError,
      saveError: widget.saveError,
    );
    if (outcome == GovernanceSaveUpdateOutcome.reload) {
      _formError = null;
      _loadFromEntry(widget.entry);
    }
  }

  @override
  void dispose() {
    _dirtyGuard.dispose();
    _commandCtrl.dispose();
    _argsCtrl.dispose();
    _rawConfigJsonCtrl.dispose();
    _allowedSendersCtrl.dispose();
    _actorLoginCtrl.dispose();
    _disposeSchemaControls();
    super.dispose();
  }

  void _disposeSchemaControls() {
    for (final c in _schemaTextCtrls.values) {
      c.dispose();
    }
    _schemaTextCtrls.clear();
    for (final rows in _schemaKvRows.values) {
      for (final r in rows) {
        r.dispose();
      }
    }
    _schemaKvRows.clear();
    _schemaBoolVals.clear();
    _schemaEnumVals.clear();
    _clearedSecrets.clear();
  }

  void _loadFromEntry(PluginListEntry entry) {
    _disposeSchemaControls();
    final cfg = entry.config;
    final manifest = entry.manifest;
    final settings = cfg?.settings ?? const <String, dynamic>{};

    _commandCtrl.text =
        (settings['command'] as String?) ?? manifest?.command ?? '';
    final rawArgs = settings['args'] is List<dynamic>
        ? (settings['args'] as List<dynamic>).map((e) => e.toString()).toList()
        : (manifest?.args ?? const <String>[]);
    _argsCtrl.text = formatExecutorArgs(rawArgs);

    final cfgMap = settings['config'] is Map<String, dynamic>
        ? settings['config'] as Map<String, dynamic>
        : const <String, dynamic>{};
    _rawConfigJsonCtrl.text = const JsonEncoder.withIndent('  ')
        .convert(cfgMap);

    final policy = settings['policy'] is Map<String, dynamic>
        ? settings['policy'] as Map<String, dynamic>
        : null;
    final senders = policy?['allowedSenders'] as List<dynamic>? ?? const [];
    _allowedSendersCtrl.text = senders.map((e) => e.toString()).join(', ');
    _actorLoginCtrl.text = (policy?['actorLogin'] as String?) ?? '';

    final dt = policy?['defaultTarget'] is Map<String, dynamic>
        ? policy!['defaultTarget'] as Map<String, dynamic>
        : null;
    _defaultTargetKind = (dt?['kind'] as String?) ?? 'watches_only';
    final pid = dt?['planId'];
    _targetPlanId = pid is num ? pid.toInt() : null;

    if (manifest != null) {
      for (final field in manifest.configSchema) {
        final existingVal = cfgMap[field.key];
        final value = existingVal ?? field.defaultValue;
        if (field.type == 'boolean') {
          _schemaBoolVals[field.key] = value == true;
        } else if (field.type == 'enum') {
          final fallback = field.options.isNotEmpty
              ? field.options.first.value
              : '';
          _schemaEnumVals[field.key] = value?.toString() ?? fallback;
        } else if (field.type == 'kv') {
          final rows = <_DetailKvRow>[];
          if (value is Map<String, dynamic>) {
            for (final kv in value.entries) {
              rows.add(
                _DetailKvRow(key: kv.key, value: kv.value?.toString() ?? ''),
              );
            }
          }
          _schemaKvRows[field.key] = rows;
        } else if (field.type == 'string_list') {
          final text = value is List<dynamic>
              ? value.map((e) => e.toString()).join(', ')
              : (value?.toString() ?? '');
          _schemaTextCtrls[field.key] = TextEditingController(text: text);
        } else if (field.type == 'secret') {
          _schemaTextCtrls[field.key] = TextEditingController();
        } else {
          _schemaTextCtrls[field.key] = TextEditingController(
            text: value?.toString() ?? '',
          );
        }
      }
      final referencedKeys = <String>{};
      for (final field in manifest.configSchema) {
        if (field.visibleWhen != null) {
          referencedKeys.addAll(field.visibleWhen!.conditions.keys);
        }
        if (field.requiredWhen != null) {
          referencedKeys.addAll(field.requiredWhen!.conditions.keys);
        }
      }
      for (final refKey in referencedKeys) {
        _schemaTextCtrls[refKey]?.addListener(_handlePredicateSourceChanged);
      }
    }
    _baselineSnapshot = _currentSnapshot();
  }

  void _handlePredicateSourceChanged() {
    if (!mounted) return;
    setState(() => _formError = null);
  }

  Map<String, Object?> _currentSchemaValues(
    List<PluginConfigFieldView> schema,
  ) {
    final values = <String, Object?>{};
    for (final field in schema) {
      switch (field.type) {
        case 'boolean':
          values[field.key] =
              _schemaBoolVals[field.key] ?? (field.defaultValue == true);
        case 'enum':
          values[field.key] =
              _schemaEnumVals[field.key] ?? field.defaultValue?.toString();
        case 'number':
          final raw = _schemaTextCtrls[field.key]?.text.trim() ?? '';
          values[field.key] = raw.isEmpty ? null : num.tryParse(raw);
        case 'string_list':
          values[field.key] = splitIntegrationList(
            _schemaTextCtrls[field.key]?.text ?? '',
          );
        case 'kv':
          final map = <String, String>{};
          for (final row
              in _schemaKvRows[field.key] ?? const <_DetailKvRow>[]) {
            final k = row.keyCtrl.text.trim();
            if (k.isNotEmpty) map[k] = row.valueCtrl.text;
          }
          values[field.key] = map;
        default:
          final raw = _schemaTextCtrls[field.key]?.text.trim() ?? '';
          values[field.key] = raw.isEmpty ? null : raw;
      }
    }
    return values;
  }

  _PluginFormSnapshot _currentSnapshot() {
    final schemaText = <String, String>{
      for (final e in _schemaTextCtrls.entries) e.key: e.value.text.trim(),
    };
    final schemaKv = <String, List<(String, String)>>{
      for (final e in _schemaKvRows.entries)
        e.key: [
          for (final r in e.value) (r.keyCtrl.text.trim(), r.valueCtrl.text),
        ],
    };
    return _PluginFormSnapshot(
      command: _commandCtrl.text.trim(),
      args: parseExecutorArgs(_argsCtrl.text),
      rawConfigJson: _rawConfigJsonCtrl.text.trim(),
      allowedSenders: splitIntegrationList(_allowedSendersCtrl.text),
      actorLogin: _actorLoginCtrl.text.trim(),
      defaultTargetKind: _defaultTargetKind,
      targetPlanId: _defaultTargetKind == 'plan' ? _targetPlanId : null,
      schemaText: schemaText,
      schemaBool: Map<String, bool>.from(_schemaBoolVals),
      schemaEnum: Map<String, String>.from(_schemaEnumVals),
      schemaKv: schemaKv,
      clearedSecrets: _clearedSecrets.toSet(),
    );
  }

  bool get _isDirty => _currentSnapshot() != _baselineSnapshot;

  Future<void> _handleBack() =>
      _dirtyGuard.handleBack(context, onBack: widget.onBack);

  void _handleSave() {
    final entry = widget.entry;
    final manifest = entry.manifest;
    final existing = entry.config;
    final prevSettings = existing?.settings ?? const <String, dynamic>{};
    final settings = Map<String, dynamic>.from(prevSettings);
    final clearSecrets = <String>{};

    final cmd = manifest != null
        ? ((prevSettings['command'] as String?)?.trim().isNotEmpty == true
              ? (prevSettings['command'] as String).trim()
              : manifest.command)
        : _commandCtrl.text.trim();
    if (cmd.isEmpty) {
      setState(() => _formError = '请填写启动命令');
      return;
    }
    settings['command'] = cmd;

    if (manifest != null) {
      if (prevSettings['args'] == null && manifest.args.isNotEmpty) {
        settings['args'] = manifest.args;
      }
      if (prevSettings['env'] == null && manifest.env.isNotEmpty) {
        settings['env'] = manifest.env;
      }
      if (prevSettings['display'] == null && manifest.display != null) {
        settings['display'] = {
          if (manifest.display!.label != null) 'label': manifest.display!.label,
          if (manifest.display!.avatar != null)
            'avatar': manifest.display!.avatar,
          if (manifest.display!.accentColor != null)
            'accentColor': manifest.display!.accentColor,
        };
      }
    } else {
      final parsedArgs = parseExecutorArgs(_argsCtrl.text);
      if (parsedArgs.isNotEmpty) {
        settings['args'] = parsedArgs;
      } else {
        settings.remove('args');
      }
    }

    if (manifest != null && manifest.configSchema.isNotEmpty) {
      final prevConfig = prevSettings['config'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(
              prevSettings['config'] as Map<String, dynamic>,
            )
          : <String, dynamic>{};
      final nextSecrets = prevSettings['secrets'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(
              prevSettings['secrets'] as Map<String, dynamic>,
            )
          : <String, dynamic>{};

      final liveValues = _currentSchemaValues(manifest.configSchema);

      for (final field in manifest.configSchema) {
        if (!field.isVisibleFor(liveValues)) {
          // Preserve existing saved values in prevConfig / secretStatus for hidden fields.
          continue;
        }
        final effectiveRequired = field.isRequiredFor(liveValues);
        if (field.type == 'secret') {
          final incoming = _schemaTextCtrls[field.key]?.text.trim() ?? '';
          final saved = existing?.secretStatus['secrets.${field.key}'];
          final clearing =
              _clearedSecrets.contains(field.key) && incoming.isEmpty;
          if (clearing && effectiveRequired) {
            setState(() => _formError = '请填写必填项：${field.label}');
            return;
          }
          if (clearing) {
            clearSecrets.add('secrets.${field.key}');
            nextSecrets.remove(field.key);
          } else if (incoming.isNotEmpty) {
            nextSecrets[field.key] = incoming;
          } else if (effectiveRequired && saved?.configured != true) {
            setState(() => _formError = '请填写必填项：${field.label}');
            return;
          } else {
            nextSecrets.remove(field.key);
          }
          continue;
        }
        if (field.type == 'boolean') {
          prevConfig[field.key] = _schemaBoolVals[field.key] ?? false;
        } else if (field.type == 'enum') {
          final val = _schemaEnumVals[field.key] ?? '';
          if (val.isEmpty && effectiveRequired) {
            setState(() => _formError = '请填写必填项：${field.label}');
            return;
          }
          prevConfig[field.key] = val;
        } else if (field.type == 'number') {
          final raw = _schemaTextCtrls[field.key]?.text.trim() ?? '';
          if (raw.isEmpty) {
            if (effectiveRequired) {
              setState(() => _formError = '请填写必填项：${field.label}');
              return;
            }
            prevConfig.remove(field.key);
          } else {
            final numVal = num.tryParse(raw);
            if (numVal == null) {
              setState(() => _formError = '${field.label} 必须是数字');
              return;
            }
            prevConfig[field.key] = numVal;
          }
        } else if (field.type == 'string_list') {
          final list = splitIntegrationList(
            _schemaTextCtrls[field.key]?.text ?? '',
          );
          if (list.isEmpty) {
            if (effectiveRequired) {
              setState(() => _formError = '请填写必填项：${field.label}');
              return;
            }
            prevConfig.remove(field.key);
          } else {
            prevConfig[field.key] = list;
          }
        } else if (field.type == 'kv') {
          final map = <String, String>{};
          for (final row
              in _schemaKvRows[field.key] ?? const <_DetailKvRow>[]) {
            final k = row.keyCtrl.text.trim();
            if (k.isNotEmpty) map[k] = row.valueCtrl.text;
          }
          if (map.isEmpty) {
            if (effectiveRequired) {
              setState(() => _formError = '请填写必填项：${field.label}');
              return;
            }
            prevConfig.remove(field.key);
          } else {
            prevConfig[field.key] = map;
          }
        } else {
          final raw = _schemaTextCtrls[field.key]?.text.trim() ?? '';
          if (raw.isEmpty) {
            if (effectiveRequired) {
              setState(() => _formError = '请填写必填项：${field.label}');
              return;
            }
            prevConfig.remove(field.key);
          } else {
            prevConfig[field.key] = raw;
          }
        }
      }

      if (prevConfig.isNotEmpty) {
        settings['config'] = prevConfig;
      } else {
        settings.remove('config');
      }
      if (nextSecrets.isNotEmpty) {
        settings['secrets'] = nextSecrets;
      } else {
        settings.remove('secrets');
      }
    } else if (manifest == null) {
      final rawJson = _rawConfigJsonCtrl.text.trim();
      if (rawJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawJson);
          if (decoded is! Map<String, dynamic>) {
            setState(() => _formError = '高级配置 JSON 必须为对象');
            return;
          }
          if (decoded.isNotEmpty) {
            settings['config'] = decoded;
          } else {
            settings.remove('config');
          }
        } catch (e) {
          setState(() => _formError = '配置 JSON 格式有误：$e');
          return;
        }
      }
    }

    final policy = prevSettings['policy'] is Map<String, dynamic>
        ? Map<String, dynamic>.from(
            prevSettings['policy'] as Map<String, dynamic>,
          )
        : <String, dynamic>{};
    final senders = splitIntegrationList(_allowedSendersCtrl.text);
    if (senders.isNotEmpty) {
      policy['allowedSenders'] = senders;
    } else {
      policy.remove('allowedSenders');
    }
    final actorLogin = _actorLoginCtrl.text.trim();
    if (actorLogin.isNotEmpty) {
      policy['actorLogin'] = actorLogin;
    } else {
      policy.remove('actorLogin');
    }
    if (entry.supportsNotices) {
      if (_defaultTargetKind == 'plan') {
        final pid = _targetPlanId;
        if (pid == null || pid <= 0) {
          setState(() => _formError = '请选择有效的目标计划');
          return;
        }
        policy['defaultTarget'] = {'kind': 'plan', 'planId': pid};
      } else {
        policy['defaultTarget'] = {'kind': _defaultTargetKind};
      }
    }
    if (policy.isNotEmpty) {
      settings['policy'] = policy;
    } else {
      settings.remove('policy');
    }

    setState(() {
      _formError = null;
      _saveTracker.beginSave(
        targetId: _saveTargetId,
        successNonce: widget.saveSuccessNonce,
        errorNonce: widget.saveErrorNonce,
      );
    });
    final nextEnabled = widget.enableAfterSave
        ? true
        : (existing?.enabled ?? true);
    final integration = IntegrationView(
      id: existing?.id ?? entry.id,
      kind: 'plugin',
      name: existing?.name.isNotEmpty == true
          ? existing!.name
          : entry.displayName,
      enabled: nextEnabled,
      settings: settings,
      secretStatus: existing?.secretStatus ?? const {},
    );
    widget.onSave(integration, clearSecrets.toList()..sort());
  }

  Widget _buildKvEditor(String key) {
    final rows = _schemaKvRows[key] ?? const <_DetailKvRow>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          Row(
            children: [
              Expanded(
                flex: 4,
                child: Semantics(
                  label: '配置键 ${i + 1}',
                  child: SaTextField(controller: rows[i].keyCtrl, hint: '键'),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 5,
                child: Semantics(
                  label: '配置值 ${i + 1}',
                  child: SaTextField(controller: rows[i].valueCtrl, hint: '值'),
                ),
              ),
              const SizedBox(width: 4),
              AppIconButton(
                semanticLabel: '删除键值行',
                variant: SaButtonVariant.ghost,
                size: SaButtonSize.xs,
                onPress: () {
                  final removed = rows[i];
                  setState(() {
                    _schemaKvRows[key]!.removeAt(i);
                  });
                  WidgetsBinding.instance.addPostFrameCallback(
                    (_) => removed.dispose(),
                  );
                },
                child: const Icon(LucideIcons.x, size: 13),
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: SaButton.custom(
            variant: SaButtonVariant.outline,
            size: SaButtonSize.xs,
            mainAxisSize: MainAxisSize.min,
            onPressed: () => setState(() {
              _schemaKvRows.putIfAbsent(key, () => []).add(_DetailKvRow());
            }),
            leading: const Icon(LucideIcons.plus, size: 12),
            child: const Text('添加一项'),
          ),
        ),
      ],
    );
  }

  Widget _buildSchemaFieldInput(
    PluginConfigFieldView field, {
    required bool effectiveRequired,
  }) {
    final existing = widget.entry.config;
    return PluginSchemaFieldInput(
      field: field,
      effectiveRequired: effectiveRequired,
      textCtrl: _schemaTextCtrls[field.key],
      boolValue: _schemaBoolVals[field.key] ?? false,
      enumValue: _schemaEnumVals[field.key],
      secretStatus: existing?.secretStatus['secrets.${field.key}'],
      secretCleared: _clearedSecrets.contains(field.key),
      onBoolChanged: (v) => setState(() {
        _schemaBoolVals[field.key] = v;
        _formError = null;
      }),
      onEnumChanged: (v) => setState(() {
        _schemaEnumVals[field.key] = v;
        _formError = null;
      }),
      onSecretClearChanged: (v) => setState(() {
        if (v) {
          _clearedSecrets.add(field.key);
        } else {
          _clearedSecrets.remove(field.key);
        }
        _formError = null;
      }),
      kvEditor: field.type == 'kv' ? _buildKvEditor(field.key) : null,
    );
  }

  Widget _buildSchemaField(
    PluginConfigFieldView field, {
    required bool effectiveRequired,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _buildSchemaFieldInput(
        field,
        effectiveRequired: effectiveRequired,
      ),
    );
  }

  Widget _buildPromotedSchemaField(PluginConfigFieldView field) {
    final tokens = context.visualTokens;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        key: Key('shell.plugins.detail.promoted.${field.key}'),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: tokens.borderFocus, width: 2)),
        ),
        padding: const EdgeInsets.only(left: 12),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.canvas,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: _buildSchemaFieldInput(field, effectiveRequired: true),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final entry = widget.entry;
    final manifest = entry.manifest;
    final config = entry.config;
    final status = config?.status;
    final cfgId = config?.id ?? entry.id;
    final vault = status?.vault;
    final vaultLabel = vault?.accountLabel ?? vault?.accountId;
    final webhookUrl = status?.webhookUrl;
    final isTesting =
        config != null && widget.testingIntegrationId == config.id;
    final testRes = _testedHere ? widget.lastTestResult : null;

    final allSchema = manifest?.configSchema ?? const <PluginConfigFieldView>[];
    final liveValues = _currentSchemaValues(allSchema);
    final basicSchema = <PluginConfigFieldView>[];
    final promotedFields = <PluginConfigFieldView>[];
    final advancedSchema = <PluginConfigFieldView>[];
    for (final field in allSchema) {
      if (!field.isVisibleFor(liveValues)) continue;
      if (field.section != 'advanced') {
        basicSchema.add(field);
      } else if (field.requiredWhen != null &&
          field.requiredWhen!.matches(liveValues)) {
        promotedFields.add(field);
      } else {
        advancedSchema.add(field);
      }
    }
    final basicKeySet = {for (final f in basicSchema) f.key};
    final promotedAfterKey = <String, List<PluginConfigFieldView>>{};
    final trailingPromoted = <PluginConfigFieldView>[];
    for (final field in promotedFields) {
      String? anchorKey;
      for (final condKey in field.requiredWhen!.conditions.keys) {
        if (basicKeySet.contains(condKey)) {
          anchorKey = condKey;
          break;
        }
      }
      if (anchorKey != null) {
        promotedAfterKey.putIfAbsent(anchorKey, () => []).add(field);
      } else {
        trailingPromoted.add(field);
      }
    }

    final showSetupBanner =
        (status?.state == 'setup_required' && status?.circuitOpen != true) ||
        (!entry.isEnabled && (manifest?.missingPrerequisiteCount ?? 0) > 0);
    final showAuthBanner =
        entry.isEnabled &&
        status?.state == 'auth_required' &&
        status?.circuitOpen != true;
    final showCircuitBanner = entry.isEnabled && status?.circuitOpen == true;
    final showErrorBanner =
        entry.isEnabled &&
        status?.state == 'error' &&
        status?.circuitOpen != true;

    return StageScrollBody(
      key: Key('shell.plugins.detail.${entry.id}'),
      controller: widget.scrollController,
      children: [
        // Top bar: Back + Overflow menu
        GovernanceDetailTopBar(
          backButtonKey: const Key('shell.plugins.detail.back'),
          backLabel: '插件',
          onBack: _handleBack,
          showMoreMenu: widget.isAdmin,
          moreMenuKey: const Key('shell.plugins.detail.moreMenu'),
          menuActions: [
            if (config != null)
              GovernanceDetailMenuAction(
                key: const Key('shell.plugins.detail.test'),
                icon: LucideIcons.plug,
                label: '测试连接',
                onPress: () {
                  setState(() => _testedHere = true);
                  widget.onTest();
                },
              ),
            if (widget.onSetup != null && manifest != null)
              GovernanceDetailMenuAction(
                key: Key('shell.plugins.setup.${manifest.id}'),
                icon: LucideIcons.wrench,
                label: '修复环境',
                onPress: widget.onSetup,
              ),
            if (widget.onUpdate != null && manifest != null && !entry.isLink)
              GovernanceDetailMenuAction(
                key: Key('shell.plugins.update.${manifest.id}'),
                icon: LucideIcons.arrowUpCircle,
                label: '更新插件',
                onPress: widget.onUpdate,
              ),
            if (widget.onReload != null && manifest != null)
              GovernanceDetailMenuAction(
                key: Key('shell.plugins.reload.${manifest.id}'),
                icon: LucideIcons.refreshCw,
                label: '重新加载',
                onPress: widget.onReload,
              ),
            if (widget.onViewLogs != null && manifest != null)
              GovernanceDetailMenuAction(
                key: Key('shell.plugins.logs.${manifest.id}'),
                icon: LucideIcons.scrollText,
                label: '查看日志',
                onPress: widget.onViewLogs,
              ),
            GovernanceDetailMenuAction(
              key: Key('shell.plugins.remove.${manifest?.id ?? entry.id}'),
              destructive: true,
              icon: LucideIcons.trash2,
              label: manifest != null ? '卸载插件' : '删除插件',
              onPress: widget.onRemove,
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Hero card
        GovernanceDetailHeroCard(
          leading: SourceAvatarBadge(
            source: entry.sourceHint,
            avatar: entry.displayMeta?.avatar,
            accentColorHex: entry.displayMeta?.accentColor,
            size: 44,
            useNeutralTone: !entry.isEnabled,
            shape: BoxShape.rectangle,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          ),
          active: entry.isEnabled,
          switchKey: const Key('shell.plugins.detail.toggle'),
          switchLabel: '启用 ${entry.displayName}',
          onSwitchChanged: widget.isAdmin && !widget.isBusy
              ? widget.onToggleEnabled
              : null,
          body: [
            SemanticHeading(
              level: 2,
              child: Text(
                entry.displayName,
                style: theme.typography.body.md.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.textPrimary,
                ),
              ),
            ),
            if (entry.version != null || entry.isLink) ...[
              const SizedBox(height: 2),
              Text(
                [
                  if (entry.version != null) entry.version!,
                  if (entry.isLink) '开发链接',
                ].join(' · '),
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textTertiary,
                ),
              ),
            ],
            if (entry.description != null) ...[
              const SizedBox(height: 6),
              Text(
                entry.description!,
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textSecondary,
                ),
              ),
            ],
          ],
        ),

        // Inline save error banner directly below hero card
        if (widget.saveError != null && widget.saveError!.isNotEmpty) ...[
          const SizedBox(height: 12),
          GovernanceDetailSaveErrorBanner(
            bannerKey: const Key('shell.plugins.detail.saveErrorBanner'),
            message: widget.saveError!,
            isAdmin: widget.isAdmin,
            saveErrorAction: widget.saveErrorAction,
            retryActions: {
              'integration.save': _handleSave,
              'integration.sync': widget.onRecheck,
            },
            retryDisabled: widget.isBusy,
            retryKey: const Key('shell.plugins.detail.saveError.retry'),
            onDismiss: widget.onClearSaveError,
            dismissKey: const Key('shell.plugins.detail.saveError.dismiss'),
          ),
        ],

        // Contextual attention banner (only when needed)
        if (manifest?.compatibilityError != null) ...[
          const SizedBox(height: 12),
          _AttentionBanner(
            color: tokens.dangerText,
            bg: tokens.dangerSurface,
            message: '当前版本不兼容：${manifest!.compatibilityError!}',
            actions: const [],
          ),
        ] else if (showCircuitBanner) ...[
          const SizedBox(height: 12),
          _AttentionBanner(
            color: tokens.dangerText,
            bg: tokens.dangerSurface,
            message: '插件因高频异常已自动暂停，排查后可重新连接。',
            actions: [
              if (widget.isAdmin)
                SaButton.custom(
                  key: Key('shell.integrations.recheck.$cfgId'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.isBusy ? null : widget.onRecheck,
                  child: const Text('重新连接'),
                ),
            ],
          ),
        ] else if (showSetupBanner) ...[
          const SizedBox(height: 12),
          _AttentionBanner(
            color: tokens.statusWarning,
            bg: tokens.statusWarningSurface,
            message:
                status?.lastError ??
                '缺少 ${manifest?.missingPrerequisiteCount ?? 0} 项运行依赖，请先完成环境准备。',
            commandHint: status?.remediation?.installCommand,
            actions: [
              if (widget.isAdmin && widget.onSetup != null)
                SaButton.custom(
                  key: Key('shell.integrations.fixSetup.$cfgId'),
                  variant: SaButtonVariant.primary,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.isBusy ? null : widget.onSetup,
                  child: const Text('修复环境'),
                ),
              if (widget.isAdmin && widget.onViewLogs != null)
                SaButton.custom(
                  key: Key('shell.integrations.viewLogs.$cfgId'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.isBusy ? null : widget.onViewLogs,
                  child: const Text('查看日志'),
                ),
              if (widget.isAdmin && config != null)
                SaButton.custom(
                  key: Key('shell.integrations.recheck.$cfgId'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.isBusy ? null : widget.onRecheck,
                  child: const Text('重新检测'),
                ),
            ],
          ),
        ] else if (showAuthBanner) ...[
          const SizedBox(height: 12),
          _AttentionBanner(
            color: tokens.statusWarning,
            bg: tokens.statusWarningSurface,
            message: status?.lastError ?? '需要完成账号登录后才能正常使用。',
            commandHint: status?.remediation?.loginCommand,
            actions: [
              if (widget.isAdmin && config != null)
                SaButton.custom(
                  key: Key('shell.integrations.login.$cfgId'),
                  variant: SaButtonVariant.primary,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.isBusy ? null : widget.onLogin,
                  child: const Text('去登录'),
                ),
              if (widget.isAdmin && config != null)
                SaButton.custom(
                  key: Key('shell.integrations.recheck.$cfgId'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.isBusy ? null : widget.onRecheck,
                  child: const Text('重新检测'),
                ),
            ],
          ),
        ] else if (showErrorBanner) ...[
          const SizedBox(height: 12),
          _AttentionBanner(
            color: tokens.dangerText,
            bg: tokens.dangerSurface,
            message: status?.lastError ?? '插件连接异常。',
            actions: [
              if (widget.isAdmin)
                SaButton.custom(
                  key: Key('shell.integrations.recheck.$cfgId'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: widget.isBusy ? null : widget.onRecheck,
                  child: const Text('重新连接'),
                ),
            ],
          ),
        ],

        // Account / Authorization card
        ...(() {
          final rawCfg = config?.settings['config'];
          final isWebhookOnly =
              rawCfg is Map<String, dynamic> &&
              rawCfg['authMode'] == 'webhook_only';
          final hasVault = vault != null && vault.configured;
          if (config == null ||
              (isWebhookOnly && !hasVault) ||
              (!entry.supportsAuth && !hasVault)) {
            return const <Widget>[];
          }
          final connectedExternal =
              !hasVault && entry.isEnabled && status?.state == 'connected';
          final authStatusText = hasVault
              ? (vault.expired
                    ? '授权已过期，请重新登录'
                    : '已登录${vaultLabel != null ? ' · $vaultLabel' : ''}')
              : connectedExternal
              ? (status?.detail?.isNotEmpty == true
                    ? status!.detail!
                    : '已连接（复用本机登录态）')
              : !entry.isEnabled
              ? '开启插件后将自动检测登录态'
              : '尚未授权';
          final authStatusColor = hasVault
              ? (vault.expired ? tokens.statusWarning : tokens.statusSuccess)
              : connectedExternal
              ? tokens.statusSuccess
              : tokens.textSecondary;
          final alreadyAuthorized = hasVault || connectedExternal;
          final isExpired = hasVault && vault.expired;
          return <Widget>[
            const SizedBox(height: 12),
            GovernanceDetailCard(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '账号授权',
                          style: theme.typography.body.sm.copyWith(
                            fontWeight: FontWeight.w600,
                            color: tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          authStatusText,
                          style: theme.typography.body.xs.copyWith(
                            color: authStatusColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (widget.isAdmin) ...[
                    if (hasVault) ...[
                      SaButton.custom(
                        key: Key('shell.integrations.logout.$cfgId'),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: widget.isBusy ? null : widget.onLogout,
                        child: const Text('退出登录'),
                      ),
                      const SizedBox(width: 8),
                    ],
                    if (!showAuthBanner)
                      SaButton.custom(
                        key: Key('shell.integrations.login.$cfgId'),
                        variant: alreadyAuthorized && !isExpired
                            ? SaButtonVariant.outline
                            : SaButtonVariant.primary,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: widget.isBusy ? null : widget.onLogin,
                        child: Text(alreadyAuthorized ? '重新授权' : '登录'),
                      ),
                  ],
                ],
              ),
            ),
          ];
        })(),

        // Webhook callback URL card
        if (webhookUrl != null) ...[
          const SizedBox(height: 12),
          GovernanceDetailCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '回调地址',
                  style: theme.typography.body.sm.copyWith(
                    fontWeight: FontWeight.w600,
                    color: tokens.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.softCard,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          webhookUrl,
                          style: buildMonoTextStyle(
                            base: theme.typography.body.xs,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      AppIconButton(
                        semanticLabel: '复制回调地址',
                        variant: SaButtonVariant.ghost,
                        size: SaButtonSize.xs,
                        onPress: () {
                          Clipboard.setData(ClipboardData(text: webhookUrl));
                          ActionToastScope.maybeOf(context)
                              ?.showInfo('已复制回调地址');
                        },
                        child: const Icon(LucideIcons.copy, size: 13),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],

        // Inline settings card
        const SizedBox(height: 12),
        GovernanceDetailCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '设置',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              if (widget.enableAfterSave)
                const GovernanceDetailInlineCallout(
                  message: '请先填写以下必填项，保存后将自动启用插件。',
                  tone: GovernanceDetailCalloutTone.warning,
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  margin: EdgeInsets.only(bottom: 12),
                ),
              if (_formError != null)
                GovernanceDetailInlineCallout(
                  message: _formError!,
                  margin: const EdgeInsets.only(bottom: 12),
                ),
              if (basicSchema.isNotEmpty || trailingPromoted.isNotEmpty) ...[
                for (final f in basicSchema) ...[
                  _buildSchemaField(
                    f,
                    effectiveRequired: f.isRequiredFor(liveValues),
                  ),
                  for (final promoted
                      in promotedAfterKey[f.key] ??
                          const <PluginConfigFieldView>[])
                    _buildPromotedSchemaField(promoted),
                ],
                for (final promoted in trailingPromoted)
                  _buildPromotedSchemaField(promoted),
              ] else if (manifest == null) ...[
                SaTextField(
                  controller: _commandCtrl,
                  labelWidget: const Text('启动命令'),
                ),
                const SizedBox(height: 10),
                SaTextField(
                  controller: _argsCtrl,
                  labelWidget: const Text('参数'),
                ),
                const SizedBox(height: 10),
                SaTextField(
                  controller: _rawConfigJsonCtrl,
                  labelWidget: const Text('配置 (JSON)'),
                  maxLines: 4,
                ),
              ] else
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    '无需额外基础配置，开启开关即可使用。',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ),

              // Collapsible advanced settings
              const AppDivider(),
              const SizedBox(height: 4),
              FocusableInteractiveControl(
                key: const Key('shell.plugins.detail.advancedToggle'),
                button: true,
                expanded: _advancedOpen,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                onTap: () => setState(() => _advancedOpen = !_advancedOpen),
                builder: (context, hovered, _) => Container(
                  decoration: BoxDecoration(
                    color: hovered ? tokens.hover : Colors.transparent,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      AnimatedDisclosureChevron(
                        expanded: _advancedOpen,
                        size: 14,
                        color: tokens.textTertiary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '高级设置',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w500,
                          color: tokens.textSecondary,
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
                    for (final f in advancedSchema)
                      _buildSchemaField(
                        f,
                        effectiveRequired: f.isRequiredFor(liveValues),
                      ),
                    if (entry.supportsChannel) ...[
                      SaTextField(
                        controller: _allowedSendersCtrl,
                        labelWidget: const Text('允许发送者（可选）'),
                        hint: '逗号分隔；留空允许全部',
                      ),
                      const SizedBox(height: 10),
                      SaTextField(
                        controller: _actorLoginCtrl,
                        labelWidget: const Text('映射登录名（可选）'),
                        hint: '将外部账号映射到指定用户名',
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (entry.supportsNotices) ...[
                      SaSelect<String>(
                        labelWidget: const Text('默认消息投递目标'),
                        options: [
                          for (final entry in (const {
                            '仅触发监听': 'watches_only',
                            '主会话': 'main',
                            '指定计划': 'plan',
                          }).entries)
                            SaSelectOption<String>(
                              value: entry.value,
                              label: entry.key,
                            ),
                        ],
                        value: _defaultTargetKind,
                        onChangedNullable: (v) {
                          if (v != null) {
                            setState(() => _defaultTargetKind = v);
                          }
                        },
                      ),
                      if (_defaultTargetKind == 'plan') ...[
                        const SizedBox(height: 10),
                        PlanSelectorField(
                          key: const Key('shell.plugins.targetPlanIdField'),
                          value: _targetPlanId,
                          enabled: widget.isAdmin,
                          label: const Text('目标计划'),
                          onChanged: (v) {
                            if (!widget.isAdmin) return;
                            setState(() => _targetPlanId = v);
                          },
                        ),
                      ],
                    ],
                  ],
                ),
              ),

              if (testRes != null) ...[
                const SizedBox(height: 10),
                GovernanceDetailInlineCallout(
                  message: testRes.summary,
                  tone: testRes.ok
                      ? GovernanceDetailCalloutTone.success
                      : GovernanceDetailCalloutTone.danger,
                ),
              ],

              if (widget.isAdmin) ...[
                const SizedBox(height: 14),
                GovernanceDetailActionBar(
                  trailing: [
                    if (config != null)
                      SaButton.custom(
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: widget.isBusy || isTesting
                            ? null
                            : () {
                                setState(() => _testedHere = true);
                                widget.onTest();
                              },
                        child: Text(isTesting ? '测试中…' : '测试连接'),
                      ),
                    SaButton.custom(
                      key: const Key('shell.plugins.detail.save'),
                      variant: SaButtonVariant.primary,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: widget.isBusy ? null : _handleSave,
                      child: Text(
                        widget.isBusy
                            ? '保存中…'
                            : (widget.enableAfterSave ? '保存并启用' : '保存设置'),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),

        if (widget.watches.isNotEmpty) ...[
          const SizedBox(height: 12),
          WatchesSummaryCard(watches: widget.watches, isAdmin: widget.isAdmin),
        ],
      ],
    );
  }
}

class _AttentionBanner extends StatelessWidget {
  final Color color;
  final Color bg;
  final String message;
  final String? commandHint;
  final List<Widget> actions;

  const _AttentionBanner({
    required this.color,
    required this.bg,
    required this.message,
    this.commandHint,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            message,
            style: theme.typography.body.xs.copyWith(
              color: color,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (commandHint != null && commandHint!.isNotEmpty) ...[
            const SizedBox(height: 4),
            SelectableText(
              commandHint!,
              style: buildMonoTextStyle(
                base: theme.typography.body.xs,
                color: color,
              ),
            ),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 6, children: actions),
          ],
        ],
      ),
    );
  }
}

class _PluginFormSnapshot {
  final String command;
  final List<String> args;
  final String rawConfigJson;
  final List<String> allowedSenders;
  final String actorLogin;
  final String defaultTargetKind;
  final int? targetPlanId;
  final Map<String, String> schemaText;
  final Map<String, bool> schemaBool;
  final Map<String, String> schemaEnum;
  final Map<String, List<(String, String)>> schemaKv;
  final Set<String> clearedSecrets;

  const _PluginFormSnapshot({
    required this.command,
    required this.args,
    required this.rawConfigJson,
    required this.allowedSenders,
    required this.actorLogin,
    required this.defaultTargetKind,
    required this.targetPlanId,
    required this.schemaText,
    required this.schemaBool,
    required this.schemaEnum,
    required this.schemaKv,
    required this.clearedSecrets,
  });

  static bool _kvMapEquals(
    Map<String, List<(String, String)>> a,
    Map<String, List<(String, String)>> b,
  ) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key)) return false;
      if (!listEquals(entry.value, b[entry.key])) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _PluginFormSnapshot &&
          command == other.command &&
          listEquals(args, other.args) &&
          rawConfigJson == other.rawConfigJson &&
          listEquals(allowedSenders, other.allowedSenders) &&
          actorLogin == other.actorLogin &&
          defaultTargetKind == other.defaultTargetKind &&
          targetPlanId == other.targetPlanId &&
          mapEquals(schemaText, other.schemaText) &&
          mapEquals(schemaBool, other.schemaBool) &&
          mapEquals(schemaEnum, other.schemaEnum) &&
          _kvMapEquals(schemaKv, other.schemaKv) &&
          setEquals(clearedSecrets, other.clearedSecrets);

  @override
  int get hashCode => Object.hash(
    command,
    Object.hashAll(args),
    rawConfigJson,
    Object.hashAll(allowedSenders),
    actorLogin,
    defaultTargetKind,
    targetPlanId,
    Object.hashAllUnordered(
      schemaText.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAllUnordered(
      schemaBool.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAllUnordered(
      schemaEnum.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAllUnordered(
      schemaKv.entries.map((e) => Object.hash(e.key, Object.hashAll(e.value))),
    ),
    Object.hashAllUnordered(clearedSecrets),
  );
}
