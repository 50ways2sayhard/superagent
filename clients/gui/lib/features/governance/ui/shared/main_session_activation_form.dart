import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/config/model_presets.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../state/governance_bloc.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Inline provider & API key activation form for hot-activating `PiMainSession`
/// without terminal detours.
///
/// Shared between the empty-workbench readiness checklist and [MainSessionStage].
class MainSessionActivationForm extends StatefulWidget {
  final GovernanceState gov;
  final VoidCallback? onActivated;
  final String keyPrefix;

  const MainSessionActivationForm({
    super.key,
    required this.gov,
    this.onActivated,
    this.keyPrefix = 'shell.mainSession',
  });

  @override
  State<MainSessionActivationForm> createState() =>
      _MainSessionActivationFormState();
}

enum _ActivationProviderKind { anthropic, openai, custom }

class _MainSessionActivationFormState extends State<MainSessionActivationForm> {
  final _apiKeyController = TextEditingController();
  final _customProviderController = TextEditingController(text: 'custom');
  final _customBaseUrlController = TextEditingController();
  final _customModelController = TextEditingController();

  _ActivationProviderKind _providerKind = _ActivationProviderKind.anthropic;
  String _selectedModel = '';
  String _customApi = 'openai-completions';
  bool _obscureApiKey = true;
  bool _awaitingActivation = false;
  int? _saveStartNonce;
  int? _saveErrorStartNonce;
  String? _formError;

  @override
  void initState() {
    super.initState();
    _selectedModel = _defaultModelFor(_providerKind);
  }

  void _onGovernanceState(BuildContext context, GovernanceState gov) {
    if (!_awaitingActivation) return;
    final successAdvanced =
        _saveStartNonce != null && gov.saveSuccessNonce != _saveStartNonce;
    if (successAdvanced) {
      if (gov.lastSaveAction == 'main_session.activate') {
        setState(() {
          _awaitingActivation = false;
          _saveStartNonce = null;
          _saveErrorStartNonce = null;
          _formError = null;
        });
        _apiKeyController.clear();
        ActionToastScope.maybeOf(context)?.showInfo('主会话模型已启用');
        widget.onActivated?.call();
        return;
      }
      _saveStartNonce = gov.saveSuccessNonce;
    }
    final errorAdvanced =
        _saveErrorStartNonce != null &&
        gov.saveErrorNonce != _saveErrorStartNonce;
    if (errorAdvanced) {
      if (gov.lastSaveAction == 'main_session.activate') {
        setState(() {
          _awaitingActivation = false;
          _saveStartNonce = null;
          _saveErrorStartNonce = null;
        });
      } else {
        _saveErrorStartNonce = gov.saveErrorNonce;
      }
    }
  }

  @override
  void dispose() {
    _apiKeyController.dispose();
    _customProviderController.dispose();
    _customBaseUrlController.dispose();
    _customModelController.dispose();
    super.dispose();
  }

  List<String> _modelsFor(_ActivationProviderKind kind) {
    final catalog = widget.gov.modelCatalog;
    final providerId = switch (kind) {
      _ActivationProviderKind.anthropic => 'anthropic',
      _ActivationProviderKind.openai => 'openai',
      _ActivationProviderKind.custom => '',
    };
    if (providerId.isNotEmpty) {
      final fromCatalog = catalog?.modelIdsForProvider(providerId) ?? const [];
      if (fromCatalog.isNotEmpty) return fromCatalog;
      final preset =
          ModelPresets.defaultMainSessionModelsByProvider[providerId];
      if (preset != null && preset.isNotEmpty) {
        return preset;
      }
    }
    return ModelPresets.defaultMainSessionModelsByProvider['anthropic'] ??
        const [];
  }

  String _defaultModelFor(_ActivationProviderKind kind) {
    final list = _modelsFor(kind);
    return list.isNotEmpty ? list.first : '';
  }

  void _selectProvider(_ActivationProviderKind next) {
    if (_providerKind == next) return;
    setState(() {
      _providerKind = next;
      _formError = null;
      if (next != _ActivationProviderKind.custom) {
        _selectedModel = _defaultModelFor(next);
      }
    });
  }

  void _submit() {
    if (_awaitingActivation) return;
    final govState = context.read<GovernanceBloc>().state;
    final apiKey = _apiKeyController.text.trim();
    if (_providerKind == _ActivationProviderKind.custom) {
      final provider = _customProviderController.text.trim();
      final baseUrl = _customBaseUrlController.text.trim();
      final modelId = _customModelController.text.trim();
      if (provider.isEmpty || baseUrl.isEmpty || modelId.isEmpty) {
        setState(() => _formError = '请完整填写自定义服务商标识、Base URL 与模型标识');
        return;
      }
      setState(() {
        _formError = null;
        _awaitingActivation = true;
        _saveStartNonce = govState.saveSuccessNonce;
        _saveErrorStartNonce = govState.saveErrorNonce;
      });
      context.read<GovernanceBloc>().add(
        GovernanceMainSessionActivated(
          provider: provider,
          modelId: modelId,
          apiKey: apiKey.isEmpty ? null : apiKey,
          baseUrl: baseUrl,
          api: _customApi,
        ),
      );
      return;
    }

    if (apiKey.isEmpty) {
      setState(() => _formError = '请先输入有效的 API Key');
      return;
    }
    final provider = _providerKind == _ActivationProviderKind.anthropic
        ? 'anthropic'
        : 'openai';
    final modelId = _selectedModel.trim();
    if (modelId.isEmpty) {
      setState(() => _formError = '请选择默认模型');
      return;
    }
    setState(() {
      _formError = null;
      _awaitingActivation = true;
      _saveStartNonce = govState.saveSuccessNonce;
      _saveErrorStartNonce = govState.saveErrorNonce;
    });
    context.read<GovernanceBloc>().add(
      GovernanceMainSessionActivated(
        provider: provider,
        modelId: modelId,
        apiKey: apiKey,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final isSaving = widget.gov.isSaving && _awaitingActivation;
    final scopedSaveError = widget.gov.lastSaveAction == 'main_session.activate'
        ? widget.gov.saveError
        : null;
    final errorMessage =
        _formError ?? (_awaitingActivation ? null : scopedSaveError);
    final models = _modelsFor(_providerKind);
    final modelItems = <String, String>{for (final m in models) m: m};
    if (_selectedModel.isNotEmpty &&
        !modelItems.containsValue(_selectedModel)) {
      modelItems[_selectedModel] = _selectedModel;
    }

    return BlocListener<GovernanceBloc, GovernanceState>(
      listener: _onGovernanceState,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '模型提供商',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: tokens.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: tokens.softCard,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ProviderSegmentButton(
                    buttonKey: Key('${widget.keyPrefix}.provider.anthropic'),
                    label: 'Anthropic',
                    selected:
                        _providerKind == _ActivationProviderKind.anthropic,
                    onTap: isSaving
                        ? null
                        : () => _selectProvider(
                            _ActivationProviderKind.anthropic,
                          ),
                  ),
                  _ProviderSegmentButton(
                    buttonKey: Key('${widget.keyPrefix}.provider.openai'),
                    label: 'OpenAI',
                    selected: _providerKind == _ActivationProviderKind.openai,
                    onTap: isSaving
                        ? null
                        : () => _selectProvider(_ActivationProviderKind.openai),
                  ),
                  _ProviderSegmentButton(
                    buttonKey: Key('${widget.keyPrefix}.provider.custom'),
                    label: '自定义',
                    selected: _providerKind == _ActivationProviderKind.custom,
                    onTap: isSaving
                        ? null
                        : () => _selectProvider(_ActivationProviderKind.custom),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          if (_providerKind == _ActivationProviderKind.custom) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: FTextField(
                    key: Key('${widget.keyPrefix}.customProviderField'),
                    control: FTextFieldControl.managed(
                      controller: _customProviderController,
                    ),
                    label: const Text('服务商标识'),
                    hint: '例如 openrouter / local-vllm',
                    enabled: !isSaving,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SaSelect<String>(
                    key: Key('${widget.keyPrefix}.customApiSelect'),
                    labelWidget: const Text('协议类型'),
                    enabled: !isSaving,
                    options: [
                      for (final entry in (const {
                        'OpenAI Completions': 'openai-completions',
                        'OpenAI Responses': 'openai-responses',
                        'Anthropic Messages': 'anthropic-messages',
                      }).entries)
                        SaSelectOption<String>(
                          value: entry.value,
                          label: entry.key,
                        ),
                    ],
                    value: _customApi,
                    onChangedNullable: (v) {
                      if (!isSaving && v != null) {
                        setState(() => _customApi = v);
                      }
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            FTextField(
              key: Key('${widget.keyPrefix}.customBaseUrlField'),
              control: FTextFieldControl.managed(
                controller: _customBaseUrlController,
              ),
              label: const Text('Base URL'),
              hint: 'https://api.example.com/v1',
              enabled: !isSaving,
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 2,
                  child: _buildApiKeyField(
                    tokens,
                    isSaving: isSaving,
                    requiredKey: false,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FTextField(
                    key: Key('${widget.keyPrefix}.customModelField'),
                    control: FTextFieldControl.managed(
                      controller: _customModelController,
                    ),
                    label: const Text('默认模型'),
                    hint: 'model-id',
                    enabled: !isSaving,
                  ),
                ),
              ],
            ),
          ] else
            LayoutBuilder(
              builder: (context, constraints) {
                final narrow = constraints.maxWidth < 500;
                final keyField = _buildApiKeyField(
                  tokens,
                  isSaving: isSaving,
                  requiredKey: true,
                );
                final modelField = SaSelect<String>(
                  key: Key('${widget.keyPrefix}.activateModelSelect'),
                  labelWidget: const Text('默认模型'),
                  placeholder: '选择模型',
                  enabled: !isSaving,
                  options: [
                    for (final entry in (modelItems).entries)
                      SaSelectOption<String>(
                        value: entry.value,
                        label: entry.key,
                      ),
                  ],
                  value: _selectedModel,
                  onChangedNullable: (v) {
                    if (isSaving || v == null) return;
                    setState(() {
                      _selectedModel = v;
                      _formError = null;
                    });
                  },
                );
                if (narrow) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      keyField,
                      const SizedBox(height: 12),
                      modelField,
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 2, child: keyField),
                    const SizedBox(width: 12),
                    Expanded(child: modelField),
                  ],
                );
              },
            ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: errorMessage != null && errorMessage.isNotEmpty
                    ? Text(
                        errorMessage,
                        key: Key('${widget.keyPrefix}.activateError'),
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.dangerText,
                        ),
                      )
                    : Text(
                        '凭据将以 0600 权限保存在本机 Hub 的 auth.json，不会写入日志或配置快照。',
                        style: TextStyle(
                          fontSize: 12,
                          color: tokens.textTertiary,
                        ),
                      ),
              ),
              const SizedBox(width: 12),
              FocusableInteractiveControl(
                key: Key('${widget.keyPrefix}.activateButton'),
                enabled: !isSaving,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                semanticLabel: isSaving ? '正在保存并启用主会话' : '保存并启用主会话',
                onTap: isSaving ? null : _submit,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: isSaving ? tokens.actionDisabledBg : tokens.actionBg,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusMd,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isSaving) ...[
                        const ButtonLoadingSpinner(dimension: 13),
                        const SizedBox(width: 8),
                      ],
                      Text(
                        isSaving ? '正在启用…' : '保存并启用主会话',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: isSaving
                              ? tokens.actionDisabledFg
                              : tokens.actionFg,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildApiKeyField(
    AppVisualTokens tokens, {
    required bool isSaving,
    required bool requiredKey,
  }) {
    return FTextField(
      key: Key('${widget.keyPrefix}.apiKeyField'),
      control: FTextFieldControl.managed(controller: _apiKeyController),
      label: Text(requiredKey ? 'API Key' : 'API Key（可选）'),
      hint: '输入 API Key（仅保存在本机 Hub）',
      obscureText: _obscureApiKey,
      enabled: !isSaving,
      autocorrect: false,
      enableSuggestions: false,
      suffixBuilder: (context, styles, child) => Padding(
        padding: const EdgeInsetsDirectional.only(end: 6),
        child: FocusableInteractiveControl(
          key: Key('${widget.keyPrefix}.toggleApiKeyVisibility'),
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          semanticLabel: _obscureApiKey ? '显示 API Key' : '隐藏 API Key',
          onTap: () => setState(() => _obscureApiKey = !_obscureApiKey),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(
              _obscureApiKey ? FLucideIcons.eye : FLucideIcons.eyeOff,
              size: 16,
              color: tokens.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _ProviderSegmentButton extends StatelessWidget {
  final Key buttonKey;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  const _ProviderSegmentButton({
    required this.buttonKey,
    required this.label,
    required this.selected,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      key: buttonKey,
      enabled: onTap != null,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      semanticLabel: label,
      onTap: onTap,
      child: AnimatedContainer(
        duration: FocusableInteractiveControl.transitionDuration(context),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? tokens.elevated : Colors.transparent,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          border: selected ? Border.all(color: tokens.borderSubtle) : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? tokens.textPrimary : tokens.textSecondary,
          ),
        ),
      ),
    );
  }
}
